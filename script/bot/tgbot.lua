local http_client = require "http_client"
local task_manager = require "task_manager"
local text_utf8 = require "text_utf8"

local tgbot = {}
local offset = -1
local headers = { ["Content-Type"] = "application/json" }
local commands = { ["配置"] = true, ["确认"] = true, ["取消"] = true, ["规则"] = true }

local function token()
    local value = config.TGBOT_TOKEN
    return type(value) == "string" and value:match("^%d+:[%w_-]+$") or nil
end

local function request(method, payload, timeout)
    local secret = token()
    if not secret then return false end
    local url = "https://api.telegram.org/bot" .. secret .. "/" .. method
    local code, _, body = http_client.fetch(timeout, "POST", url, headers, json.encode(payload))
    local api_code, retry_after
    if type(body) == "string" then
        local ok, data = pcall(json.decode, body)
        if ok and type(data) == "table" then
            if type(code) == "number" and code >= 200 and code < 300 and data.ok == true then
                return true, data.result
            end
            api_code = tonumber(data.error_code)
            if type(data.parameters) == "table" then
                retry_after = tonumber(data.parameters.retry_after)
            end
        end
    end
    log.warn("tgbot", "Telegram 请求失败", method, "HTTP", code, "业务码", api_code)
    if code == 429 or api_code == 429 then
        local seconds = retry_after and retry_after > 0 and math.min(retry_after, 86400) or 30
        return false, nil, math.ceil(seconds * 1000)
    end
    if method == "getUpdates" and (code == 409 or api_code == 409) then
        log.warn("tgbot", "轮询冲突，请检查 Webhook 或其他轮询客户端")
        return false, nil, 60000
    end
    return false
end

function tgbot.send(chat_id, text)
    if type(chat_id) ~= "string" and type(chat_id) ~= "number" then return false end
    if type(chat_id) == "string" and chat_id:match("^%-?%d+$") then
        chat_id = tonumber(chat_id)
    end
    if type(chat_id) == "number" then
        if chat_id ~= chat_id or chat_id == 0 or math.abs(chat_id) >= 2^52 or chat_id % 1 ~= 0 then return false end
        chat_id = math.floor(chat_id)
    elseif type(chat_id) ~= "string" or not chat_id:match("^@[%w_]+$") then
        return false
    end
    if type(text) ~= "string" or text == "" then return false end
    local ok = request("sendMessage", { chat_id = chat_id, text = text_utf8.utf8Sub(text, 4093) })
    return ok
end

local function replyToAdmin(message)
    if type(message) ~= "table" or type(message.text) ~= "string"
        or type(message.chat) ~= "table" or message.chat.type ~= "private"
        or type(message.from) ~= "table" or message.from.id == nil
        or message.from.id ~= message.chat.id then return end
    local id = tostring(message.from.id)
    for _, admin in ipairs(config.TGBOT_ADMIN_IDS) do
        if tostring(admin) == id then
            local cmd = require("qqbot_text").normalizeInput(message.text):match("^%S+")
            if commands[cmd] then
                local reply = require("qqbot_cmd").handleCommand(message.text, {
                    openid = "telegram:" .. id,
                    private = true,
                })
                tgbot.send(id, reply)
            end
            return
        end
    end
end

local function poll()
    local initial = offset == -1
    local ok, updates, retry_ms = request("getUpdates", {
        offset = offset,
        limit = initial and 1 or 5,
        timeout = initial and 0 or 20,
        allowed_updates = { "message" },
    }, 30000)
    if not ok then
        if retry_ms then sys.wait(retry_ms) end
        return
    end
    if type(updates) ~= "table" then return end
    if initial then offset = 0 end
    for _, update in ipairs(updates) do
        if type(update) == "table" and type(update.update_id) == "number" and update.update_id >= offset then
            offset = update.update_id + 1
            -- 启动时跳过关机期间积压的管理指令
            if not initial then replyToAdmin(update.message) end
        end
    end
end

function tgbot.start()
    if token() and type(config.TGBOT_ADMIN_IDS) == "table" and #config.TGBOT_ADMIN_IDS > 0 then
        task_manager.createLoop("tgbot_poll", poll, 5000)
    end
end

return tgbot
