-- 通用文本辅助 (纯函数)

local text_utf8 = {}

--- 按字节截断 UTF-8 字符串, 保证不把多字节字符切成两半
-- 注意: 不能只回退到"字符首字节"就截断——如果该首字节对应的完整字符超出 max_bytes,
-- 仍会留下半个字符; 必须再退到前一个字符边界.
-- @param s 原始字符串
-- @param max_bytes 最大字节数
-- @return string 截断后的字符串 (超长时追加 "…")
function text_utf8.utf8Sub(s, max_bytes)
    if type(s) ~= "string" then
        return ""
    end
    max_bytes = tonumber(max_bytes) or #s
    if #s <= max_bytes then
        return s
    end
    local function isContinuation(b)
        return b and b >= 0x80 and b < 0xC0
    end

    local i = max_bytes
    -- 先退到 max_bytes 位置所在字符的首字节
    while i > 0 and isContinuation(s:byte(i)) do
        i = i - 1
    end

    if i > 0 then
        local b = s:byte(i)
        if b >= 0xC0 then
            local len = (b < 0xE0 and 2) or (b < 0xF0 and 3) or 4
            if i + len - 1 > max_bytes then
                -- 该字符不能完整放下, 退到前一个字符边界
                i = i - 1
                while i > 0 and isContinuation(s:byte(i)) do
                    i = i - 1
                end
            end
        end
    end

    if i <= 0 then
        return "…"
    end
    return s:sub(1, i) .. "…"
end

return text_utf8
