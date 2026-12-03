local http_client = require "http_client"

local pushplus_client = {}
local headers = { ["Content-Type"] = "application/json" }

function pushplus_client.send(msg, token, title, topic)
    if type(token) ~= "string" or not token:find("%S") then
        log.warn("pushplus_client", "未配置 PushPlus token")
        return 400
    end
    local payload = {
        token = token,
        title = type(title) == "string" and title ~= "" and title or "短信转发通知",
        content = msg,
        template = "txt",
        topic = type(topic) == "string" and topic ~= "" and topic or nil,
    }
    local status, _, body = http_client.fetch(nil, "POST", "https://www.pushplus.plus/send", headers, json.encode(payload))
    local api_code = http_client.errorCode(body)
    if type(status) == "number" and status >= 200 and status < 300 and api_code == 200 then
        return 200
    end
    log.warn("pushplus_client", "PushPlus 请求失败", "HTTP", status, "业务码", api_code)
    return 502
end

return pushplus_client
