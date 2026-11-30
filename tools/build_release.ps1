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
$firmwareSoc = Join-Path $firmwareDir "LuatOS-SoC_V2050_Air780EHV_101.soc"
$firmwareSums = Join-Path $firmwareDir "SHA256SUMS.txt"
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

$stage = Join-Path $env:TEMP "air780e_release_v$version"
$dist = Join-Path $Root "dist"

if (Test-Path $stage) {
    Remove-Item -Recurse -Force $stage
}
New-Item -ItemType Directory -Path $stage | Out-Null

foreach ($dir in @("script", "tools", "docs", "firmware")) {
    $dirPath = Join-Path $Root $dir
    if (Test-Path $dirPath) {
        Copy-Item $dirPath (Join-Path $stage $dir) -Recurse
    }
}
foreach ($file in @("README.md", "AGENTS.md", "LICENSE", ".gitignore")) {
    Copy-Item (Join-Path $Root $file) $stage
}

# 安全边界: 真实配置和本地工具产物绝不能进入发布包
if (Test-Path (Join-Path $stage "script\config.lua")) {
    throw "发布包中检测到真实 script/config.lua"
}
if (Test-Path (Join-Path $stage ".mimosa")) {
    throw "发布包中检测到 .mimosa"
}

New-Item -ItemType Directory -Path $dist -Force | Out-Null
$zipPath = Join-Path $dist $zipName
if (Test-Path $zipPath) {
    Remove-Item -Force $zipPath
}
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zipPath -CompressionLevel Optimal

$sha = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower()
"$sha  $zipName" | Set-Content (Join-Path $dist "SHA256SUMS.txt") -Encoding ascii

# 用 .NET 读取 zip 条目, 避免依赖系统 tar
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $entryNames = @($zip.Entries | ForEach-Object { $_.FullName })
} finally {
    $zip.Dispose()
}
if ($entryNames -contains "script/config.lua") {
    throw "发布包中检测到真实 script/config.lua"
}
foreach ($requiredEntry in @("script/config.example.lua", "docs/发布说明.md", "tools/build_release.ps1")) {
    if ($entryNames -notcontains $requiredEntry) {
        throw "发布包缺少必需条目: $requiredEntry"
    }
}
if ((Test-Path (Join-Path $Root "firmware")) -and ($entryNames -notcontains "firmware/LuatOS-SoC_V2050_Air780EHV_101.soc")) {
    throw "发布包缺少固件 firmware/LuatOS-SoC_V2050_Air780EHV_101.soc"
}

# 只保留当前版本发布包, 避免 dist 累积多个 zip
Get-ChildItem $dist -Filter "Air780ehvForwarder_v*.zip" |
    Where-Object { $_.FullName -ne $zipPath } |
    Remove-Item -Force

Write-Host "发布包: $zipPath"
Write-Host "版本: $version"
Write-Host "大小: $((Get-Item $zipPath).Length) 字节"
Write-Host "条目: $($entryNames.Count)"
Write-Host "SHA256: $sha"
Write-Host "真实 config.lua: 无(正常)"
