-- Qbot 文本/格式化辅助 (纯函数, 不依赖 Qbot 运行状态)
-- 从 util_qqbot 拆出, 便于单元测试与复用; 依赖全局 config/log.

local util_text = require "util_text"

local util_qqbot_text = {}

-- 通用 UTF-8 截断复用 util_text, 避免两份实现出现边界差异
util_qqbot_text.utf8Sub = util_text.utf8Sub

--- markdown 样式: 开启 QQBOT_MARKDOWN 时返回粗体, 纯文本模式原样返回
function util_qqbot_text.mdBold(s)
    return config.QQBOT_MARKDOWN and ("**" .. s .. "**") or s
end

--- markdown 内联代码: 开启 QQBOT_MARKDOWN 时渲染为等宽代码框, 纯文本模式原样返回
function util_qqbot_text.mdCode(s)
    return config.QQBOT_MARKDOWN and ("`" .. s .. "`") or s
end

--- markdown 链接: 开启时渲染为 [文字](url), 纯文本模式只给 url
function util_qqbot_text.mdLink(text, url)
    return config.QQBOT_MARKDOWN and ("[" .. text .. "](" .. url .. ")") or url
end

--- 显示宽度: ASCII 记 1 格, CJK 等宽字符记 2 格 (按 UTF-8 首字节识别)
function util_qqbot_text.strWidth(s)
    local w = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 then
            w = w + 1
        elseif b >= 0xC0 then
            w = w + 2
        end
    end
    return w
end

--- 以全角空格补齐到目标显示宽度 (用于菜单/卡片两列对齐)
function util_qqbot_text.padWidth(s, target)
    local w = util_qqbot_text.strWidth(s)
    if w >= target then
        return s
    end
    return s .. string.rep("　", (target - w + 1) // 2)
end

--- 去除 markdown 样式符号 (无权限回退纯文本时使用, 避免显示 ** 和 ` 等字符)
function util_qqbot_text.stripMd(s)
    return (tostring(s)
        :gsub("%[([^%]]*)%]%(([^)]*)%)", "%1 %2") -- 链接 -> 文字 url
        :gsub("%*%*", "")
        :gsub("`", "")
        :gsub("\n> ", "\n")
        :gsub("^> ", ""))
end

--- 手机号打码 (群聊场景防泄漏): 138****1234
function util_qqbot_text.maskNumber(n)
    if type(n) ~= "string" or #n < 8 then
        return "****"
    end
    return n:sub(1, 3) .. "****" .. n:sub(-4)
end

--- 全角转半角 (字母/数字/标点), 全角空格转普通空格
function util_qqbot_text.toHalfWidth(s)
    local ok, out = pcall(function()
        local t = {}
        for _, cp in utf8.codes(s) do
            if cp >= 0xFF01 and cp <= 0xFF5E then
                cp = cp - 0xFEE0
            elseif cp == 0x3000 then
                cp = 0x20
            end
            t[#t + 1] = utf8.char(cp)
        end
        return table.concat(t)
    end)
    return ok and out or s
end

--- 指令输入归一化: 去 @前缀/斜杠前缀, 全角转半角, 空白合一, 去首尾
function util_qqbot_text.normalizeInput(raw)
    local s = util_qqbot_text.toHalfWidth(tostring(raw or ""))
    -- 先去掉首尾空白, 否则 " /状态" 这类输入的前导斜杠不会被下面的前缀规则处理
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("^@%S+%s*", "")    -- 群聊 @机器人 前缀残留
    s = s:gsub("^[/\\]+", "")     -- / 前缀容忍
    s = s:gsub("%s+", " ")
    s = s:gsub("^ ", ""):gsub(" $", "")
    return s
end

return util_qqbot_text
