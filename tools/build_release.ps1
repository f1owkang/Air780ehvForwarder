param(
    [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,
    [switch]$AllowDirty
)

$ErrorActionPreference = "Stop"

if (-not $AllowDirty -and (Test-Path (Join-Path $Root ".git"))) {
    $dirty = git -C $Root status --porcelain
    if ($dirty) {
        throw "工作区有未提交改动, 发布包必须对应已提交源码; 开发调试可加 -AllowDirty"
    }
}

$mainLua = Join-Path $Root "script\main.lua"
if (-not (Test-Path $mainLua)) {
    throw "未找到 $mainLua"
}

$versionLine = Select-String -Path $mainLua -Pattern '^VERSION\s*=\s*"([^"]+)"' | Select-Object -First 1
if (-not $versionLine) {
    throw "无法从 script/main.lua 解析 VERSION"
}
$version = $versionLine.Matches[0].Groups[1].Value
$zipName = "Air780ehvForwarder_v$version.zip"

# 版本一致性: main.lua / README 徽章 / CHANGELOG 顶部必须一致, 防止发错版本
$readmePath = Join-Path $Root "README.md"
$changelogPath = Join-Path $Root "docs\CHANGELOG.md"
$requiredFiles = @(
    $readmePath,
    $changelogPath,
    (Join-Path $Root "script\config.example.lua"),
    (Join-Path $Root "docs\验收清单.md"),
    (Join-Path $Root "docs\发布说明.md"),
    (Join-Path $Root "tools\smoke_test.lua")
)
foreach ($required in $requiredFiles) {
    if (-not (Test-Path $required)) {
        throw "缺少发布必需文件: $required"
    }
}
$readmeVersion = (Select-String -Path $readmePath -Pattern 'Version-([0-9]+\.[0-9]+\.[0-9]+)-blue' | Select-Object -First 1)
if (-not $readmeVersion -or $readmeVersion.Matches[0].Groups[1].Value -ne $version) {
    throw "README 徽章版本与 main.lua VERSION=$version 不一致"
}
$changelogVersion = (Select-String -Path $changelogPath -Pattern '^## v([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1)
if (-not $changelogVersion -or $changelogVersion.Matches[0].Groups[1].Value -ne $version) {
    throw "CHANGELOG 顶部版本与 main.lua VERSION=$version 不一致"
}

# 固件完整性: 若提供固件校验文件, 构建前先验证 .soc 哈希
$firmwareDir = Join-Path $Root "firmware"
$firmwareSoc = Join-Path $firmwareDir "LuatOS-SoC_V2058_Air780EHV_101.soc"
$firmwareSums = Join-Path $firmwareDir "SHA256SUMS.txt"
if (-not (Test-Path $firmwareSoc) -or -not (Test-Path $firmwareSums)) {
    throw "缺少已验证的 V2058 固件或校验文件"
}
if ((Test-Path $firmwareSoc) -and (Test-Path $firmwareSums)) {
    $sumLine = Get-Content $firmwareSums | Select-Object -First 1
    if (-not ($sumLine -match '^([0-9a-fA-F]{64})\s+')) {
        throw "firmware/SHA256SUMS.txt 格式错误"
    }
    $expectedSocHash = $Matches[1].ToLower()
    $actualSocHash = (Get-FileHash $firmwareSoc -Algorithm SHA256).Hash.ToLower()
    if ($actualSocHash -ne $expectedSocHash) {
        throw "固件 SHA256 不匹配: 期望 $expectedSocHash, 实际 $actualSocHash"
    }
}

$dist = Join-Path $Root "dist"
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$zipPath = Join-Path $dist $zipName
$tempZip = Join-Path $dist (".release-" + [Guid]::NewGuid().ToString("N") + ".zip")

# 仅枚举发布所需类型，真实配置在读取文件内容前即被排除
$entries = @("README.md", "AGENTS.md", "LICENSE", ".gitignore", "script/main.lua", "script/config.example.lua",
    "firmware/README.md", "firmware/SHA256SUMS.txt", "firmware/LuatOS-SoC_V2058_Air780EHV_101.soc")
$groups = @{
    "script/bot" = "*.lua"; "script/core" = "*.lua"; "script/device" = "*.lua"
    "script/forward" = "*.lua"; "script/net" = "*.lua"; "script/sms" = "*.lua"
    "docs" = "*.md"; "tools" = "*"
}
foreach ($group in $groups.Keys) {
    $files = Get-ChildItem -LiteralPath (Join-Path $Root $group) -File -Filter $groups[$group]
    foreach ($file in $files) {
        if ($file.Name -ieq "config.lua" -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ($group -eq "tools" -and $file.Name -notin @("README.md", "smoke_test.lua", "build_release.ps1")) { continue }
        $entries += "$group/$($file.Name)"
    }
}
$entries += "docs/Air780EHV硬件手册V1.1.pdf"
$entries = @($entries | Sort-Object -Unique)
$luaDuplicates = $entries | Where-Object { $_ -like "script/*.lua" } |
    Group-Object { Split-Path $_ -Leaf } | Where-Object Count -gt 1
if ($luaDuplicates) { throw "烧录目录包含同名 Lua 文件: $($luaDuplicates.Name)" }

Add-Type -AssemblyName System.IO.Compression.FileSystem
try {
    $zip = [IO.Compression.ZipFile]::Open($tempZip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($entry in $entries) {
            $source = Get-Item -LiteralPath (Join-Path $Root $entry)
            if ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "发布源包含链接: $entry" }
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $source.FullName, $entry, [IO.Compression.CompressionLevel]::Optimal
            ) | Out-Null
        }
    } finally {
        $zip.Dispose()
    }

    $zip = [IO.Compression.ZipFile]::OpenRead($tempZip)
    try {
        $entryNames = @($zip.Entries | ForEach-Object { $_.FullName })
        if (Compare-Object $entries ($entryNames | Sort-Object)) { throw "发布包条目与预期不一致" }
    } finally {
        $zip.Dispose()
    }
    $sha = (Get-FileHash -LiteralPath $tempZip -Algorithm SHA256).Hash.ToLower()
    Move-Item -LiteralPath $tempZip -Destination $zipPath -Force
    "$sha  $zipName" | Set-Content (Join-Path $dist "SHA256SUMS.txt") -Encoding ascii
} finally {
    if (Test-Path -LiteralPath $tempZip) { Remove-Item -LiteralPath $tempZip -Force }
}

Write-Host "发布包: $zipPath"
Write-Host "版本: $version"
Write-Host "大小: $((Get-Item -LiteralPath $zipPath).Length) 字节"
Write-Host "条目: $($entryNames.Count)"
Write-Host "SHA256: $sha"
