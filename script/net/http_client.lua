local http_client = {}
local network_led = require "network_led"

-- 用于生成 http 请求的 id
local http_count = 0
-- 记录正在运行的 http 请求数量
local http_running_count = 0

local luat_http_code_desc = {
    [0] = "HTTP_OK",
    [-1] = "HTTP_ERROR_STATE",
    [-2] = "HTTP_ERROR_HEADER",
    [-3] = "HTTP_ERROR_BODY",
    [-4] = "HTTP_ERROR_CONNECT",
    [-5] = "HTTP_ERROR_CLOSE",
    [-6] = "HTTP_ERROR_RX",
    [-7] = "HTTP_ERROR_DOWNLOAD",
    [-8] = "HTTP_ERROR_TIMEOUT",
    [-9] = "HTTP_ERROR_FOTA",
}

--- 日志脱敏: 仅保留协议和主机，凭据可能出现在路径或查询串
-- @param url 原始 URL
-- @return string 脱敏后的 URL
function http_client.maskUrl(url)
    if type(url) ~= "string" then
        return "***"
    end
    local origin = url:match("^(https?://[^/?#%s]+)")
    if not origin or origin:find("@", 1, true) then
        return "***"
    end
    return origin .. "/***"
end

--- 解析渠道响应中的业务错误码
-- 企业微信/钉钉返回 errcode, 飞书返回 code; HTTP 200 不代表业务成功
-- @param response 响应体字符串
-- @return number|nil 业务错误码, 无法解析时返回 nil
function http_client.errorCode(response)
    if type(response) ~= "string" or response == "" then
        return nil
    end
    local ok, data = pcall(json.decode, response)
    if not ok or type(data) ~= "table" then
        return nil
    end
    return tonumber(data.errcode) or tonumber(data.code)
end

--- 对 http.request 的封装
-- @param timeout 超时时间(单位: 毫秒)
-- @param method 请求方法
-- @param url 请求地址
-- @param headers 请求头
-- @param body 请求体
function http_client.fetch(timeout, method, url, headers, body)
    collectgarbage("collect")

    timeout = timeout or 1000 * 20
    local opts = { timeout = timeout }

    http_count = http_count + 1
    http_running_count = http_running_count + 1

    local id = "http_" .. http_count
    local res_code, res_headers, res_body = -99, {}, ""

    network_led.blink(50, 50)

    log.debug("http_client.fetch", "开始请求", "id:", id)
    -- pcall 兜底: 请求异常时计数与 LED 也必须归位, 否则 LED 永久快闪
    local ok, code, r_headers, r_body = pcall(function()
        return http.request(method, url, headers, body, opts).wait()
    end)
    if ok then
        res_code, res_headers, res_body = code, r_headers, r_body
    else
        log.error("http_client.fetch", "请求异常", "id:", id)
    end
    log.debug("http_client.fetch", "请求结束", "id:", id, "code:", res_code, "desc:", luat_http_code_desc[res_code])

    http_running_count = http_running_count - 1
    if http_running_count == 0 then
        network_led.blink()
    end

    collectgarbage("collect")

    return res_code, res_headers, res_body
end

return http_client
