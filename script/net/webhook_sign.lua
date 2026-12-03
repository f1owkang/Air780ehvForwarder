-- Webhook 签名辅助 (飞书/钉钉)
-- 统一 forward_rules 规则转发与 notify_channels 备用通知的两套签名实现.

local webhook_sign = {}

--- 飞书自定义机器人签名
-- 签名串 = timestamp + "\n" + secret, HMAC-SHA256(secret) 后 base64 + URL encode
-- @param secret 飞书机器人 secret
-- @return string timestamp (秒)
-- @return string sign
function webhook_sign.feishuSign(secret)
    local timestamp = tostring(os.time())
    local sign = crypto.hmac_sha256(timestamp .. "\n" .. secret, secret)
        :fromHex():toBase64():urlEncode()
    return timestamp, sign
end

--- 钉钉自定义机器人加签
-- 签名串 = timestamp(毫秒) + "\n" + secret, HMAC-SHA256(secret) 后 base64 + URL encode
-- @param secret 钉钉机器人 secret
-- @return string timestamp (毫秒)
-- @return string sign
function webhook_sign.dingtalkSign(secret)
    local timestamp = tostring(os.time()) .. "000"
    local sign = crypto.hmac_sha256(timestamp .. "\n" .. secret, secret)
        :fromHex():toBase64():urlEncode()
    return timestamp, sign
end

return webhook_sign
