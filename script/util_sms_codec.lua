-- 短信文本编码修复: 检测非法 UTF-8, 尝试按 GB2312 转码
-- 从 main.lua 拆出; 所有 iconv 调用均有 pcall 保护, 缺失 iconv 时返回原文.

local util_sms_codec = {}

--- 尝试 GBK/GB2312 转码 (iconv 缺失/异常时返回原文)
local function tryGbkConvert(content)
    -- iconv 仅在部分固件提供; 缺失时直接返回原文, 不能因为索引 iconv.open 让短信回调中断
    if type(iconv) ~= "table" or type(iconv.open) ~= "function" then
        return content
    end
    local ok_cd, cd = pcall(iconv.open, "utf8", "gb2312")
    if not ok_cd or not cd then
        return content
    end
    local ok_cv, converted = pcall(function()
        local out = cd:iconv(content)
        iconv.close(cd)
        return out
    end)
    if ok_cv and type(converted) == "string" and converted ~= "" then
        log.info("smsCallback", "短信按 GB2312 转码, 原长度", #content, "新长度", #converted)
        return converted
    end
    pcall(iconv.close, cd)
    return content
end

--- 快速校验是否为合法 UTF-8, 不合法则尝试转码
-- @param content 原始短信正文
-- @return string 修复后的正文 (失败时原文)
function util_sms_codec.fix(content)
    if type(content) ~= "string" or content == "" then
        return content
    end
    local i, n = 1, #content
    while i <= n do
        local b = content:byte(i)
        if b < 0x80 then
            i = i + 1
        elseif b < 0xC0 then
            return tryGbkConvert(content)  -- 以续字节开头, 非法
        else
            local len = (b < 0xE0 and 2) or (b < 0xF0 and 3) or 4
            if i + len - 1 > n then
                return tryGbkConvert(content)  -- 尾部截断的半个字符
            end
            for j = i + 1, i + len - 1 do
                local c = content:byte(j)
                if c < 0x80 or c >= 0xC0 then
                    return tryGbkConvert(content)  -- 续字节不连续
                end
            end
            i = i + len
        end
    end
    return content
end

return util_sms_codec
