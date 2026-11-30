-- Qbot 交互通道 (设备直连 QQ 官方机器人, 无需服务器)
-- 流程: AppID+Secret 换 Access Token -> 取 wss 网关 -> IDENTIFY 鉴权 -> 心跳保活 -> 收消息 -> 指令处理 -> 被动回复
-- 协议文档: https://bot.q.qq.com/wiki/develop/api-v2/
-- 说明: 交互指令走被动回复; 短信通知可经转发规则 qq 渠道主动推送

local util_mobile = require "util_mobile"
local util_log = require "util_log"
local util_qqbot_text = require "util_qqbot_text"
local util_qqbot_net = require "util_qqbot_net"
local util_qqbot_api = require "util_qqbot_api"
local util_qqbot_view = require "util_qqbot_view"
local util_qqbot_cmd = require "util_qqbot_cmd"
local TaskManager = require "util_task"

-- 文本/格式化辅助统一由 util_qqbot_text 提供 (纯函数, 可独立测试)
local utf8Sub = util_qqbot_text.utf8Sub
local mdBold = util_qqbot_text.mdBold
local nightWindowRemaining = util_qqbot_net.nightWindowRemaining
local isValidOpenid = util_qqbot_net.isValidOpenid

local util_qqbot = {}

-- intents: GROUP_AND_C2C_EVENT (1 << 25) 订阅单聊/群消息与生命周期事件
--         + INTERACTION (1 << 26) 订阅按钮回调事件
local INTENTS_GROUP_C2C = 33554432 + 67108864

-- 非白名单用户欢迎消息的每 openid 回复上限 (防刷)
local WELCOME_MAX = 3

local TASK_MAIN = "qqbot_main"
local TASK_WATCHDOG = "qqbot_watchdog"
local EVT = "QQBOT_INTERNAL_EVENT"

-- ===== 运行状态 =====
local state = "OFFLINE"        -- OFFLINE/CONNECTING/AUTHING/RUNNING
local wsc = nil
local session_id = nil         -- 会话 ID, RESUME 恢复用
local last_seq = nil           -- 服务端最新序号 s
local resume_fail = 0
local backoff_ms = 3000
local heartbeat_timer = nil
local heartbeat_interval = nil -- 毫秒
local last_ack_time = 0        -- mcu.ticks(), 心跳 ACK 监控用
local recent_msg_ids = {}      -- msg_id 去重环形缓存
local welcome_count = {}       -- openid -> 已回复欢迎消息次数 (内存计数, 重启清零)
-- pending_confirm 已移至 util_qqbot_cmd (指令二次确认)
local push_paused = {}         -- openid -> true: 用户关闭主动消息/删除好友, 暂停对其主动推送
local group_push_paused = {}   -- group_openid -> true: 群管理员关闭主动消息, 暂停对该群推送

-- 指令模块需要当前连接状态 (状态卡片显示)
util_qqbot_cmd.setStateProvider(function() return state end)

local onDisconnected           -- 前向声明, 见下方实现

-- ===== REST 客户端 (util_qqbot_api) =====
local fetchToken = util_qqbot_api.getToken
local fetchGateway = util_qqbot_api.getGateway
local qqApi = util_qqbot_api.qqApi
local postMessage = util_qqbot_api.postMessage
local syncNativeMenu = util_qqbot_api.syncMenu

-- ===== WebSocket 网关协议 =====

local function wsSendRaw(text)
    if wsc and wsc:ready() then
        return wsc:send(text)
    end
    return false
end

local function buildTokenValue()
    return "QQBot " .. (util_qqbot_api.getCachedToken() or "")
end

local function sendIdentify()
    local token = util_qqbot_api.getCachedToken()
    if type(token) ~= "string" or token == "" then
        log.error("util_qqbot", "access token 为空, 无法发送 IDENTIFY")
        return false
    end
    state = "AUTHING"
    local payload = json.encode({
        op = 2,
        d = {
            token = buildTokenValue(),
            intents = INTENTS_GROUP_C2C,
            shard = { 0, 1 },
            properties = {
                ["$os"] = tostring(rtos.bsp()),
                ["$browser"] = "air780ehv_forwarder",
                ["$device"] = tostring(rtos.bsp()),
            },
        },
    })
    log.info("util_qqbot", "发送 IDENTIFY")
    return wsSendRaw(payload)
end

local function sendResume()
    local token = util_qqbot_api.getCachedToken()
    if not session_id or not last_seq or type(token) ~= "string" or token == "" then
        return sendIdentify()
    end
    state = "AUTHING"
    local payload = json.encode({
        op = 6,
        d = {
            token = buildTokenValue(),
            session_id = session_id,
            seq = last_seq,
        },
    })
    log.info("util_qqbot", "发送 RESUME, seq =", last_seq)
    return wsSendRaw(payload)
end

local function sendHeartbeat()
    if state ~= "AUTHING" and state ~= "RUNNING" then
        return
    end
    if last_seq then
        wsSendRaw(string.format('{"op":1,"d":%d}', math.floor(last_seq)))
    else
        wsSendRaw('{"op":1,"d":null}')
    end
end

local function stopHeartbeat()
    if heartbeat_timer then
        sys.timerStop(heartbeat_timer)
        heartbeat_timer = nil
    end
end

local function startHeartbeat()
    stopHeartbeat()
    if not heartbeat_interval or heartbeat_interval < 5000 then
        heartbeat_interval = 30000
    end
    heartbeat_timer = sys.timerLoopStart(sendHeartbeat, heartbeat_interval)
    log.info("util_qqbot", "心跳已启动, 间隔", heartbeat_interval .. "ms")
end

-- ===== 消息与指令 =====

--- msg_id 去重 (QQ 可能重推同一条消息)
local function isDuplicate(msg_id)
    if not msg_id then
        return false
    end
    for _, v in ipairs(recent_msg_ids) do
        if v == msg_id then
            return true
        end
    end
    table.insert(recent_msg_ids, msg_id)
    if #recent_msg_ids > 16 then
        table.remove(recent_msg_ids, 1)
    end
    return false
end

--- openid 白名单校验
local function isAllowed(openid)
    if type(config.QQBOT_ALLOW) ~= "table" then
        return false
    end
    for _, v in ipairs(config.QQBOT_ALLOW) do
        if v == openid then
            return true
        end
    end
    return false
end

-- ===== 指令系统 =====
-- 指令表/帮助菜单/分发统一由 util_qqbot_cmd 提供; 状态通过 provider 注入.
-- 欢迎文案仍由 util_qqbot_view 提供 (生命周期事件使用).
local buildWelcomeText = util_qqbot_view.buildWelcomeText
local handleCommand = util_qqbot_cmd.handleCommand

--- 被动回复单聊消息 (携带 msg_id, 不受主动消息频控)
local function replyC2C(openid, msg_id, seq, content, keyboard)
    if not isValidOpenid(openid) then
        log.error("util_qqbot", "openid 非法, 拒绝回复", openid)
        return false
    end
    local code, resp = postMessage("/v2/users/" .. openid .. "/messages", content, msg_id, seq, keyboard)
    local ok = type(code) == "number" and code >= 200 and code < 300
    if ok then
        log.info("util_qqbot", "单聊回复成功", code)
    else
        log.error("util_qqbot", "单聊回复失败", code, resp)
    end
    return ok
end

--- 被动回复群@消息
local function replyGroup(group_openid, msg_id, seq, content, keyboard)
    if not isValidOpenid(group_openid) then
        log.error("util_qqbot", "group_openid 非法, 拒绝回复", group_openid)
        return false
    end
    local code, resp = postMessage("/v2/groups/" .. group_openid .. "/messages", content, msg_id, seq, keyboard)
    local ok = type(code) == "number" and code >= 200 and code < 300
    if ok then
        log.info("util_qqbot", "群回复成功", code)
    else
        log.error("util_qqbot", "群回复失败", code, resp)
    end
    return ok
end

--- 申请一次欢迎消息额度 (每 openid 最多 WELCOME_MAX 次, 防刷)
-- @return boolean 是否允许发送
local WELCOME_COUNT_MAX = 200
local function takeWelcomeQuota(openid)
    local count = welcome_count[openid] or 0
    if count >= WELCOME_MAX then
        log.warn("util_qqbot", "欢迎消息次数用尽, 忽略", "openid", openid, "已回复", count)
        return false
    end
    -- 防止大量陌生 openid 长期占用内存; 达到上限时整体重置配额
    if count == 0 then
        local n = 0
        for _ in pairs(welcome_count) do n = n + 1 end
        if n >= WELCOME_COUNT_MAX then
            welcome_count = {}
            log.warn("util_qqbot", "欢迎计数表达到上限, 重置", WELCOME_COUNT_MAX)
        end
    end
    welcome_count[openid] = count + 1
    return true
end

--- 非白名单用户回复欢迎引导消息, 每个 openid 最多 WELCOME_MAX 次防刷
local function replyWelcome(openid, msg_id, is_group, group_openid)
    if not takeWelcomeQuota(openid) then
        return
    end

    local content = buildWelcomeText(openid)
    if is_group then
        replyGroup(group_openid, msg_id, 1, content)
    else
        replyC2C(openid, msg_id, 1, content)
    end
end

--- 生命周期事件: 新好友欢迎私信 / 机器人进群问候 / 退群记录 (在独立协程中执行)
-- @param event_id 事件最外层 id, FRIEND_ADD / GROUP_ADD_ROBOT 可据此做被动回复, 不占主动消息配额
local function processLifecycleEvent(t, d, event_id)
    if t == "FRIEND_ADD" then
        local openid = d.openid
        log.info("util_qqbot", "新好友添加", "openid", openid)
        if not isValidOpenid(openid) then
            return
        end
        -- 重新添加好友时恢复主动推送 (即使欢迎额度已用完)
        push_paused[openid] = nil
        -- 复用欢迎额度防刷
        if not takeWelcomeQuota(openid) then
            return
        end
        local text = buildWelcomeText(openid)
        if type(event_id) == "string" and event_id ~= "" then
            -- 官方支持 event_id 被动回复 FRIEND_ADD, 优先使用, 避免主动消息权限/配额问题
            postMessage("/v2/users/" .. openid .. "/messages", text, nil, nil, nil, event_id)
        else
            util_qqbot.pushToUser(openid, text)
        end

    elseif t == "GROUP_ADD_ROBOT" then
        local group_openid = d.group_openid
        log.info("util_qqbot", "机器人被添加到群", group_openid)
        if not isValidOpenid(group_openid) then
            return
        end
        -- 重新入群时恢复群主动推送
        group_push_paused[group_openid] = nil
        local text = table.concat({
            mdBold("感谢添加，我是短信转发机器人"),
            "",
            "- 我会把设备收到的短信转发到 QQ",
            "- 在群里 @我 + 指令 即可操作（需设备管理员将你的 openid 加入 QQBOT_ALLOW 白名单）",
            "- 发送 \"帮助\" 查看全部指令",
        }, "\n")
        -- 进群事件支持 event_id 被动回复, 无 event_id 时退回主动推送
        if type(event_id) == "string" and event_id ~= "" then
            postMessage("/v2/groups/" .. group_openid .. "/messages", text, nil, nil, nil, event_id)
        else
            util_qqbot.pushToGroup(group_openid, text)
        end

    elseif t == "GROUP_DEL_ROBOT" then
        log.info("util_qqbot", "机器人被移出群", d.group_openid)

    elseif t == "FRIEND_DEL" then
        -- 用户删除机器人: 暂停对其主动推送, 避免无效推送浪费配额
        local openid = d.openid
        log.info("util_qqbot", "用户删除机器人", openid)
        if type(openid) == "string" and openid ~= "" then
            push_paused[openid] = true
        end

    elseif t == "C2C_MSG_REJECT" then
        -- 用户关闭了单聊主动消息开关, 此后 pushToUser 会静默失败
        local openid = d.openid
        log.warn("util_qqbot", "用户关闭单聊主动消息", openid)
        if type(openid) == "string" and openid ~= "" then
            push_paused[openid] = true
        end

    elseif t == "C2C_MSG_RECEIVE" then
        local openid = d.openid
        log.info("util_qqbot", "用户重新开启单聊主动消息", openid)
        if type(openid) == "string" and openid ~= "" then
            push_paused[openid] = nil
        end

    elseif t == "GROUP_MSG_REJECT" then
        local group_openid = d.group_openid
        log.warn("util_qqbot", "群管理员关闭群主动消息", group_openid)
        if type(group_openid) == "string" and group_openid ~= "" then
            group_push_paused[group_openid] = true
        end

    elseif t == "GROUP_MSG_RECEIVE" then
        local group_openid = d.group_openid
        log.info("util_qqbot", "群管理员重新开启群主动消息", group_openid)
        if type(group_openid) == "string" and group_openid ~= "" then
            group_push_paused[group_openid] = nil
        end
    end
end

--- 处理一条聊天消息事件 (在独立协程中执行, 允许阻塞)
local function processMessage(t, d)
    local msg_id = d.id
    if isDuplicate(msg_id) then
        log.debug("util_qqbot", "重复消息, 忽略", msg_id)
        return
    end

    local content = tostring(d.content or "")

    if t == "C2C_MESSAGE_CREATE" then
        local openid = d.author and d.author.user_openid
        log.info("util_qqbot", "收到单聊消息", "openid", openid, "内容", util_log.sms(content))
        if not isValidOpenid(openid) then
            return
        end
        if not isAllowed(openid) then
            log.warn("util_qqbot", "非白名单用户, 回复欢迎引导", "openid", openid)
            replyWelcome(openid, msg_id, false, nil)
            return
        end
        local reply = handleCommand(content, { openid = openid })
        if type(reply) == "table" then
            replyC2C(openid, msg_id, 1, reply.text, reply.keyboard)
        else
            replyC2C(openid, msg_id, 1, reply)
        end

    elseif t == "GROUP_AT_MESSAGE_CREATE" then
        local openid = d.author and d.author.member_openid
        local group_openid = d.group_openid
        log.info("util_qqbot", "收到群@消息", "群", group_openid, "openid", openid, "内容", util_log.sms(content))
        if not isValidOpenid(openid) or not isValidOpenid(group_openid) then
            return
        end
        if not isAllowed(openid) then
            log.warn("util_qqbot", "非白名单群成员, 回复欢迎引导", "openid", openid)
            replyWelcome(openid, msg_id, true, group_openid)
            return
        end
        local reply = handleCommand(content, { openid = openid })
        if type(reply) == "table" then
            replyGroup(group_openid, msg_id, 1, reply.text, reply.keyboard)
        else
            replyGroup(group_openid, msg_id, 1, reply)
        end
    end
end

--- 处理按钮回调事件 (独立协程中执行)
-- 流程: PUT /interactions/{id} 回应(否则客户端一直 loading) -> 白名单校验 -> 执行指令 -> event_id 被动回复
local function processInteraction(d)
    local interaction_id = d.id
    local scene = d.scene
    local resolved = (d.data and d.data.resolved) or {}
    local cmd = resolved.button_data
    local interaction_type = tonumber((d.data and d.data.type) or d.type)

    if not isValidOpenid(interaction_id) then
        log.warn("util_qqbot", "按钮回调 interaction_id 非法, 忽略", interaction_id)
        return
    end

    -- 官方仅要求 type=11(消息按钮)/type=12(快捷菜单) 回应; 其他互动类型无需回应
    if interaction_type == 11 or interaction_type == 12 then
        local ack_code = qqApi("PUT", "/interactions/" .. interaction_id, { code = 0 })
        log.info("util_qqbot", "按钮回调已回应", interaction_id, "code", ack_code)
    end

    if type(cmd) ~= "string" or cmd == "" then
        log.warn("util_qqbot", "按钮回调缺少 button_data", interaction_id)
        return
    end

    if scene == "group" then
        local openid = d.group_member_openid
        local group_openid = d.group_openid
        if not isValidOpenid(openid) or not isValidOpenid(group_openid) then
            return
        end
        log.info("util_qqbot", "群按钮回调", "群", group_openid, "openid", openid, "指令", cmd)
        if not isAllowed(openid) then
            if takeWelcomeQuota(openid) then
                postMessage("/v2/groups/" .. group_openid .. "/messages", buildWelcomeText(openid), nil, nil, nil, interaction_id)
            end
            return
        end
        local reply = handleCommand(cmd, { openid = openid })
        if type(reply) == "table" then
            postMessage("/v2/groups/" .. group_openid .. "/messages", reply.text, nil, nil, reply.keyboard, interaction_id)
        else
            postMessage("/v2/groups/" .. group_openid .. "/messages", reply, nil, nil, nil, interaction_id)
        end
    else
        -- 默认按单聊处理
        local openid = d.user_openid
        if not isValidOpenid(openid) then
            return
        end
        log.info("util_qqbot", "单聊按钮回调", openid, "指令", cmd)
        if not isAllowed(openid) then
            if takeWelcomeQuota(openid) then
                postMessage("/v2/users/" .. openid .. "/messages", buildWelcomeText(openid), nil, nil, nil, interaction_id)
            end
            return
        end
        local reply = handleCommand(cmd, { openid = openid })
        if type(reply) == "table" then
            postMessage("/v2/users/" .. openid .. "/messages", reply.text, nil, nil, reply.keyboard, interaction_id)
        else
            postMessage("/v2/users/" .. openid .. "/messages", reply, nil, nil, nil, interaction_id)
        end
    end
end

--- ws 下行消息处理 (在库回调上下文中执行, 只做非阻塞操作)
local function handleWsMessage(text)
    local ok, msg = pcall(json.decode, text)
    if not ok or type(msg) ~= "table" then
        log.error("util_qqbot", "ws 消息解析失败", text)
        return
    end

    if msg.s then
        local seq = tonumber(msg.s)
        if seq then
            last_seq = math.floor(seq)
        end
    end

    local op = tonumber(msg.op) or msg.op
    if op == 10 then
        -- HELLO: 记录心跳间隔后开始鉴权 (服务端字段做数值兜底)
        heartbeat_interval = tonumber(msg.d and msg.d.heartbeat_interval) or 30000
        startHeartbeat()
        sendHeartbeat()
        if session_id and last_seq and resume_fail < 2 then
            sendResume()
        else
            sendIdentify()
        end
    elseif op == 11 then
        last_ack_time = mcu.ticks()
    elseif op == 7 then
        log.warn("util_qqbot", "服务端要求重连")
        -- 回调上下文不直接关闭连接, 交给独立任务处理, 避免在 ws 回调内重入 close
        sys.taskInit(function()
            local ok2, err = pcall(onDisconnected, "服务端要求重连")
            if not ok2 then
                log.error("util_qqbot", "断开处理异常", err)
            end
        end)
    elseif op == 9 then
        log.warn("util_qqbot", "会话无效(op9), 清除会话后重新鉴权")
        session_id, last_seq = nil, nil
        resume_fail = 0
        sys.taskInit(function()
            local ok2, err = pcall(onDisconnected, "会话无效")
            if not ok2 then
                log.error("util_qqbot", "断开处理异常", err)
            end
        end)
    elseif op == 0 then
        local t = msg.t
        if t == "READY" then
            session_id = (msg.d and msg.d.session_id) or session_id
            resume_fail = 0
            backoff_ms = 3000
            state = "RUNNING"
            last_ack_time = mcu.ticks()
            -- 每次新会话重新探测 markdown/按钮权限, 避免一次瞬时失败永久降级到重启
            util_qqbot_api.resetCapabilities()
            log.info("util_qqbot", "鉴权成功, 机器人已就绪",
                "用户名", (msg.d and msg.d.user and msg.d.user.username) or "未知")
            sys.publish(EVT, "READY")
            -- 同步单聊原生菜单 (幂等, 每次连接后执行一次)
            if config.QQBOT_MENU ~= false then
                sys.taskInit(function()
                    local ok2, err = pcall(syncNativeMenu)
                    if not ok2 then
                        log.error("util_qqbot", "原生菜单同步异常", err)
                    end
                end)
            end
        elseif t == "RESUMED" then
            backoff_ms = 3000
            state = "RUNNING"
            last_ack_time = mcu.ticks()
            log.info("util_qqbot", "会话恢复成功")
            sys.publish(EVT, "RESUMED")
        elseif t == "C2C_MESSAGE_CREATE" or t == "GROUP_AT_MESSAGE_CREATE" then
            -- 回调上下文禁止阻塞, 派生独立协程处理指令和回复
            local d = msg.d or {}
            sys.taskInit(function()
                local ok2, err = pcall(processMessage, t, d)
                if not ok2 then
                    log.error("util_qqbot", "消息处理异常", err)
                end
            end)
        elseif t == "FRIEND_ADD" or t == "GROUP_ADD_ROBOT" or t == "GROUP_DEL_ROBOT"
            or t == "FRIEND_DEL" or t == "C2C_MSG_REJECT" or t == "C2C_MSG_RECEIVE"
            or t == "GROUP_MSG_REJECT" or t == "GROUP_MSG_RECEIVE" then
            -- 生命周期事件同样派生协程处理
            local d = msg.d or {}
            sys.taskInit(function()
                local ok2, err = pcall(processLifecycleEvent, t, d, msg.id)
                if not ok2 then
                    log.error("util_qqbot", "生命周期事件处理异常", err)
                end
            end)
        elseif t == "INTERACTION_CREATE" then
            -- 按钮回调事件: 先回应回调, 再执行指令, 用 event_id 被动回复
            local d = msg.d or {}
            sys.taskInit(function()
                local ok2, err = pcall(processInteraction, d)
                if not ok2 then
                    log.error("util_qqbot", "按钮回调处理异常", err)
                end
            end)
        else
            log.debug("util_qqbot", "忽略事件", t)
        end
    else
        log.debug("util_qqbot", "未知 op", op)
    end
end

-- ===== 连接生命周期 =====

onDisconnected = function(reason)
    if wsc == nil and state == "OFFLINE" then
        return
    end

    local was_running = (state == "RUNNING")
    state = "OFFLINE"
    stopHeartbeat()

    if wsc then
        pcall(function()
            wsc:close()
        end)
        wsc = nil
    end

    if was_running then
        log.warn("util_qqbot", "连接断开", reason or "", "保留会话待 RESUME 恢复")
    else
        log.warn("util_qqbot", "鉴权阶段断开", reason or "")
        if session_id and last_seq then
            -- RESUME 尝试失败: 连续 2 次后放弃会话, 改为全新鉴权
            resume_fail = resume_fail + 1
            if resume_fail >= 2 then
                session_id, last_seq, resume_fail = nil, nil, 0
                log.warn("util_qqbot", "RESUME 连续失败, 下次全新鉴权")
            end
        end
    end

    sys.publish(EVT, "DISCONNECT")
end

--- 建立 wss 连接并注册回调 (连接结果经状态/事件由主循环统一处理)
local function connectWs(gateway)
    if wsc then
        pcall(function()
            wsc:close()
        end)
        wsc = nil
    end

    wsc = websocket.create(nil, gateway, 30, false)
    if not wsc then
        log.error("util_qqbot", "websocket.create 失败")
        return false
    end

    -- 不用库的自动重连, 重连必须重新鉴权, 由主循环统一管理
    wsc:autoreconn(false, 3000)
    wsc:on(function(_, event, data, fin)
        if event == "conack" then
            log.info("util_qqbot", "wss 已连接, 等待 HELLO")
            state = "AUTHING"
        elseif event == "recv" then
            if fin == 0 then
                log.warn("util_qqbot", "收到分片消息, 忽略")
            else
                -- ws 库回调中抛错可能影响后续收包, 这里兜底并记录
                local ok_msg, err_msg = pcall(handleWsMessage, data)
                if not ok_msg then
                    log.error("util_qqbot", "ws 消息处理异常", err_msg)
                end
            end
        elseif event == "disconnect" then
            -- 回调上下文不直接关闭连接, 交给独立任务处理
            sys.taskInit(function()
                local ok2, err = pcall(onDisconnected, "ws disconnect")
                if not ok2 then
                    log.error("util_qqbot", "断开处理异常", err)
                end
            end)
        end
    end)

    if not wsc:connect() then
        log.error("util_qqbot", "websocket 启动失败")
        onDisconnected("connect 启动失败")
        return false
    end
    return true
end

local function bumpBackoff()
    backoff_ms = math.min(backoff_ms * 2, 5 * 60 * 1000)
end

--- 主循环: 取 token -> 取网关 -> 连接 -> 运行 -> 断线退避重连
-- 采用状态轮询而非纯事件驱动, 避免回调与等待之间的发布丢失竞态
local function qqbotMainTask()
    while true do
        -- 网络已就绪则直接继续, 避免 IP_READY 已发布过导致白等
        if not util_mobile.isNetworkRegistered() then
            sys.waitUntil("IP_READY", 60000)
        end

        -- 夜间省流: 窗口内 wss 休眠, 睡到窗口结束再恢复长连
        -- 夜间短信转发不受影响 (qq 渠道走 REST 主动推送, 不依赖 wss)
        local night_ms = nightWindowRemaining()
        if night_ms > 0 then
            log.info("util_qqbot", "夜间省流: wss 休眠", night_ms / 60000, "分钟后恢复")
            onDisconnected("夜间省流")
            state = "OFFLINE"
            sys.wait(night_ms)
        end

        if not fetchToken() then
            log.warn("util_qqbot", "token 未就绪", backoff_ms .. "ms 后重试")
        else
            local gateway = fetchGateway()
            if gateway then
                state = "CONNECTING"
                if connectWs(gateway) then
                    -- 等待鉴权结果 (最长 120 秒)
                    local deadline = mcu.ticks() + 120000
                    while state ~= "RUNNING" and state ~= "OFFLINE" and mcu.ticks() < deadline do
                        sys.waitUntil(EVT, 5000)
                    end
                    -- 运行中, 等待断线 (30 秒轮询兜底); 进入夜间窗口主动下线
                    while state == "RUNNING" do
                        sys.waitUntil(EVT, 30000)
                        if nightWindowRemaining() > 0 then
                            log.info("util_qqbot", "夜间省流: 进入夜间窗口, 主动下线")
                            break
                        end
                    end
                end
            end
        end

        -- 清理并等待后重连 (夜间下线睡到窗口结束, 异常退避照常)
        onDisconnected("主循环清理")
        state = "OFFLINE"
        night_ms = nightWindowRemaining()
        if night_ms > 0 then
            log.info("util_qqbot", "夜间省流: 休眠至窗口结束", night_ms / 60000, "分钟")
            sys.wait(night_ms)
        else
            sys.wait(backoff_ms)
            bumpBackoff()
        end
    end
end

--- 看门狗: 主任务丢失自动重启; 心跳 ACK 停滞主动断开
local function watchdog()
    if not config.QQBOT_ENABLED then
        return
    end

    if not TaskManager.exists(TASK_MAIN) then
        log.warn("util_qqbot", "主任务丢失, 自动重启")
        TaskManager.create(TASK_MAIN, qqbotMainTask)
    end

    if state == "RUNNING" and heartbeat_interval then
        local limit = math.max(90000, heartbeat_interval * 3)
        if mcu.ticks() - last_ack_time > limit then
            log.warn("util_qqbot", "心跳 ACK 超时", limit .. "ms, 主动断开重连")
            onDisconnected("心跳超时")
        end
    end
end

--- qq 转发渠道配置检查 (主动推送只需要 AppID/Secret, 无需开启 QQBOT_ENABLED)
local function checkPushConfig()
    if type(config.QQBOT_APPID) ~= "string" or config.QQBOT_APPID == ""
        or type(config.QQBOT_SECRET) ~= "string" or config.QQBOT_SECRET == "" then
        log.error("util_qqbot", "qq 渠道需要先配置 QQBOT_APPID / QQBOT_SECRET")
        return false
    end
    return true
end

-- ===== 对外接口 =====

--- 启动 Qbot 交互通道 (失败只记日志, 不影响短信转发主流程)
function util_qqbot.start()
    if type(config) ~= "table" or not config.QQBOT_ENABLED then
        log.info("util_qqbot", "未启用 (config.QQBOT_ENABLED != true)")
        return
    end

    if type(config.QQBOT_APPID) ~= "string" or config.QQBOT_APPID == ""
        or type(config.QQBOT_SECRET) ~= "string" or config.QQBOT_SECRET == "" then
        log.error("util_qqbot", "已启用但未配置 QQBOT_APPID / QQBOT_SECRET")
        return
    end

    if websocket == nil then
        log.error("util_qqbot", "固件不含 websocket 库, 请刷入带 websocket 核心库的固件")
        return
    end

    if type(config.QQBOT_ALLOW) ~= "table" or #config.QQBOT_ALLOW == 0 then
        log.warn("util_qqbot", "QQBOT_ALLOW 白名单为空, 将对所有消息回复欢迎引导(含 openid 与配置方法)")
    end

    local main_task = TaskManager.create(TASK_MAIN, qqbotMainTask)
    if not main_task then
        log.error("util_qqbot", "主任务创建失败, Qbot 未启动")
        return
    end
    local watchdog_task = TaskManager.createLoop(TASK_WATCHDOG, watchdog, 10000)
    if not watchdog_task then
        log.warn("util_qqbot", "看门狗任务创建失败, 主任务仍会运行")
    end
    log.info("util_qqbot", "Qbot 交互通道已启动")
end

--- 停止并清理所有任务和连接
function util_qqbot.cleanup()
    stopHeartbeat()
    if wsc then
        pcall(function()
            wsc:close()
        end)
        wsc = nil
    end
    state = "OFFLINE"
    session_id, last_seq, resume_fail = nil, nil, 0
    util_qqbot_api.resetCapabilities()
    TaskManager.delete(TASK_MAIN)
    TaskManager.stopLoop(TASK_WATCHDOG)
    log.info("util_qqbot", "已停止")
end

--- 主动推送消息到 QQ 单聊 (转发规则 qq 渠道调用; 主动消息无 msg_id, 仅需 access token, 不依赖 wss 连接)
-- 频控: 每好友 20 条/分钟、1000 条/天, 超限返回 40034100
function util_qqbot.pushToUser(openid, content)
    if not checkPushConfig() then
        return false
    end
    if not isValidOpenid(openid) then
        log.error("util_qqbot", "openid 非法, 拒绝推送", openid)
        return false
    end
    if type(content) ~= "string" or content == "" then
        return false
    end
    if push_paused[openid] then
        log.warn("util_qqbot", "该用户已关闭主动消息/删除好友, 跳过推送", openid)
        return false
    end
    local code, resp = postMessage("/v2/users/" .. openid .. "/messages", utf8Sub(content, 1500), nil, nil)
    local ok = type(code) == "number" and code >= 200 and code < 300
    if ok then
        log.info("util_qqbot", "单聊推送成功", code)
    else
        log.error("util_qqbot", "单聊推送失败", "code", code, "resp", resp)
    end
    return ok
end

--- 主动推送消息到 QQ 群 (转发规则 qq 渠道调用; 频控: 每群 20 条/分钟、1000 条/天)
function util_qqbot.pushToGroup(group_openid, content)
    if not checkPushConfig() then
        return false
    end
    if not isValidOpenid(group_openid) then
        log.error("util_qqbot", "group_openid 非法, 拒绝推送", group_openid)
        return false
    end
    if type(content) ~= "string" or content == "" then
        return false
    end
    if group_push_paused[group_openid] then
        log.warn("util_qqbot", "该群已关闭主动消息, 跳过推送", group_openid)
        return false
    end
    local code, resp = postMessage("/v2/groups/" .. group_openid .. "/messages", utf8Sub(content, 1500), nil, nil)
    local ok = type(code) == "number" and code >= 200 and code < 300
    if ok then
        log.info("util_qqbot", "群推送成功", code)
    else
        log.error("util_qqbot", "群推送失败", "code", code, "resp", resp)
    end
    return ok
end

return util_qqbot
