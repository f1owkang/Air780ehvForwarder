-- 短信控制指令: 管理员白名单 + SMS,号码,内容 代发短信 + 转发
-- 从 main.lua 拆出; 编码修复与缓存仍由 main 的短信回调负责.

local util_forward = require "util_forward"
local util_log = require "util_log"

local util_smscmd = {}

--- 管理员白名单校验 (config.SMS_ADMIN_NUMBERS, 空表 = 全部拒绝)
function util_smscmd.isAdmin(sender_number)
    if type(config.SMS_ADMIN_NUMBERS) ~= "table" then
        return false
    end
    for _, admin in ipairs(config.SMS_ADMIN_NUMBERS) do
        if admin == sender_number then
            return true
        end
    end
    return false
end

--- 处理一条短信: 可选 SMS 控制, 然后交给转发模块
-- @param sender_number 发件号码
-- @param sms_content 已修复编码的短信正文
-- @param time 短信时间字符串
-- @return boolean 是否成功代发了短信 (#CTRL 标记依据)
function util_smscmd.handle(sender_number, sms_content, time)
    sms_content = type(sms_content) == "string" and sms_content or ""
    local is_sms_ctrl = false

    -- 支持国际号码格式, 号码位数在下方统一校验 (5~20 位)
    local receiver_number, sms_content_to_be_sent = sms_content:match("^SMS,([%+]?%d+),(.+)$")
    receiver_number, sms_content_to_be_sent = receiver_number or "", sms_content_to_be_sent or ""

    if sms_content_to_be_sent ~= "" and receiver_number ~= "" then
        -- 管理员白名单校验, 防止任意发件人消耗本机短信
        if not util_smscmd.isAdmin(sender_number) then
            log.warn("smsCtrl", "非管理员号码, 已拒绝短信控制", "发件人", sender_number,
                "如需放行, 将该号码加入 config.SMS_ADMIN_NUMBERS")
        else
            -- 去除可能的空格和分隔符
            receiver_number = receiver_number:gsub("[%s%-]", "")

            -- 验证号码格式（5-20位数字，可含+号开头）
            if string.match(receiver_number, "^%+?%d%d%d%d%d%d?%d?%d?%d?%d?%d?%d?%d?%d?$")
                and #receiver_number >= 5 and #receiver_number <= 20 then
                local call_ok, send_ok = pcall(sms.send, receiver_number, sms_content_to_be_sent)
                if call_ok and send_ok then
                    is_sms_ctrl = true
                    log.info("smsCtrl", "发送短信", util_log.maskNumber(receiver_number), util_log.sms(sms_content_to_be_sent))
                else
                    log.error("smsCtrl", "发送短信失败", util_log.maskNumber(receiver_number),
                        util_log.sms(sms_content_to_be_sent), call_ok and "" or send_ok)
                end
            else
                log.warn("smsCtrl", "号码格式无效", util_log.maskNumber(receiver_number))
            end
        end
    end

    -- 使用转发模块处理短信
    local msg_with_tag = sms_content .. (is_sms_ctrl and " #CTRL" or "")
    util_forward.forwardSms(msg_with_tag, sender_number, time)
    return is_sms_ctrl
end

return util_smscmd
