-- PC 端冒烟测试 (Lua 5.3+)
-- 用途: 在无设备环境下加载全部模块, 并对转发/定位/备用通知等纯逻辑做回归检查。
-- 用法: 在仓库根目录执行 `lua tools/smoke_test.lua`
-- 注意: 本测试使用桩替代 LuatOS 硬件/网络 API, 不能替代真机烧录验证。

local function join(a, b)
    return (a:gsub("[/\\]+$", "")) .. "/" .. b
end

local here = (arg and arg[0] or "tools/smoke_test.lua"):match("^(.*)[/\\][^/\\]*$") or "."
local root = join(here, "..")
local module_paths = { join(root, "script/?.lua") }
for _, dir in ipairs({ "bot", "core", "device", "forward", "net", "sms" }) do
    module_paths[#module_paths + 1] = join(root, "script/" .. dir .. "/?.lua")
end
module_paths[#module_paths + 1] = package.path
package.path = table.concat(module_paths, ";")

-- Fengari 等精简解释器可能未实现 lua_gc
local real_gc = collectgarbage
collectgarbage = function(opt)
    local ok, res = pcall(real_gc, opt)
    if ok then return res end
    return 0
end

-- LuatOS 扩展的 URL 编码 (PC Lua 无此函数)
if not string.urlEncode then
    function string.urlEncode(s)
        return (tostring(s):gsub("[^%w%-_%.~]", function(c)
            return string.format("%%%02X", string.byte(c))
        end))
    end
end

local logs = {}
local function log_at(level)
    return function(tag, ...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[#parts + 1] = tostring(select(i, ...))
        end
        logs[#logs + 1] = level .. " " .. tostring(tag) .. " " .. table.concat(parts, " ")
    end
end
log = { info = log_at("I"), warn = log_at("W"), error = log_at("E"), debug = log_at("D"),
        setLevel = function() end }

local function log_contains(pat)
    for _, line in ipairs(logs) do
        if line:find(pat, 1, true) then return true end
    end
    return false
end

config = dofile(join(root, "script/config.example.lua"))

local sys_events = {}
local sys_subs = {}
sys = {
    taskInit = function() return 0 end,
    subscribe = function(name, fn) sys_subs[name] = fn end,
    publish = function(name, ...)
        sys_events[name] = { ... }
    end,
    wait = function() end,
    waitUntil = function(name, timeout)
        local v = sys_events[name]
        if v then
            sys_events[name] = nil
            return true, table.unpack(v)
        end
        return false
    end,
    timerStart = function() return 0 end,
    timerLoopStart = function() return 0 end,
    timerStop = function() end,
    run = function() end,
}
sysplus = {
    -- 同步执行任务体, 让转发/定位逻辑可在 PC 上完整走一遍
    taskInitEx = function(func)
        local co = coroutine.create(func)
        local ok, err = coroutine.resume(co)
        if not ok then error(err) end
        return co
    end,
    taskDel = function() end,
    waitMsg = function() return nil end,
}

local fskv_store = {}
fskv = {
    init = function() return true end,
    set = function(k, v) fskv_store[k] = v; return true end,
    get = function(k) return fskv_store[k] end,
    del = function(k) fskv_store[k] = nil; return true end,
    iter = function() return nil end,
    next = function() return nil end,
    status = function() return 0, 0, 0 end,
}
mobile = {
    simid = function() return 0 end,
    status = function() return 1 end,
    number = function() return "" end,
    imsi = function() return "460001234567890" end,
    iccid = function() return "89860000000000000000" end,
    imei = function() return "860000000000000" end,
    rsrp = function() return -80 end,
    csq = function() return 20 end,
    rsrq = function() return -10 end,
    snr = function() return 10 end,
    getCellInfo = function() return {} end,
    reqCellInfo = function() return true end,
    setAuto = function() end,
    flymode = function() end,
    simPin = function() return true end,
    PIN_VERIFY = 1,
}
sms = {
    setNewSmsCb = function(cb) sms._cb = cb end,
    send = function() return true end,
}
socket = {
    setDNS = function() return true end,
    sntp = function() return true end,
    create = function() return nil end,
    config = function() return true end,
    close = function() end,
    release = function() end,
    read = function() return true, "" end,
    tx = function() return true, false, true end,
}
local http_stub
http_stub = {
    _last = nil, _code = 200, _body = "ok",
    request = function(method, url, headers, body)
        http_stub._last = { method = method, url = url, headers = headers, body = body }
        return { wait = function() return http_stub._code, {}, http_stub._body end }
    end,
}
http = http_stub
crypto = {
    base64_encode = function(s) return s end,
    hmac_sha256 = function()
        return {
            fromHex = function(self) return self end,
            toBase64 = function(self) return self end,
            urlEncode = function(self) return "sig" end,
        }
    end,
}
uart = {
    setup = function() end,
    on = function() end,
    read = function() return "" end,
    write = function() return true end,
    NONE = 0,
}
gpio = { setup = function() return true end, get = function() return 1 end, PULLUP = 0 }
pm = { lastReson = function() return 0 end }
wdt = { init = function() end, feed = function() end }
mcu = { ticks = function() return 1000 end }
adc = {
    CH_VBAT = 1,
    open = function() return true end,
    read = function() return 100, 4000 end,
    close = function() end,
}
iconv = { open = function() return nil end, close = function() end }
rtos = { bsp = function() return "AIR780EHV" end, restart = function() end }
pwm = { open = function() end, close = function() end }
json = {
    encode = function(v)
        if type(v) ~= "table" then
            return tostring(v)
        end
        local parts = {}
        for k, val in pairs(v) do
            local enc
            if type(val) == "number" or type(val) == "boolean" then
                enc = tostring(val)
            else
                enc = '"' .. tostring(val):gsub('"', '\\"') .. '"'
            end
            parts[#parts + 1] = '"' .. tostring(k) .. '":' .. enc
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end,
    -- 仅用于冒烟测试的简化 JSON 对象解析, 覆盖 {"code":123,"msg":"..."} 这类扁平响应
    decode = function(s)
        if type(s) ~= "string" then return nil end
        local t = {}
        for k, v in s:gmatch('"([%w_]+)"%s*:%s*"?([^",}]+)"?') do
            if v == "true" then
                t[k] = true
            elseif v == "false" then
                t[k] = false
            else
                t[k] = tonumber(v) or v
            end
        end
        return t
    end,
}
websocket = nil

local lbsloc_calls = {}
local libnet_stub = {
    connect = function() return true end,
    tx = function() return true end,
    wait = function() return true, true end,
    close = function() end,
}
package.preload["libnet"] = function() return libnet_stub end
package.preload["lbsLoc"] = function()
    return {
        request = function(cb, reqAddr, timeout, productKey)
            lbsloc_calls[#lbsloc_calls + 1] = {
                cb = cb, reqAddr = reqAddr, timeout = timeout, productKey = productKey,
            }
        end,
        version = function() return "test" end,
    }
end
package.preload["config"] = function() return config end
package.preload["sys"] = function() return sys end
package.preload["sysplus"] = function() return sysplus end

local ok, err = pcall(dofile, join(root, "script/main.lua"))
assert(ok, "main.lua 加载失败: " .. tostring(err))
assert(forward_rules and notify_queue and cell_location and mobile_service and qqbot)
print("PASS 模块加载")

-- 0) 日志脱敏开关
assert(log_redact.sms("验证码 123456"):find("内容已隐藏", 1, true), "短信日志未默认脱敏")
config.LOG_SMS_CONTENT = true
assert(log_redact.sms("验证码 123456") == "验证码 123456", "LOG_SMS_CONTENT 开关无效")
config.LOG_SMS_CONTENT = false
assert(log_redact.maskNumber("+8613800138000") == "+86****8000", "号码打码异常")
assert(mobile_service.isNetworkRegistered(1) == true, "本地注册判断异常")
assert(mobile_service.isNetworkRegistered(5) == true, "漫游注册判断异常")
assert(mobile_service.isNetworkRegistered(0) == false, "未注册判断异常")
assert(mobile_service.queryTraffic() == true, "流量查询短信未提交")
local saved_sms_send_q = sms.send
sms.send = function() error("mock queryTraffic failure") end
local ok_q, res_q = pcall(mobile_service.queryTraffic)
assert(ok_q and res_q == false, "queryTraffic 异常未兜底")
sms.send = saved_sms_send_q
assert(mobile_service.flymodeCycle(1) == false, "桩环境 flymodeCycle 应返回 false")
print("PASS 日志脱敏与网络注册判断")

-- 0a0) 配置归一化
local ucfg = require "config_normalize"
local test_cfg = {
    NETWORK_TIMEOUT_SHORT = "bad",
    FLYMODE_THRESHOLD = 0,
    FLYMODE_INTERVAL = 0,
    POWERKEY_PIN = "35",
    NETLED_PIN = true,
    BOOT_NOTIFY = "yes",
    LOG_SMS_CONTENT = "false",
}
ucfg.normalize(test_cfg)
assert(test_cfg.NETWORK_TIMEOUT_SHORT == 10000, "超时类型回退失败")
assert(test_cfg.FLYMODE_THRESHOLD == 4, "阈值范围回退失败")
assert(test_cfg.FLYMODE_INTERVAL == 0, "0 间隔应保留为关闭")
assert(test_cfg.POWERKEY_PIN == nil, "引脚类型回退失败")
assert(test_cfg.NETLED_PIN == nil, "LED 引脚类型回退失败")
assert(test_cfg.BOOT_NOTIFY == false, "布尔类型回退失败")
assert(test_cfg.LOG_SMS_CONTENT == false, "日志正文开关布尔回退失败")
test_cfg.ROLE = "slave"
test_cfg.FALLBACK_LOCAL_NUMBER = {}
test_cfg.FORWARD_RULES = "bad"
test_cfg.FEISHU_WEBHOOK = 123
test_cfg.PIN_CODE = {}
ucfg.normalize(test_cfg)
assert(test_cfg.ROLE == "SLAVE", "ROLE 归一化失败")
assert(test_cfg.FALLBACK_LOCAL_NUMBER == "", "备用号码类型回退失败")
assert(type(test_cfg.FORWARD_RULES) == "table", "转发规则表回退失败")
assert(test_cfg.FEISHU_WEBHOOK == "", "webhook 类型回退失败")
assert(test_cfg.PIN_CODE == "", "PIN 类型回退失败")
test_cfg.PIN_CODE = 123456
test_cfg.QQBOT_SECRET = 987654321
ucfg.normalize(test_cfg)
assert(test_cfg.PIN_CODE == "" and test_cfg.QQBOT_SECRET == "", "敏感字符串回退失败")
assert(not log_contains("123456"), "PIN 明文进入日志")
assert(not log_contains("987654321"), "Qbot secret 明文进入日志")
print("PASS 配置归一化")

-- 0a) Webhook 签名辅助
local webhook = require "webhook_sign"
local fs_ts, fs_sign = webhook.feishuSign("secret")
assert(type(fs_ts) == "string" and fs_sign == "sig", "飞书签名辅助异常")
local dt_ts, dt_sign = webhook.dingtalkSign("secret")
assert(dt_ts:sub(-3) == "000" and dt_sign == "sig", "钉钉签名辅助异常")
print("PASS Webhook 签名辅助")

-- 0b) Qbot URL 白名单与夜间窗口
local qnet = require "qqbot_net"
assert(qnet.checkRestUrl("https://api.bot.qq.com/app/getAppAccessToken"), "REST 白名单误拒")
assert(qnet.checkRestUrl("https://api.sgroup.qq.com/v2/users/x/messages"), "REST 白名单误拒 sgroup")
assert(not qnet.checkRestUrl("https://api.bot.qq.com@evil.com/"), "userinfo 绕过未拒绝")
assert(not qnet.checkRestUrl("https://api.bot.qq.com.evil.com/"), "域名后缀绕过未拒绝")
assert(not qnet.checkRestUrl("http://127.0.0.1/"), "IP 直连未拒绝")
assert(not qnet.checkRestUrl("http://api.bot.qq.com/app/getAppAccessToken"), "REST 明文 http 未拒绝")
assert(qnet.checkGatewayUrl("wss://api.sgroup.qq.com/websocket"), "网关白名单误拒")
assert(not qnet.checkGatewayUrl("wss://api.sgroup.qq.com.evil.com/websocket"), "网关后缀绕过未拒绝")
assert(not qnet.checkGatewayUrl("ws://127.0.0.1/"), "网关 IP 未拒绝")
assert(not qnet.checkGatewayUrl("ws://api.sgroup.qq.com/websocket"), "网关明文 ws 未拒绝")
assert(qnet.nightWindowRemaining() == 0, "夜间省流关闭时应返回 0")
assert(qnet.isValidOpenid("A1B2C3-D4_E5"), "合法 openid 被拒绝")
assert(not qnet.isValidOpenid("bad/openid"), "路径注入 openid 未拒绝")
assert(not qnet.isValidOpenid(""), "空 openid 未拒绝")
assert(not qnet.isValidOpenid(nil), "nil openid 未拒绝")
local saved_night_save, saved_night_start = config.QQBOT_NIGHT_SAVE, config.QQBOT_NIGHT_START
config.QQBOT_NIGHT_SAVE, config.QQBOT_NIGHT_START = true, "bad"
assert(qnet.nightWindowRemaining() == 0 and qnet.nightWindowRemaining() == 0, "非法夜间配置处理异常")
config.QQBOT_NIGHT_SAVE, config.QQBOT_NIGHT_START = saved_night_save, saved_night_start
print("PASS Qbot URL 白名单/夜间窗口")

-- 0b2) Qbot REST 客户端: token 缓存 + 主动消息 URL
local qapi = require "qqbot_api"
local saved_appid, saved_secret = config.QQBOT_APPID, config.QQBOT_SECRET
local saved_md_flag = config.QQBOT_MARKDOWN
config.QQBOT_APPID, config.QQBOT_SECRET = "app", "secret"
config.QQBOT_MARKDOWN = false
http_stub._code, http_stub._body = 200, '{"access_token":"tok","expires_in":7200}'
assert(qapi.getToken() == "tok", "Qbot token 获取失败")
assert(qapi.getCachedToken() == "tok", "Qbot token 缓存失败")
assert(qapi.postMessage("/v2/users/test/messages", "hi") == 200, "Qbot 主动消息失败")
assert(http_stub._last.url == "https://api.sgroup.qq.com/v2/users/test/messages", "Qbot 消息 URL 错误")
http_stub._body = '{"url":"wss://api.sgroup.qq.com/websocket"}'
assert(qapi.getGateway() == "wss://api.sgroup.qq.com/websocket", "Qbot 网关获取失败")
config.QQBOT_APPID, config.QQBOT_SECRET = saved_appid, saved_secret
config.QQBOT_MARKDOWN = saved_md_flag
http_stub._code, http_stub._body = 200, "ok"
qapi.resetCapabilities()
print("PASS Qbot REST 客户端")

-- 0c) 备用通知队列: 配置备用渠道才入队, 未配置直接丢弃
local function get_upvalue(fn, name)
    local i = 1
    while true do
        local n, v = debug.getupvalue(fn, i)
        if not n then return nil end
        if n == name then return v end
        i = i + 1
    end
end
local queued_messages = get_upvalue(notify_queue.add, "msg_queue")
assert(type(queued_messages) == "table", "无法获取备用通知队列")
for i = #queued_messages, 1, -1 do queued_messages[i] = nil end
config.FEISHU_WEBHOOK = "https://example.com/hook"
assert(notify_queue.add("queue-test") == true, "备用通知入队未返回 true")
assert(#queued_messages == 1 and queued_messages[1].channel == "feishu", "备用通知未入队")
assert(notify_queue.add(123) == true, "非字符串通知入队未返回 true")
assert(#queued_messages == 2 and queued_messages[2].msg == "123", "非字符串通知内容未转换")
assert(notify_queue.add("channel-filter", { 123, "feishu" }) == true, "非法渠道过滤失败")
assert(#queued_messages == 3 and queued_messages[3].channel == "feishu", "非法渠道未过滤")
assert(notify_queue.add("bad-channel", { "bogus" }) == false, "未知渠道应直接丢弃")
assert(#queued_messages == 3, "未知渠道不应入队")
assert(notify_queue.add({ true, 123 }, { "feishu" }) == true, "表消息元素类型未兼容")
assert(#queued_messages == 4 and queued_messages[4].msg == "true\n123", "表消息转换错误")
config.FEISHU_WEBHOOK = ""
for i = #queued_messages, 1, -1 do queued_messages[i] = nil end
assert(notify_queue.add("drop-test") == false, "未配置备用渠道应返回 false")
assert(#queued_messages == 0, "未配置备用渠道仍入队")
config.FILTER_BOOT_NOTIFY = true
assert(notify_queue.add("#BOOT_TEST") == false, "上线通知过滤应返回 false")
config.FILTER_BOOT_NOTIFY = false
print("PASS 备用通知队列")

-- 0c1) 备用通知轮询: 成功后出队; 失败后重试并持久化 #SMS
local poll_fn = get_upvalue(notify_queue.startPoll, "poll")
assert(type(poll_fn) == "function", "无法获取备用通知 poll")
config.FEISHU_WEBHOOK = "https://example.com/hook"
http_stub._code, http_stub._body = 200, '{"code":0}'
for i = #queued_messages, 1, -1 do queued_messages[i] = nil end
notify_queue.add("poll-success")
poll_fn()
assert(#queued_messages == 0, "发送成功的通知未出队")
http_stub._code, http_stub._body = -4, ""
notify_queue.add("#SMS poll-fail")
local fail_item = queued_messages[1]
local original_wait_until = sys.waitUntil
sys.waitUntil = function(...)
    assert(fskv_store[fail_item.id] ~= nil, "断网等待前未保存失败通知")
    return original_wait_until(...)
end
poll_fn()
sys.waitUntil = original_wait_until
assert(#queued_messages == 1 and queued_messages[1].retry == 1, "发送失败未重新入队")
assert(fail_item and fskv_store[fail_item.id] ~= nil, "首次失败未写入 fskv")
fskv_store[fail_item.id] = nil
queued_messages[1] = nil

-- 同一通知的两条投递分别持久化，一条成功只清理自己的记录
config.WECOM_WEBHOOK = "https://example.com/wecom"
notify_queue.add("#SMS multi-channel", { "feishu", "wecom" })
local feishu_item, wecom_item = queued_messages[1], queued_messages[2]
poll_fn()
poll_fn()
assert(feishu_item.id ~= wecom_item.id, "多渠道投递共用持久化键")
assert(fskv_store[feishu_item.id] and fskv_store[wecom_item.id], "多渠道失败记录未独立保存")
http_stub._code, http_stub._body = 200, '{"code":0}'
poll_fn()
assert(not fskv_store[feishu_item.id] and fskv_store[wecom_item.id], "成功投递清除了其他渠道的失败记录")
poll_fn()
assert(not fskv_store[wecom_item.id] and #queued_messages == 0, "所有投递成功后未清理")
config.WECOM_WEBHOOK = ""
config.FEISHU_WEBHOOK = ""
http_stub._code, http_stub._body = 200, "ok"
print("PASS 备用通知轮询")

-- 0c3) Qbot 指令分发
local qcmd = require("qqbot_cmd").handleCommand
local saved_rules = config.FORWARD_RULES
local saved_filter = config.FILTER_BOOT_NOTIFY
local base_rules = {
    { channel = "feishu", keyword = "旧关键词", webhook = "https://example.com/feishu" },
    { channel = "wecom", keyword = "other", webhook = "https://example.com/wecom" },
}
config.FORWARD_RULES = base_rules
runtime_config.load()
local private = { openid = "config-admin", private = true }
local group = { openid = private.openid }
assert(qcmd("配置 上线 开", group):find("私聊"), "群聊可发起修改")
assert(qcmd("配置 上线 开", private):find("待确认"), "无法提交修改")
assert(qcmd("确认", group):find("私聊") and not config.FILTER_BOOT_NOTIFY, "群聊可确认修改")
assert(qcmd("确认", private):find("已保存") and config.FILTER_BOOT_NOTIFY, "私聊确认未生效")
local original_set = fskv.set
fskv.set = function() return false end
assert(qcmd("配置 上线 关", private):find("待确认"))
assert(qcmd("确认", private):find("保存失败") and config.FILTER_BOOT_NOTIFY, "写入失败后仍修改了运行配置")
fskv.set = original_set
assert(qcmd("配置 规则 1 关键词 新关键词", private):find("待确认"))
assert(qcmd("确认", private):find("已保存"))
assert(qcmd("配置 规则 1 目标 2", private):find("待确认"))
assert(qcmd("确认", private):find("已保存"))
assert(qcmd("配置 规则 1 启用 关", private):find("待确认"))
assert(qcmd("确认", private):find("已保存"))
assert(forward_rules.getRules()[1].enabled == false)
config.FORWARD_RULES, config.FILTER_BOOT_NOTIFY = base_rules, false
runtime_config.load()
assert(config.FILTER_BOOT_NOTIFY and config.FORWARD_RULES[1].enabled == false, "重启后未恢复开关")
assert(config.FORWARD_RULES[1].keyword == "新关键词" and config.FORWARD_RULES[1].channel == "wecom"
    and config.FORWARD_RULES[1].webhook == base_rules[2].webhook, "重启后未恢复规则与目标")
assert(qcmd("配置 恢复", private):find("待确认") and qcmd("确认", private):find("已保存"))
assert(not config.FILTER_BOOT_NOTIFY and config.FORWARD_RULES[1].keyword == "旧关键词", "恢复出厂配置失败")
config.FORWARD_RULES, config.FILTER_BOOT_NOTIFY = saved_rules, saved_filter
fskv.del("qqbot_config_v1")
runtime_config.load()
forward_rules.reloadRules()
print("PASS Qbot 私聊配置、持久化及恢复")

-- Telegram 转发和私聊管理共用运行配置，确认操作按平台与用户隔离
local tg_poll = get_upvalue(tgbot.start, "poll")
config.TGBOT_TOKEN, config.TGBOT_ADMIN_IDS = "123:demo-token", { "42" }
http_stub._code, http_stub._body = 200, '{"ok":true}'
assert(tgbot.send("-100123", "测试通知"), "Telegram 推送失败")
assert(http_stub._last.url:match("/sendMessage$") and http_stub._last.body:find('"chat_id":-100123', 1, true))
assert(not tgbot.send("4503599627370496", "超范围的聊天 ID"))
assert(not tgbot.send(42.5, "非整数聊天 ID"))
http_stub._body = '{"ok":false}'
assert(not tgbot.send("-100123", "测试失败响应"), "Telegram 业务错误被当作成功")
config.FORWARD_RULES = { { channel = "telegram", keyword = "all", chat_id = "-100123" } }
forward_rules.reloadRules()
http_stub._body = '{"ok":true}'
assert(forward_rules.forwardSms("Telegram rule", "10086", "") and http_stub._last.url:match("/sendMessage$"))
config.FORWARD_RULES = saved_rules
forward_rules.reloadRules()

local original_decode = json.decode
local updates = {}
json.decode = function(body)
    if body == "telegram-updates" then return { ok = true, result = updates } end
    if body == "telegram-rate-limit" then
        return { ok = false, error_code = 429, parameters = { retry_after = 17 } }
    end
    return original_decode(body)
end
local original_wait = sys.wait
local tg_delay
sys.wait = function(ms) tg_delay = ms end
http_stub._code, http_stub._body = 429, "telegram-rate-limit"
tg_poll()
assert(tg_delay == 17000, "Telegram 未按服务端限流时间退避")
http_stub._code, http_stub._body = 409, '{"ok":false,"error_code":409}'
tg_poll()
assert(tg_delay == 60000, "Telegram 轮询冲突后未退避")
sys.wait = original_wait
http_stub._code = 200
local function telegramUpdate(update_id, id, chat_type, command)
    updates = { { update_id = update_id, message = {
        from = { id = id }, chat = { id = id, type = chat_type }, text = command,
    } } }
    http_stub._body = "telegram-updates"
    tg_poll()
end
telegramUpdate(1, 42, "private", "配置 上线 开")
assert(http_stub._last.url:match("/getUpdates$"), "启动时执行了积压指令")
telegramUpdate(2, 43, "private", "配置 上线 开")
assert(http_stub._last.url:match("/getUpdates$"), "Telegram 非管理员收到指令回复")
telegramUpdate(3, 42, "group", "配置 上线 开")
assert(http_stub._last.url:match("/getUpdates$"), "Telegram 群聊可进入配置")
telegramUpdate(4, 42, "private", "配置 上线 开")
assert(http_stub._last.body:find("待确认", 1, true), "Telegram 私聊未提交配置")
assert(qcmd("确认", { openid = "42", private = true }):find("没有待确认"), "QQ 可确认 Telegram 操作")
telegramUpdate(5, 42, "private", "确认")
assert(config.FILTER_BOOT_NOTIFY and http_stub._last.body:find("已保存", 1, true), "Telegram 私聊确认未生效")
json.decode = original_decode
config.TGBOT_TOKEN, config.TGBOT_ADMIN_IDS = nil, nil
config.FORWARD_RULES, config.FILTER_BOOT_NOTIFY = saved_rules, saved_filter
fskv.del("qqbot_config_v1")
runtime_config.load()
forward_rules.reloadRules()
http_stub._code, http_stub._body = 200, "ok"
print("PASS Telegram 转发与私聊管理")

-- 旧 WebSocket 回调及其延迟的断开任务不能关闭新连接
local qq_main = get_upvalue(qqbot.start, "qqbotMainTask")
local connect_ws = get_upvalue(qq_main, "connectWs")
local original_task_init = sys.taskInit
local disconnect_tasks, sockets = {}, {}
sys.taskInit = function(fn) disconnect_tasks[#disconnect_tasks + 1] = fn end
websocket = { create = function()
    local ws = {
        autoreconn = function() end,
        on = function(self, callback) self.callback = callback end,
        connect = function() return true end,
        close = function(self)
            self.closed = true
            self.callback(self, "disconnect")
        end,
    }
    sockets[#sockets + 1] = ws
    return ws
end }
assert(connect_ws("wss://example.com"))
sockets[1].callback(sockets[1], "disconnect")
assert(connect_ws("wss://example.com"))
sockets[1].callback(sockets[1], "disconnect")
assert(#disconnect_tasks == 1, "旧连接回调仍能排入断开任务")
disconnect_tasks[1]()
assert(not sockets[2].closed, "旧连接的断开任务关闭了新连接")
local gateway_handler = get_upvalue(sockets[2].callback, "handleWsMessage")
local saved_menu = config.QQBOT_MENU
config.QQBOT_MENU = false
json.decode = function(body)
    if body == "test-ready" then return { op = 0, s = 1, t = "READY", d = { session_id = "test-session" } } end
    return original_decode(body)
end
sockets[2].callback(sockets[2], "recv", "test-ready", 1)
sockets[2].callback(sockets[2], "recv", '{"op":9,"d":true}', 1)
assert(get_upvalue(gateway_handler, "session_id") == "test-session", "可恢复会话被清除")
disconnect_tasks[2]()
assert(sockets[2].closed, "当前连接未正常关闭")
assert(connect_ws("wss://example.com"))
sockets[3].callback(sockets[3], "recv", '{"op":9,"d":false}', 1)
assert(get_upvalue(gateway_handler, "session_id") == nil, "不可恢复会话未清除")
disconnect_tasks[3]()
config.QQBOT_MENU, json.decode = saved_menu, original_decode
sys.taskInit, websocket = original_task_init, nil
print("PASS Qbot WebSocket 重连隔离")
assert(type(qcmd) == "function", "无法定位 Qbot handleCommand")
config.QQBOT_BUTTONS = false
local help_text = qcmd("帮助")
assert(type(help_text) == "string" and help_text:find("指令菜单", 1, true), "Qbot 帮助菜单异常")
local status_text = qcmd("状态")
assert(type(status_text) == "string" and status_text:find("设备状态", 1, true), "Qbot 状态指令异常")
local rules_text = qcmd("规则")
assert(type(rules_text) == "string" and rules_text:find("转发规则", 1, true), "Qbot 规则指令异常")
local unknown_text = qcmd("不存在的指令xyz")
assert(unknown_text:find("未知指令", 1, true), "Qbot 未知指令处理异常")
local reboot_text = qcmd("重启", { openid = "A1B2" })
assert(reboot_text:find("确认重启设备", 1, true), "Qbot 重启确认异常")
local cancel_text = qcmd("取消", { openid = "A1B2" })
assert(cancel_text:find("取消", 1, true), "Qbot 取消操作异常")
print("PASS Qbot 指令分发")

-- 0c2) 来电号码为空时通知不应崩溃
local saved_cc = cc
cc = { lastNum = function() return nil end }
assert(pcall(sys_subs["CC_IND"], "INCOMINGCALL"), "来电通知空号码异常")
assert(pcall(sys_subs["CC_IND"], "DISCONNECTED"), "挂断通知空号码异常")
cc = {}
assert(pcall(sys_subs["CC_IND"], "INCOMINGCALL"), "cc 缺少 lastNum 时通知异常")
cc = saved_cc
print("PASS 来电空号码通知")

-- 0c4) 电源键模块: false 显式关闭; 指定 GPIO 时注册长按事件
local pkey = require "power_key"
config.POWERKEY_PIN = false
assert(pkey.init() == false, "POWERKEY_PIN=false 未关闭电源键")
config.POWERKEY_PIN = 27
assert(pkey.init() == true, "指定电源键 GPIO 初始化失败")
assert(type(sys_subs["POWERKEY_LONG_PRESS"]) == "function", "长按事件未注册")
sys_subs["POWERKEY_LONG_PRESS"](3000)
local saved_gpio_pk = gpio.setup
gpio.setup = function() error("mock powerkey gpio failure") end
config.POWERKEY_PIN = 99
assert(pkey.init() == false, "电源键 GPIO 异常未兜底")
gpio.setup = saved_gpio_pk
config.POWERKEY_PIN = nil
print("PASS 电源键初始化")

-- 0c5) 短信控制白名单
local scmd = require "sms_cmd"
local saved_admins = config.SMS_ADMIN_NUMBERS
local saved_sms_send = sms.send
local sent_num, sent_text
config.SMS_ADMIN_NUMBERS = { "13800138000" }
sms.send = function(num, text)
    sent_num, sent_text = num, text
    return true
end
assert(scmd.handle("13800138000", "SMS,13900001111,hello", "t") == true, "管理员 SMS 控制未执行")
assert(sent_num == "13900001111" and sent_text == "hello", "SMS 控制内容错误")
sent_num, sent_text = nil, nil
assert(scmd.handle("13700000000", "SMS,13900001111,hello", "t") == false, "非管理员 SMS 控制未拒绝")
assert(sent_num == nil, "非管理员仍然发送了短信")
assert(scmd.handle("13800138000", "普通短信", "t") == false, "普通短信不应触发控制")
sms.send = function() error("mock sms.send exception") end
local ok_exc, res_exc = pcall(scmd.handle, "13800138000", "SMS,13900001111,hello", "t")
assert(ok_exc and res_exc == false, "sms.send 异常未兜底")
sms.send = saved_sms_send
config.SMS_ADMIN_NUMBERS = saved_admins
print("PASS 短信控制白名单")

-- 0a) Qbot 纯文本辅助
local qqtext = require "qqbot_text"
assert(qqtext.maskNumber("13800138000") == "138****8000", "Qbot 号码打码异常")
assert(qqtext.strWidth("中a") == 3, "Qbot 显示宽度异常")
assert(qqtext.stripMd("**粗体** [链接](https://example.com) `code`") == "粗体 链接 https://example.com code", "Qbot stripMd 异常")
assert(qqtext.normalizeInput("　／状态　") == "状态", "Qbot 全角/斜杠归一异常")
assert(qqtext.normalizeInput(" @bot /状态 ") == "状态", "Qbot @前缀/斜杠归一异常")
local long_s = string.rep("a", 10) .. "中文"
local truncated = qqtext.utf8Sub(long_s, 11)
assert(truncated:sub(-3) == "…" and #truncated <= 16, "Qbot UTF-8 截断异常")
-- 恰好落在多字节字符首字节时不能留下半个字符
assert(qqtext.utf8Sub("abc中", 4) == "abc…", "Qbot UTF-8 首字节边界截断异常")
print("PASS Qbot 文本辅助")

-- 0d0) UTF-8 截断参数兜底
local text_utf8 = require "text_utf8"
assert(text_utf8.utf8Sub("abc", nil) == "abc", "nil 上限应返回原文")
assert(text_utf8.utf8Sub(nil, 10) == "", "nil 内容应返回空串")
assert(text_utf8.utf8Sub("abc", 0) == "…", "0 上限应返回省略号")

-- 0d) Qbot 视图构造
local qview = require "qqbot_view"
assert(qview.buildWelcomeText("abc"):find("abc", 1, true), "欢迎文案缺少 openid")
assert(type(qview.buildRulesList()) == "string", "规则列表构造异常")
assert(qview.buildStatus("RUNNING"):find("设备状态", 1, true), "状态卡片构造异常")
print("PASS Qbot 视图构造")

-- 0e) 非字符串匹配条件不应让规则日志/视图崩溃
config.FORWARD_RULES = {
    { channel = "wecom", regular = 123, webhook = "https://example.com/wecom" },
}
assert(pcall(forward_rules.reloadRules), "非字符串 regular 导致规则初始化崩溃")
assert(type(qview.buildRulesList()) == "string", "非字符串 regular 导致规则列表崩溃")
config.FORWARD_RULES = {}
forward_rules.reloadRules()
print("PASS 规则类型防御")

-- 0b) 短信环形缓存 (fskv 持久化)
for k in pairs(fskv_store) do fskv_store[k] = nil end
sms_store.save("10086", "第一条", "2026-11-29 20:00:00")
sms_store.save("10010", "第二条", "2026-11-29 20:01:00")
sms_store.save("95588", "第三条", "2026-11-29 20:02:00")
assert(sms_store.count() == 3, "短信缓存计数错误")
local recent2 = sms_store.recent(2)
assert(#recent2 == 2, "短信缓存读取条数错误")
assert(recent2[1].content == "第三条" and recent2[2].content == "第二条", "短信缓存顺序错误")
assert(sms_store.recentText(3):find("第三条", 1, true), "短信缓存文本异常")
local saved_md = config.QQBOT_MARKDOWN
config.QQBOT_MARKDOWN = false
assert(not sms_store.recentText(1):find("**", 1, true), "关闭 markdown 后仍输出 **")
config.QQBOT_MARKDOWN = saved_md
print("PASS 短信环形缓存")

-- 1) 定位: productKey 必须显式传给 lbsLoc, 且默认 20 秒超时
cell_location.refresh()
assert(#lbsloc_calls == 1, "lbsLoc 未发起请求")
assert(lbsloc_calls[1].productKey == "v32xEAKsGTIEQxtqgwCldp5aPlcnPs3K", "productKey 未传入")
assert(lbsloc_calls[1].timeout == 20000, "默认超时不是 20000ms")
lbsloc_calls[1].cb(0, 31.23, 121.47, "", "", 0)
local lat, lng, link = cell_location.get()
assert(lat == 31.23 and lng == 121.47 and link:find("31.23", 1, true), "定位缓存/地图链接异常")
assert(link:find("https://", 1, true) == 1, "地图链接应为 https")
print("PASS 定位 productKey 与坐标缓存")

-- 2) custom_post: 表单编码 + 百分号转义 + 模板不被污染
config.FORWARD_RULES = {
    {
        channel = "custom_post", keyword = "all",
        webhook = "https://example.com/hook?key=secret",
        content_type = "application/x-www-form-urlencoded",
        post_body = { title = "T", desp = "msg={msg}" },
    },
}
forward_rules.reloadRules()
http_stub._code, http_stub._body = 200, "ok"
assert(forward_rules.forwardMessage("100% done", "TEST") == true, "规则未命中")
if not (http_stub._last and http_stub._last.body) then
    for _, line in ipairs(logs) do print("  " .. line) end
end
assert(http_stub._last and http_stub._last.body, "custom_post 未发出请求")
assert(http_stub._last.body:find("title=T", 1, true), "表单缺少 title")
assert(http_stub._last.body:find("desp=msg%3D100%25%20done", 1, true),
    "百分号/表单编码错误: " .. tostring(http_stub._last.body))
assert(config.FORWARD_RULES[1].post_body.desp == "msg={msg}", "规则模板被首条消息污染")
print("PASS custom_post 表单编码/百分号/模板隔离")

-- 2c) custom_post 类型误配不应崩溃: post_body/非表、content_type/非串回退默认值
http_stub._code, http_stub._body = 200, "ok"
config.FORWARD_RULES = {
    { channel = "custom_post", keyword = "all", webhook = "https://example.com/hook",
      content_type = 123, post_body = "bad" },
}
forward_rules.reloadRules()
forward_rules.forwardMessage("类型防御", "TEST")
assert(http_stub._last and http_stub._last.body:find("消息通知", 1, true), "forward custom_post 类型防御失败")
config.CUSTOM_POST_URL = "https://example.com/hook"
config.CUSTOM_POST_BODY_TABLE = "bad"
config.CUSTOM_POST_CONTENT_TYPE = 123
local channel_cp = require "notify_channels"
local code_cp = channel_cp.custom_post("类型防御")
assert(code_cp == 200 and http_stub._last.body:find("title=", 1, true), "channel custom_post 类型防御失败")
config.CUSTOM_POST_URL = ""
config.CUSTOM_POST_BODY_TABLE = nil
config.CUSTOM_POST_CONTENT_TYPE = nil
print("PASS custom_post 类型防御")

-- 2b) 业务错误码: HTTP 200 但 errcode/code 非 0 必须判失败
assert(http_client.maskUrl("https://open.feishu.cn/open-apis/bot/v2/hook/demo-token?key=demo#demo") ==
    "https://open.feishu.cn/***", "Webhook 路径或查询串未脱敏")
assert(http_client.maskUrl("https://user:demo@example.com/hook") == "***", "Webhook 用户信息未脱敏")
assert(http_client.errorCode('{"errcode":93000}') == 93000, "errcode 解析失败")
assert(http_client.errorCode('{"code":19021}') == 19021, "code 解析失败")
assert(http_client.errorCode('{"code":0}') == 0, "成功码解析失败")
assert(http_client.errorCode("not-json") == nil, "非 JSON 响应应返回 nil")
local channel_mod = require "notify_channels"
config.FEISHU_WEBHOOK = "https://example.com/feishu"
http_stub._code, http_stub._body = 200, '{"code":19021,"msg":"sign match fail"}'
assert(channel_mod.feishu("x") == 500, "飞书业务错误码未判失败")
http_stub._code, http_stub._body = 200, '{"errcode":93000,"errmsg":"invalid webhook url"}'
config.FEISHU_WEBHOOK = ""
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "all", webhook = "https://example.com/wecom" },
}
forward_rules.reloadRules()
forward_rules.forwardMessage("api-error", "TEST")
assert(log_contains("企业微信发送失败(errcode)"), "企业微信业务错误码未判失败")
assert(log_contains("且未配置备用通知渠道"), "业务失败后兜底提示异常")
print("PASS 渠道业务错误码")

-- 2d) 非字符串 secret 不应触发签名编码错误
config.FEISHU_WEBHOOK = "https://example.com/feishu"
config.FEISHU_SECRET = 123
http_stub._code, http_stub._body = 200, '{"code":0}'
assert(channel_mod.feishu("x") == 200, "非字符串 secret 未回退")
assert(not (http_stub._last.body or ""):find("timestamp", 1, true), "非字符串 secret 仍写入签名")
config.FEISHU_SECRET = ""
config.FORWARD_RULES = {
    { channel = "feishu", keyword = "all", webhook = "https://example.com/feishu", secret = 123 },
}
forward_rules.reloadRules()
forward_rules.forwardMessage("secret-forward", "TEST")
assert(http_stub._last.body and not http_stub._last.body:find("timestamp", 1, true),
    "规则转发非字符串 secret 仍写入签名")
print("PASS secret 类型防御")

-- 2e) 钉钉裸 webhook 加签时使用 ? 分隔, 避免生成无效 URL
local saved_dt_url, saved_dt_secret = config.DINGTALK_WEBHOOK, config.DINGTALK_SECRET
config.DINGTALK_WEBHOOK = "https://example.com/ding"
config.DINGTALK_SECRET = "secret"
http_stub._code, http_stub._body = 200, '{"errcode":0}'
local ch_dt = require "notify_channels"
assert(ch_dt.dingtalk("x") == 200, "钉钉裸 URL 加签失败")
assert(http_stub._last.url:find("?timestamp=", 1, true), "钉钉裸 URL 未使用 ? 分隔")
config.FORWARD_RULES = {
    { channel = "dingding", keyword = "all", webhook = "https://example.com/ding", secret = "secret" },
}
forward_rules.reloadRules()
forward_rules.forwardMessage("ding-url", "TEST")
assert(http_stub._last.url:find("?timestamp=", 1, true), "规则钉钉裸 URL 未使用 ? 分隔")
config.DINGTALK_WEBHOOK, config.DINGTALK_SECRET = saved_dt_url, saved_dt_secret
config.FORWARD_RULES = {}
forward_rules.reloadRules()
print("PASS 钉钉 URL 分隔")

-- 2f) 企业微信成功路径 (拆分 forward_channels 后仍走通)
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "all", webhook = "https://example.com/wecom" },
}
forward_rules.reloadRules()
http_stub._code, http_stub._body = 200, '{"errcode":0}'
forward_rules.forwardMessage("wecom-ok", "TEST")
assert(log_contains("企业微信发送成功"), "企业微信成功路径未执行")
config.FORWARD_RULES = {}
forward_rules.reloadRules()
print("PASS 企业微信渠道")

-- 3) regular = "all" 只按字面正则匹配, 不应等价于 keyword all
config.FORWARD_RULES = {
    { channel = "wecom", regular = "all", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
assert(forward_rules.forwardMessage("hello", "TEST") == false, "regular=all 误匹配任意消息")
assert(forward_rules.forwardMessage("all", "TEST") == true, "regular=all 未匹配字面 all")
print("PASS regular=all 语义")

-- 3b) keyword 是字面匹配, 不是 Lua pattern
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "100%", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
http_stub._code, http_stub._body = 200, '{"errcode":0}'
assert(forward_rules.forwardMessage("充值100%成功", "TEST") == true, "keyword 含 % 未按字面匹配")
assert(forward_rules.forwardMessage("没有匹配内容", "TEST") == false, "keyword 含 % 误匹配")
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "a+b", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
assert(forward_rules.forwardMessage("前缀a+b后缀", "TEST") == true, "keyword 含 + 未按字面匹配")
assert(forward_rules.forwardMessage("前缀ab后缀", "TEST") == false, "keyword 含 + 被当成 pattern")
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "ALL", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
assert(forward_rules.forwardMessage("任意内容", "TEST") == true, "keyword ALL 未匹配全部")
print("PASS keyword 字面匹配")

-- 3c) 规则配置校验: 同时配置 keyword/regular 时提示以 regular 为准
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "x", regular = "y", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
assert(log_contains("同时配置 keyword 与 regular"), "规则配置冲突未提示")
print("PASS 规则配置校验")

-- 3d) forwardSms 参数防御 (sender/time 为空不应触发拼接错误)
config.FORWARD_RULES = {}
forward_rules.reloadRules()
config.FEISHU_WEBHOOK, config.DINGTALK_WEBHOOK, config.WECOM_WEBHOOK, config.CUSTOM_POST_URL = "", "", "", ""
assert(pcall(forward_rules.forwardSms, "裸短信", nil, nil), "forwardSms 空 sender/time 异常")
assert(forward_rules.forwardSms("裸短信", nil, nil) == false, "无规则/无备用渠道应返回 false")
print("PASS forwardSms 参数防御")

-- 4) 全部转发失败 -> 自动进入备用通知队列
config.FEISHU_WEBHOOK = "https://example.com/hook?key=x"
config.DINGTALK_WEBHOOK, config.WECOM_WEBHOOK, config.CUSTOM_POST_URL = "", "", ""
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "all", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
http_stub._code, http_stub._body = -4, ""
forward_rules.forwardMessage("fallback-test", "TEST")
assert(log_contains("转入备用通知队列"), "转发失败未进入备用通知队列")
assert(notify_queue.hasChannel() == true, "备用渠道检测异常")
print("PASS 转发失败兜底")

-- 4b) 单条渠道抛异常不能跳过后续/兜底
config.FEISHU_WEBHOOK = "https://example.com/hook?key=x"
config.FORWARD_RULES = {
    { channel = "wecom", keyword = "all", webhook = "https://example.com/wecom?key=y" },
}
forward_rules.reloadRules()
local saved_fetch = http_client.fetch
http_client.fetch = function() error("mock channel exception") end
forward_rules.forwardMessage("exception-test", "TEST")
http_client.fetch = saved_fetch
assert(log_contains("转发渠道异常"), "渠道异常未被捕获")
assert(log_contains("转入备用通知队列"), "渠道异常后未进入兜底")
print("PASS 渠道异常兜底")

-- 5) 未配置备用渠道: 不重试, 只记日志
config.FEISHU_WEBHOOK = ""
assert(notify_queue.hasChannel() == false, "未配置备用渠道时 hasChannel 应为 false")
forward_rules.forwardMessage("no-backup", "TEST")
assert(log_contains("且未配置备用通知渠道"), "未配置备用渠道时未正确提示")
print("PASS 未配置备用渠道不空转")

-- 6) FILTER_BOOT_NOTIFY 在规则转发侧同样生效
config.FILTER_BOOT_NOTIFY = true
http_stub._code, http_stub._body = 200, '{"errcode":0}'
assert(forward_rules.forwardMessage("#BOOT_TEST", "BOOT") == false, "上线通知未被过滤")
config.FILTER_BOOT_NOTIFY = false
print("PASS 上线通知过滤")

-- 7) 短信元数据缺失时回调不崩溃
http_stub._code, http_stub._body = 200, '{"errcode":0}'
local ok_cb, err_cb = pcall(sms._cb, "10086", "验证码 123456", nil)
assert(ok_cb, "短信回调异常: " .. tostring(err_cb))
local saved_iconv = iconv
iconv = nil
local ok_inv = pcall(sms._cb, "10086", "\xFF\xFE", nil)
iconv = saved_iconv
assert(ok_inv, "iconv 缺失时短信回调异常")
print("PASS 短信回调空元数据/iconv 缺失")

-- 5d) 短信编码修复: 合法 UTF-8 原样返回, iconv 缺失时非法字节不崩溃
local sms_codec = require "sms_codec"
assert(sms_codec.fix("正常中文abc") == "正常中文abc", "合法 UTF-8 被修改")
assert(sms_codec.fix("") == "", "空内容处理异常")
assert(sms_codec.fix("\xC4\xE3") == "\xC4\xE3", "iconv 缺失时应返回原文")
print("PASS 短信编码修复")

-- 5e) 网络 LED: 非法引脚/GPIO 异常不应中断调用方
local netled = require "network_led"
local saved_gpio_setup = gpio.setup
local saved_netled_pin = config.NETLED_PIN
config.NETLED_PIN = 99
gpio.setup = function() error("mock gpio.setup failure") end
assert(pcall(netled.init), "GPIO 初始化异常未被捕获")
netled.stop()
gpio.setup = saved_gpio_setup
config.NETLED_PIN = saved_netled_pin
print("PASS 网络 LED 异常兜底")

-- 5f) TaskManager: taskDel 异常仍清理记录, taskInitEx 异常返回 nil
local TaskManager = require "task_manager"
local saved_taskdel = sysplus.taskDel
TaskManager.tasks["stale-task"] = {}
sysplus.taskDel = function() error("mock taskDel failure") end
assert(pcall(TaskManager.delete, "stale-task"), "taskDel 异常未捕获")
assert(TaskManager.exists("stale-task") == false, "异常后任务记录未清理")
sysplus.taskDel = saved_taskdel
local saved_taskinit = sysplus.taskInitEx
sysplus.taskInitEx = function() error("mock taskInitEx failure") end
local ok_create, created = pcall(TaskManager.create, "bad-task", function() end)
assert(ok_create and created == nil, "taskInitEx 异常未返回 nil")
sysplus.taskInitEx = saved_taskinit
print("PASS TaskManager 异常兜底")

-- 5g) appendDeviceInfo 设备接口异常时必须返回字符串而不是抛错
local saved_rsrp = mobile.rsrp
mobile.rsrp = function() error("mock rsrp failure") end
local ok_info, info = pcall(mobile_service.appendDeviceInfo)
assert(ok_info and type(info) == "string", "appendDeviceInfo 异常未兜底")
mobile.rsrp = saved_rsrp
print("PASS 设备信息异常兜底")

-- 8) 非法 openid 在发起请求前即被拒绝
config.QQBOT_APPID, config.QQBOT_SECRET = "appid", "secret"
assert(qqbot.pushToUser("bad openid", "x") == false, "非法 openid 未被拒绝")
assert(qqbot.pushToGroup("bad/openid", "x") == false, "非法 group_openid 未被拒绝")
print("PASS Qbot 推送参数校验")

-- 9) SMTP: 用脚本化假服务器验证多行响应/命令顺序/邮件头与 base64 折行
local smtp = require "smtp_client"
local smtp_cmds, smtp_queue = {}, {}
local function smtp_push(s) smtp_queue[#smtp_queue + 1] = s end
smtp_push("220 smtp.test ESMTP\r\n")
smtp_push("250-smtp.test\r\n250-AUTH LOGIN\r\n")
smtp_push("250-SIZE 1000000\r\n250 OK\r\n")
smtp_push("334 VXNlcm5hbWU6\r\n")
smtp_push("334 UGFzc3dvcmQ6\r\n")
smtp_push("235 2.7.0 Authentication successful\r\n")
smtp_push("250 2.1.0 Ok\r\n")
smtp_push("250 2.1.5 Ok\r\n")
smtp_push("354 End data with <CR><LF>.<CR><LF>\r\n")
smtp_push("250 2.0.0 Ok: queued\r\n")

socket.create = function() return {} end
socket.config = function() return true end
socket.read = function()
    local chunk = table.remove(smtp_queue, 1)
    if chunk then return true, chunk end
    return true, ""
end
socket.tx = function(netc, data)
    smtp_cmds[#smtp_cmds + 1] = data
    return true, false, true
end
socket.close = function() end
socket.release = function() end
libnet_stub.connect = function() return true end
libnet_stub.tx = function(taskName, timeout, netc, data)
    smtp_cmds[#smtp_cmds + 1] = data
    return true
end
libnet_stub.wait = function() return true, true end

local smtp_rule = {
    smtp_server = "smtp.test", smtp_port = 465, smtp_ssl = true,
    smtp_username = "user@test", smtp_password = "pass",
    email_from = "user@test", email_to = "to@test",
}
assert(smtp.send(smtp_rule, "测试邮件正文 100%") == true, "SMTP 发送流程失败")
assert(smtp_cmds[1] == "EHLO air780e\r\n", "SMTP 首条命令不是 EHLO")
local email_cmd
for _, cmd in ipairs(smtp_cmds) do
    if cmd:find("MIME-Version: 1.0", 1, true) then email_cmd = cmd break end
end
assert(email_cmd, "未发送邮件正文")
assert(email_cmd:find("Content-Transfer-Encoding: base64", 1, true), "缺少 base64 编码头")
assert(email_cmd:find("\r\n.\r\n", 1, true), "缺少 DATA 结束标记")
assert(email_cmd:find("Subject: =?UTF-8?B?", 1, true), "缺少 UTF-8 主题头")
assert(log_contains("发送: [已隐藏]"), "SMTP 敏感命令未隐藏")
assert(not log_contains("发送: pass"), "SMTP 密码出现在日志")
print("PASS SMTP 多行响应/邮件格式与凭据隐藏")

-- 清理异常不能阻塞重启流程
local saved_netled_cleanup = network_led.cleanup
network_led.cleanup = function() error("mock cleanup failure") end
assert(pcall(cleanupAllTasks), "模块清理异常阻塞重启")
network_led.cleanup = saved_netled_cleanup
print("PASS 清理异常兜底")

-- PushPlus 规则转发和备用通知共用发送逻辑
config.FORWARD_RULES = {
    { channel = "pushplus", keyword = "all", token = "demo-pushplus-token", title = "测试标题", topic = "demo-topic" },
}
forward_rules.reloadRules()
http_stub._code, http_stub._body = 200, '{"code":200}'
assert(forward_rules.forwardSms("PushPlus test", "10086", ""), "PushPlus 规则未提交")
assert(http_stub._last.url == "https://www.pushplus.plus/send", "PushPlus 请求地址错误")
assert(http_stub._last.body:find('"template":"txt"', 1, true)
    and http_stub._last.body:find('"topic":"demo-topic"', 1, true)
    and http_stub._last.body:find("PushPlus test", 1, true), "PushPlus JSON 请求内容错误")
assert(not log_contains("demo-pushplus-token"), "PushPlus token 进入日志")

config.PUSHPLUS_TOKEN = "demo-backup-token"
config.FEISHU_WEBHOOK, config.DINGTALK_WEBHOOK, config.WECOM_WEBHOOK, config.CUSTOM_POST_URL = "", "", "", ""
for i = #queued_messages, 1, -1 do queued_messages[i] = nil end
http_stub._body = '{"code":905}'
forward_rules.forwardSms("PushPlus failure", "10086", "")
assert(#queued_messages == 1 and queued_messages[1].channel == "pushplus", "业务失败未进入 PushPlus 备用队列")
poll_fn()
assert(#queued_messages == 1 and queued_messages[1].retry == 1, "PushPlus 备用通知业务错误未重试")
http_stub._body = "invalid response"
poll_fn()
assert(#queued_messages == 1 and queued_messages[1].retry == 2, "无效 PushPlus 响应误判为成功")
http_stub._body = '{"code":200}'
poll_fn()
assert(#queued_messages == 0, "PushPlus 备用通知成功后未出队")
print("PASS PushPlus 规则转发与备用通知")

print("ALL SMOKE TESTS PASSED")
