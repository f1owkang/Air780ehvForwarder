-- 规则转发的具体渠道实现 (企业微信/飞书/钉钉/自定义 POST)
-- 从 util_forward 拆出; 渠道匹配与任务调度仍由 util_forward 负责.

local util_http = require "util_http"
local util_webhook = require "util_webhook"

local maskUrl = util_http.maskUrl

local util_forward_send = {}

--- 企业微信
function util_forward_send.wecom(msg, webhook)
    if not webhook or webhook == "" then
        log.error("util_forward_send", "企业微信webhook为空")
        return false
    end

    local header = { ["Content-Type"] = "application/json; charset=utf-8" }
    local body = { msgtype = "text", text = { content = msg } }

    log.info("util_forward_send", "发送到企业微信", "webhook", maskUrl(webhook))
    local code, headers, response = util_http.fetch(nil, "POST", webhook, header, json.encode(body))

    -- 企业微信 200 但 errcode 非 0 也算失败 (系统繁忙/限流/无效 key 等)
    if code and code >= 200 and code < 300 then
        local api_code = util_http.errorCode(response)
        if api_code and api_code ~= 0 then
            log.error("util_forward_send", "企业微信发送失败(errcode)", api_code, response)
            return false
        end
        log.info("util_forward_send", "企业微信发送成功", "状态码", code)
        return true
    else
        log.error("util_forward_send", "企业微信发送失败", "状态码", code, "响应", response)
        return false
    end
end

--- 飞书 (支持加签, 与备用通知渠道能力对齐)
function util_forward_send.feishu(msg, webhook, secret)
    if not webhook or webhook == "" then
        log.error("util_forward_send", "飞书webhook为空")
        return false
    end

    local header = { ["Content-Type"] = "application/json; charset=utf-8" }
    local body = { msg_type = "text", content = { text = msg } }

    if type(secret) == "string" and secret ~= "" then
        local timestamp, sign = util_webhook.feishuSign(secret)
        body.timestamp, body.sign = timestamp, sign
    end

    log.info("util_forward_send", "发送到飞书", "webhook", maskUrl(webhook))
    local code, headers, response = util_http.fetch(nil, "POST", webhook, header, json.encode(body))

    if code and code >= 200 and code < 300 then
        -- 飞书 HTTP 200 但业务 code 非 0 也算失败 (签名错误/频控/权限等)
        local api_code = util_http.errorCode(response)
        if api_code and api_code ~= 0 then
            log.error("util_forward_send", "飞书发送失败(code)", api_code, response)
            return false
        end
        log.info("util_forward_send", "飞书发送成功", "状态码", code)
        return true
    else
        log.error("util_forward_send", "飞书发送失败", "状态码", code, "响应", response)
        return false
    end
end

--- 钉钉
function util_forward_send.dingding(msg, webhook, secret)
    if not webhook or webhook == "" then
        log.error("util_forward_send", "钉钉webhook为空")
        return false
    end

    local url = webhook

    -- timestamp 毫秒, 与 util_channel.dingtalk 同一套算法
    if type(secret) == "string" and secret ~= "" then
        local timestamp, sign = util_webhook.dingtalkSign(secret)
        local sep = url:find("?", 1, true) and "&" or "?"
        url = url .. sep .. "timestamp=" .. timestamp .. "&sign=" .. sign
    end

    local header = { ["Content-Type"] = "application/json; charset=utf-8" }
    local body = { msgtype = "text", text = { content = msg } }

    log.info("util_forward_send", "发送到钉钉", "url", maskUrl(url))
    local code, headers, response = util_http.fetch(nil, "POST", url, header, json.encode(body))

    -- 钉钉 HTTP 200 但 errcode 非 0 也算失败 (限流/时间戳过期/无效 token 等)
    if code and code >= 200 and code < 300 then
        local api_code = util_http.errorCode(response)
        if api_code and api_code ~= 0 then
            if api_code == 310000 then
                socket.sntp()
            end
            log.error("util_forward_send", "钉钉发送失败(errcode)", api_code, response)
            return false
        end
        log.info("util_forward_send", "钉钉发送成功", "状态码", code)
        return true
    else
        log.error("util_forward_send", "钉钉发送失败", "状态码", code, "响应", response)
        return false
    end
end

--- 深拷贝配置中的消息体, 避免 {msg} 占位符被第一条消息替换后永久污染规则
local function deepCopy(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, val in pairs(v) do
        out[k] = deepCopy(val)
    end
    return out
end

--- 表单编码 (content-type 非 json 时必须使用)
local function urlencodeTab(params)
    local parts = {}
    for k, v in pairs(params) do
        if type(v) == "table" then
            v = json.encode(v)
        end
        parts[#parts + 1] = string.urlEncode(tostring(k)) .. "=" .. string.urlEncode(tostring(v))
    end
    return table.concat(parts, "&")
end

--- 自定义 POST
function util_forward_send.customPost(msg, webhook, content_type, post_body)
    if not webhook or webhook == "" then
        log.error("util_forward_send", "自定义POST webhook为空")
        return false
    end

    local ctype = type(content_type) == "string" and content_type or "application/json"
    local header = { ["content-type"] = ctype }
    local template = type(post_body) == "table" and post_body or { title = "消息通知", desp = "{msg}" }
    local body = deepCopy(template)

    -- gsub 替换串中的 % 有特殊含义, 短信内容含 "100%" 等字符时必须转义
    local safe_msg = (msg:gsub("%%", "%%%%"))
    local function replacePlaceholders(obj)
        for k, v in pairs(obj) do
            if type(v) == "string" then
                obj[k] = string.gsub(v, "{msg}", safe_msg)
            elseif type(v) == "table" then
                replacePlaceholders(v)
            end
        end
    end

    replacePlaceholders(body)

    local is_json = ctype:find("json", 1, true) ~= nil
    local body_text = is_json and json.encode(body) or urlencodeTab(body)

    log.info("util_forward_send", "发送自定义POST", "url", maskUrl(webhook), "content-type", ctype)
    local code, headers, response = util_http.fetch(nil, "POST", webhook, header, body_text)

    if code and code >= 200 and code < 300 then
        log.info("util_forward_send", "自定义POST发送成功", "状态码", code)
        return true
    else
        log.error("util_forward_send", "自定义POST发送失败", "状态码", code, "响应", response)
        return false
    end
end

return util_forward_send
