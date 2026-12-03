-- 日志辅助: 短信内容默认脱敏
-- 短信正文可能包含验证码/银行动账等敏感信息, 串口日志默认只记录长度;
-- 调试时可在 config.lua 设置 LOG_SMS_CONTENT = true 查看原文。

local log_redact = {}

--- 短信/通知正文的日志表示
-- @param content 原始内容
-- @return string 脱敏后的文本 (调试开关打开时返回原文)
function log_redact.sms(content)
    local s = tostring(content or "")
    if config and config.LOG_SMS_CONTENT then
        return s
    end
    return "[内容已隐藏, " .. #s .. " 字节]"
end

--- 号码脱敏: 138****1234
-- @param number 号码
-- @return string 脱敏后的号码
function log_redact.maskNumber(number)
    if type(number) ~= "string" or #number < 8 then
        return "****"
    end
    return number:sub(1, 3) .. "****" .. number:sub(-4)
end

return log_redact
