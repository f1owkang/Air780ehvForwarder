
local http_client = require "http_client"
local log_redact = require "log_redact"
local webhook_sign = require "webhook_sign"
local pushplus_client = require "pushplus_client"

--- 日志脱敏: 复用 http_client 的实现
local maskUrl = http_client.maskUrl

--- 深拷贝配置表, 避免 {msg} 占位符替换污染原始配置
local function copyTable(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, val in pairs(v) do
        out[k] = copyTable(val)
    end
    return out
end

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

return {
    -- 发送到 custom_post
    ["custom_post"] = function(msg)
        if config.CUSTOM_POST_URL == nil or config.CUSTOM_POST_URL == "" then
            log.error("notify_queue", "未配置 `config.CUSTOM_POST_URL`")
            return
        end
        if type(config.CUSTOM_POST_BODY_TABLE) ~= "table" then
            log.warn("notify_queue", "未配置 `config.CUSTOM_POST_BODY_TABLE`, 使用默认消息体")
        end

        local ctype = type(config.CUSTOM_POST_CONTENT_TYPE) == "string"
            and config.CUSTOM_POST_CONTENT_TYPE or "application/x-www-form-urlencoded"
        local header = { ["content-type"] = ctype }
        -- 深拷贝: 直接改配置表会让第二条消息看到已被替换过的模板
        local template = type(config.CUSTOM_POST_BODY_TABLE) == "table"
            and config.CUSTOM_POST_BODY_TABLE or { title = "消息通知", desp = "{msg}" }
        local body = copyTable(template)
        -- gsub 替换串中的 % 有特殊含义, 短信内容含 "100%" 等字符时必须转义
        local safe_msg = (msg:gsub("%%", "%%%%"))
        -- 遍历并替换其中的变量
        local function traverse_and_replace(t)
            for k, v in pairs(t) do
                if type(v) == "table" then
                    traverse_and_replace(v)
                elseif type(v) == "string" then
                    t[k] = string.gsub(v, "{msg}", safe_msg)
                end
            end
        end
        traverse_and_replace(body)

        -- 根据 content-type 进行编码, 默认为 application/x-www-form-urlencoded
        if string.find(ctype, "json", 1, true) then
            body = json.encode(body)
        else
            body = urlencodeTab(body)
        end

        log.info("notify_queue", "POST", maskUrl(config.CUSTOM_POST_URL), ctype, "消息长度", #msg)
        local code, headers, response = http_client.fetch(nil, "POST", config.CUSTOM_POST_URL, header, body)

        if code and code >= 200 and code < 300 then
            log.info("notify_queue", "custom_post发送成功", "状态码", code)
        else
            log.error("notify_queue", "custom_post发送失败", "状态码", code, "响应", response)
        end

        return code, headers, response
    end,
        -- 发送到 dingtalk
    ["dingtalk"] = function(msg)
        if config.DINGTALK_WEBHOOK == nil or config.DINGTALK_WEBHOOK == "" then
            log.error("notify_queue", "未配置 `config.DINGTALK_WEBHOOK`")
            return
        end

        local url = config.DINGTALK_WEBHOOK
        -- 如果配置了 config.DINGTALK_SECRET 则需要签名(加签), 没配置则为自定义关键词
        if (type(config.DINGTALK_SECRET) == "string" and config.DINGTALK_SECRET ~= "") then
            -- 时间异常则等待同步，增加重试机制
            local max_retries = 3
            local retry_count = 0
            local sync_success = false

            while retry_count < max_retries and not sync_success do
                if os.time() < 1714500000 then
                    log.info("notify_queue", "时间同步中", "重试次数", retry_count + 1)
                    socket.sntp()
                    sync_success = sys.waitUntil("NTP_UPDATE", 1000 * 15)

                    if not sync_success then
                        retry_count = retry_count + 1
                        if retry_count < max_retries then
                            log.warn("notify_queue", "时间同步失败，等待重试", retry_count, "/", max_retries)
                            sys.wait(5000)  -- 等待5秒后重试
                        end
                    end
                else
                    sync_success = true
                    break
                end
            end

            if not sync_success then
                log.error("notify_queue", "时间同步失败，已达到最大重试次数", max_retries)
                -- 继续执行，但可能会签名失败
            end
            local timestamp, sign = webhook_sign.dingtalkSign(config.DINGTALK_SECRET)
            local sep = url:find("?", 1, true) and "&" or "?"
            url = url .. sep .. "timestamp=" .. timestamp .. "&sign=" .. sign
        end

        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { msgtype = "text", text = { content = msg } }
        body = json.encode(body)

        log.info("notify_queue", "POST", maskUrl(url))
        local res_code, res_headers, res_body = http_client.fetch(nil, "POST", url, header, body)

        -- 处理响应
        -- https://open.dingtalk.com/document/orgapp/custom-robots-send-group-messages
        local api_code = http_client.errorCode(res_body)
        if api_code and api_code ~= 0 then
            if api_code == 310000 then
                socket.sntp()
            end
            log.error("notify_queue", "钉钉发送失败(errcode)", api_code, res_body)
            return 500, res_headers, res_body
        end
        return res_code, res_headers, res_body
    end,
    -- 发送到 feishu
    ["feishu"] = function(msg)
        log.info("notify_queue", "飞书通知开始", "消息内容", log_redact.sms(msg))

        if config.FEISHU_WEBHOOK == nil or config.FEISHU_WEBHOOK == "" then
            log.error("notify_queue", "未配置 `config.FEISHU_WEBHOOK`")
            return
        end

        log.info("notify_queue", "飞书Webhook配置", maskUrl(config.FEISHU_WEBHOOK))

        local url = config.FEISHU_WEBHOOK
        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { msg_type = "text", content = { text = msg } }

        -- 如果配置了密钥，需要签名
        if type(config.FEISHU_SECRET) == "string" and config.FEISHU_SECRET ~= "" then
            local timestamp, sign = webhook_sign.feishuSign(config.FEISHU_SECRET)
            -- 将timestamp和sign添加到请求体中
            body.timestamp = timestamp
            body.sign = sign

            log.info("notify_queue", "飞书签名配置", "timestamp", timestamp)
        end

        local body_json = json.encode(body)
        log.info("notify_queue", "飞书请求体长度", #body_json)

        local res_code, res_headers, res_body = http_client.fetch(nil, "POST", url, header, body_json)

        -- 飞书 HTTP 200 但业务 code 非 0 也算失败 (签名错误/频控/权限等)
        local api_code = http_client.errorCode(res_body)
        if api_code and api_code ~= 0 then
            log.error("notify_queue", "飞书发送失败(code)", api_code, res_body)
            return 500, res_headers, res_body
        end

        log.info("notify_queue", "飞书响应", "状态码", res_code, "响应体", res_body)
        return res_code, res_headers, res_body
    end,
    -- 发送到 wecom
    ["wecom"] = function(msg)
        if config.WECOM_WEBHOOK == nil or config.WECOM_WEBHOOK == "" then
            log.error("notify_queue", "未配置 `config.WECOM_WEBHOOK`")
            return
        end

        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { msgtype = "text", text = { content = msg } }

        log.info("notify_queue", "POST", maskUrl(config.WECOM_WEBHOOK))
        local res_code, res_headers, res_body = http_client.fetch(nil, "POST", config.WECOM_WEBHOOK, header, json.encode(body))

        -- 处理响应
        -- https://developer.work.weixin.qq.com/document/path/90313
        local api_code = http_client.errorCode(res_body)
        if api_code and api_code ~= 0 then
            log.error("notify_queue", "企业微信发送失败(errcode)", api_code, res_body)
            return 500, res_headers, res_body
        end
        return res_code, res_headers, res_body
    end,
        
    
    ["pushplus"] = function(msg)
        return pushplus_client.send(msg, config.PUSHPLUS_TOKEN, config.PUSHPLUS_TITLE, config.PUSHPLUS_TOPIC)
    end,
    -- 发送到 serial
    ["serial"] = function(msg)
        if type(msg) ~= "string" then
            msg = tostring(msg)
        end
        local ok = uart.write(1, msg)
        if ok then
            log.info("notify_queue", "serial", "消息已转发到串口")
        else
            log.error("notify_queue", "serial", "串口发送失败, 请确认 ROLE=SLAVE 且 UART1 已初始化")
        end
        sys.wait(1000)
        return ok and 200 or 500
    end,
}
