-- Qbot REST 客户端: token 获取/缓存, api.sgroup.qq.com 调用, 消息发送, 原生菜单
-- 从 util_qqbot 拆出; 只负责 HTTP 与富文本能力探测, 不持有 WebSocket/会话状态.

local util_http = require "util_http"
local util_qqbot_net = require "util_qqbot_net"
local util_qqbot_text = require "util_qqbot_text"

local checkRestUrl = util_qqbot_net.checkRestUrl
local checkGatewayUrl = util_qqbot_net.checkGatewayUrl
local stripMd = util_qqbot_text.stripMd

local util_qqbot_api = {}

local access_token = nil
local token_expire_at = 0      -- os.time() 秒
local md_available = nil       -- markdown 可用性: nil=未测, true/false 本次会话内有效
local kb_available = nil       -- 按钮键盘可用性: nil=未测, true/false 本次会话内有效

--- 当前缓存的 access token (WebSocket IDENTIFY/RESUME 使用, 不触发网络请求)
function util_qqbot_api.getCachedToken()
    return access_token
end

--- 获取 access token (带缓存, 有效期剩余 120 秒内才重新请求)
function util_qqbot_api.getToken()
    if access_token and os.time() < token_expire_at - 120 then
        return access_token
    end

    local url = "https://api.bot.qq.com/app/getAppAccessToken"
    if not checkRestUrl(url) then
        return nil
    end

    local headers = { ["Content-Type"] = "application/json" }
    local body = json.encode({ appId = config.QQBOT_APPID, clientSecret = config.QQBOT_SECRET })
    local code, _, resp = util_http.fetch(config.NETWORK_TIMEOUT_SHORT, "POST", url, headers, body)

    if code ~= 200 or type(resp) ~= "string" or resp == "" then
        -- 不打印响应体: 极端情况下可能包含 access_token
        log.error("util_qqbot_api", "获取 access token 失败", "code", code,
            "resp_len", type(resp) == "string" and #resp or type(resp))
        return nil
    end

    local ok, data = pcall(json.decode, resp)
    if not ok or type(data) ~= "table" or type(data.access_token) ~= "string" or data.access_token == "" then
        log.error("util_qqbot_api", "access token 响应异常", "resp_len", #resp,
            "access_token_type", type(type(data) == "table" and data.access_token or nil))
        return nil
    end

    local expires = 7200
    if type(data.expires_in) == "string" or type(data.expires_in) == "number" then
        expires = tonumber(data.expires_in) or 7200
    end
    access_token = data.access_token
    token_expire_at = os.time() + expires
    log.info("util_qqbot_api", "access token 已更新, 有效期", expires .. "s")
    return access_token
end

--- 调用 api.sgroup.qq.com 接口 (自动携带鉴权, 401 时刷新 token 重试一次)
function util_qqbot_api.qqApi(method, path, body_table)
    local url = "https://api.sgroup.qq.com" .. path
    if not checkRestUrl(url) then
        log.error("util_qqbot_api", "URL 校验失败, 拒绝请求", url)
        return nil
    end

    for attempt = 1, 2 do
        local token = util_qqbot_api.getToken()
        if not token then
            return nil
        end
        local headers = {
            ["Content-Type"] = "application/json",
            ["Authorization"] = "QQBot " .. token,
        }
        local body = body_table and json.encode(body_table) or nil
        local code, _, resp = util_http.fetch(config.NETWORK_TIMEOUT_SHORT, method, url, headers, body)
        if code == 401 and attempt == 1 then
            log.warn("util_qqbot_api", "token 失效, 刷新后重试")
            access_token = nil
        else
            return code, resp
        end
    end
end

--- 获取 wss 网关地址 (校验合法后才允许连接)
function util_qqbot_api.getGateway()
    local code, resp = util_qqbot_api.qqApi("GET", "/gateway")
    if code ~= 200 or type(resp) ~= "string" or resp == "" then
        log.error("util_qqbot_api", "获取网关地址失败", "code", code, "resp", resp)
        return nil
    end
    local ok, data = pcall(json.decode, resp)
    if not ok or type(data) ~= "table" or not checkGatewayUrl(data.url) then
        log.error("util_qqbot_api", "网关地址校验失败, 拒绝连接", resp)
        return nil
    end
    log.info("util_qqbot_api", "网关地址", data.url)
    return data.url
end

-- 能力不支持类错误: 只有 400/403/404 才把 markdown/按钮标记为不可用;
-- 网络失败/超时/429 不应永久降级, 下次仍尝试富文本.
local function isCapabilityError(code)
    return code == 400 or code == 403 or code == 404
end

--- 发送消息 (被动/主动通用): markdown -> 按钮键盘逐级降级 (md+按钮 -> 纯md -> 纯文本), 失败自动记住
function util_qqbot_api.postMessage(path, content, msg_id, seq, keyboard, event_id)
    local function trySend(with_md, with_kb, text)
        text = text or content
        local b = {}
        if with_md then
            b.msg_type = 2
            b.markdown = { content = text }
            if with_kb and keyboard then
                b.keyboard = { content = keyboard }
            end
        else
            b.msg_type = 0
            b.content = text
        end
        if msg_id then
            b.msg_id = msg_id
            b.msg_seq = seq or 1
        elseif event_id then
            b.event_id = event_id
        end
        local code, resp = util_qqbot_api.qqApi("POST", path, b)
        local ok = type(code) == "number" and code >= 200 and code < 300
        return ok, code, resp
    end

    -- 未开启 markdown: 纯文本直接发送
    if config.QQBOT_MARKDOWN ~= true then
        local _, code, resp = trySend(false, false)
        return code, resp
    end

    -- 1) markdown + 按钮键盘
    if keyboard and config.QQBOT_BUTTONS == true and kb_available ~= false then
        local ok, code, resp = trySend(true, true)
        if ok then
            md_available, kb_available = true, true
            return code, resp
        end
        log.warn("util_qqbot_api", "markdown+按钮发送失败, 去掉按钮重试", "code", code, "resp", resp)
        if isCapabilityError(code) then
            kb_available = false
        end
    end

    -- 2) 纯 markdown (本次会话已确认不可用则跳过)
    if md_available ~= false then
        local ok, code, resp = trySend(true, false)
        if ok then
            md_available = true
            return code, resp
        end
        log.warn("util_qqbot_api", "markdown 发送失败, 回退纯文本", "code", code, "resp", resp)
        if isCapabilityError(code) then
            md_available = false
        end
    end

    -- 3) 纯文本 (去除 markdown 样式符号)
    local _, code, resp = trySend(false, false, stripMd(content))
    return code, resp
end

--- 同步原生菜单 (单聊窗口底部的官方按钮, PUT /v2/menu, 全局生效, 幂等可重复调用)
function util_qqbot_api.syncMenu()
    local menu = {
        items = {
            { type = "send_message", name = "状态", send_message = "状态" },
            { type = "send_message", name = "短信", send_message = "短信" },
            { type = "send_message", name = "规则", send_message = "规则" },
            { type = "menu", name = "更多", sub_menu_items = {
                { type = "send_message", name = "流量", send_message = "流量" },
                { type = "send_message", name = "测试", send_message = "测试" },
                { type = "send_message", name = "重载规则", send_message = "重载规则" },
                { type = "send_message", name = "飞行模式", send_message = "飞行模式" },
                { type = "send_message", name = "重启", send_message = "重启" },
            } },
        },
    }
    local code, resp = util_qqbot_api.qqApi("PUT", "/v2/menu", { menu = menu })
    if type(code) == "number" and code >= 200 and code < 300 then
        log.info("util_qqbot_api", "原生菜单已同步", resp)
    else
        log.warn("util_qqbot_api", "原生菜单同步失败", "code", code, "resp", resp)
    end
end

--- 新会话/重连后重新探测富文本能力
function util_qqbot_api.resetCapabilities()
    md_available, kb_available = nil, nil
end

return util_qqbot_api
