local notify_channels = require "notify_channels"
local mobile_service = require "mobile_service"
local log_redact = require "log_redact"
local TaskManager = require "task_manager"

local notify_queue = {}

-- 任务名称常量
local POLL_TASK_NAME = "notify_queue_poll"

-- fskv 断电恢复键前缀 (队列消息持久化)
local FSKV_KEY_PREFIX = "notify_msg_"

-- 消息队列
local msg_queue = {}
-- 发送计数
local msg_count = 0
local error_count = 0
-- 是否已从 fskv 恢复过 (每上电一次)
local restored = false

--- 默认备用渠道: 自动挑选第一个已配置的渠道; 都没配置时返回空表 (备用通知未启用)
local function defaultChannels()
    local candidates = {
        { "feishu", config.FEISHU_WEBHOOK },
        { "dingtalk", config.DINGTALK_WEBHOOK },
        { "wecom", config.WECOM_WEBHOOK },
        { "custom_post", config.CUSTOM_POST_URL },
        { "pushplus", config.PUSHPLUS_TOKEN },
    }
    for _, c in ipairs(candidates) do
        if type(c[2]) == "string" and c[2] ~= "" then
            return { c[1] }
        end
    end
    return {}
end

--- 是否配置了可用的备用通知渠道
function notify_queue.hasChannel()
    return #defaultChannels() > 0
end

--- 发送通知
-- @param msg 消息内容
-- @param channel 通知渠道
-- @return true: 无需重发, false: 需要重发
local function send(msg, channel)
    log.info("notify_queue.send", "发送通知", channel)

    -- 判断消息内容 msg
    if type(msg) ~= "string" or msg == "" then
        log.error("notify_queue.send", "发送通知失败", "msg 参数错误", type(msg))
        return true
    end

    -- 判断通知渠道 channel
    if not channel or notify_channels[channel] == nil then
        log.error("notify_queue.send", "发送通知失败", "无效通知渠道", tostring(channel))
        return true
    end

    -- 发送通知 (渠道实现可能因响应非 JSON / 未配置字段抛错, 必须转为失败重试而不是中断轮询任务)
    local call_ok, code, headers, body = pcall(notify_channels[channel], msg)
    if not call_ok then
        log.error("notify_queue.send", "渠道实现异常, 等待重发", "渠道", channel, "错误", code)
        return false
    end
    if type(code) ~= "number" then
        -- code 不是数字说明渠道函数自身失败(未配置/内部异常/返回布尔), 按失败处理进入重试, 避免静默丢弃
        log.error("notify_queue.send", "发送通知失败(code 非数字), 等待重发", "渠道", channel, "code:", code, "body:", body)
        return false
    end
    if code >= 200 and code < 300 then
        log.info("notify_queue.send", "发送通知成功", "code:", code, "body:", body)
        return true
    end
    log.error("notify_queue.send", "发送通知失败, 等待重发", "code:", code, "body:", body)
    return false
end

--- 添加到消息队列
-- @param msg 消息内容
-- @param channels 通知渠道
-- @param id 消息唯一标识
function notify_queue.add(msg, channels, id)
    -- 添加调试信息 (正文默认脱敏, 避免验证码等敏感信息进串口日志)
    local preview = type(msg) == "table" and ("表(" .. #msg .. " 行)") or log_redact.sms(msg)
    log.info("notify_queue.add", "收到通知消息", "类型", type(msg), "内容", preview)

    -- 可选：上线通知过滤（如果不需要可以注释掉）
    if config.FILTER_BOOT_NOTIFY and type(msg) == "string" and msg:find("#BOOT_") then
        log.info("notify_queue.add", "过滤上线通知", "FILTER_BOOT_NOTIFY", config.FILTER_BOOT_NOTIFY)
        return false
    end

    msg_count = msg_count + 1
    log.info("notify_queue.add", "处理通知消息", "计数", msg_count, "渠道", channels)

    if id == nil or id == "" then
        id = FSKV_KEY_PREFIX .. "t" .. os.time() .. "c" .. msg_count .. "r" .. math.random(9999)
    else
        id = tostring(id)
    end

    if type(msg) == "table" then
        local parts = {}
        for _, v in ipairs(msg) do
            parts[#parts + 1] = tostring(v or "")
        end
        msg = table.concat(parts, "\n")
    elseif type(msg) ~= "string" then
        msg = tostring(msg or "")
    end
    if msg == "" then
        log.error("notify_queue.add", "消息内容为空, 丢弃", "ID", id)
        return false
    end

    channels = channels or defaultChannels()
    if type(channels) ~= "table" then
        channels = { channels }
    end

    -- 过滤非字符串/空/未知渠道名, 避免后续 table.concat 或无效队列项
    local valid_channels = {}
    for _, channel in ipairs(channels) do
        if type(channel) == "string" and channel ~= "" then
            if notify_channels[channel] then
                valid_channels[#valid_channels + 1] = channel
            else
                log.warn("notify_queue.add", "忽略未知通知渠道", channel)
            end
        end
    end
    channels = valid_channels

    if #channels == 0 then
        log.info("notify_queue.add", "未配置备用通知渠道, 丢弃本次通知", "ID", id)
        return false
    end

    log.info("notify_queue.add", "通知渠道配置", table.concat(channels, ","))

    for i, channel in ipairs(channels) do
        -- 各渠道独立持久化，某个渠道发送成功不能清除其他渠道的重试记录
        local item_id = #channels > 1 and (id .. "_" .. i) or id
        table.insert(msg_queue, { id = item_id, channel = channel, msg = msg, retry = 0 })
        log.info("notify_queue.add", "添加到队列", "渠道", channel, "消息ID", item_id)
    end

    sys.publish("NEW_MSG")
    log.info("notify_queue.add", "发布NEW_MSG事件", "队列长度", #msg_queue)
    return true
end

--- 轮询消息队列, 发送成功则从队列中删除, 发送失败则等待下次
local function poll()
    -- 打印网络状态 (漫游/仅短信注册不算异常)
    if not mobile_service.isNetworkRegistered() then
        log.warn("notify_queue.poll", "mobile.status", mobile.status(), mobile_service.status())
    end

    -- 消息队列非空
    if next(msg_queue) == nil then
        sys.waitUntil("NEW_MSG", 1000 * 10)
        return
    end

    local item = msg_queue[1]
    table.remove(msg_queue, 1)
    local msg = item.msg
    log.info("notify_queue.poll", "轮询消息队列中", "总长度: " .. #msg_queue, "当前ID: " .. item.id, "当前重发次数: " .. item.retry, "连续失败次数: " .. error_count)

    -- 通知内容添加设备信息
    if config.NOTIFY_APPEND_MORE_INFO and not string.find(msg, "开机时长:") then
        msg = msg .. mobile_service.appendDeviceInfo()
    end
    -- 通知内容添加重发次数
    if error_count > 0 then
        msg = msg .. "\n重发次数: " .. error_count
    end

    -- 超过最大重发次数: 放弃并清理 fskv 键, 避免孤儿键长期堆积
    if item.retry > (config.NOTIFY_RETRY_MAX or 20) then
        log.warn("notify_queue.poll", "超过最大重发次数, 放弃重发", log_redact.sms(item.msg))
        if fskv.get(item.id) then
            fskv.del(item.id)
        end
        return
    end

    -- 开始发送
    local result = send(msg, item.channel)

    -- 发送成功
    if result then
        error_count = 0
        -- 检查 fskv 中如果存在则删除
        if fskv.get(item.id) then
            fskv.del(item.id)
        end
        return
    end

    -- 发送失败
    error_count = error_count + 1
    item.retry = item.retry + 1
    table.insert(msg_queue, item)
    log.info("notify_queue.poll", "等待下次重发", "当前重发次数", item.retry, "连续失败次数", error_count)

    -- 等待网络前保存，首次写入失败时在下次投递失败后再尝试
    if not item.persisted and (item.msg:find("#SMS", 1, true) or item.msg:find("#CALL", 1, true)) then
        item.persisted = fskv.set(item.id, json.encode({ channel = item.channel, msg = item.msg }))
        if not item.persisted then
            log.warn("notify_queue.poll", "待重试通知写入失败", item.id)
        end
    end
    sys.waitUntil("IP_READY", config.NETWORK_TIMEOUT_SHORT or 10000)

    -- 每累计一组连续失败才切换一次飞行模式
    local flymode_threshold = config.FLYMODE_THRESHOLD or 4  -- 从配置读取阈值
    if config.FLYMODE_ENABLE and error_count >= flymode_threshold and error_count % flymode_threshold == 0 then
        -- 开关飞行模式，增加恢复时间
        log.warn("notify_queue.poll", "连续失败次数过多, 开关飞行模式", error_count)
        if mobile_service.flymodeCycle(config.NETWORK_TIMEOUT_DEFAULT or 60000) then
            log.info("notify_queue.poll", "飞行模式操作后网络已就绪")
        else
            log.warn("notify_queue.poll", "飞行模式操作后网络未就绪")
        end
    end

end

--- 启动时从 fskv 恢复断电前未发完的队列消息 (每上电执行一次)
-- 注意: fskv.iter 返回 C 迭代器 userdata, 只能配合 fskv.next 使用, 不能像函数一样调用
local function restoreFromFskv()
    if restored then
        return
    end
    restored = true
    if fskv.iter == nil or fskv.next == nil then
        log.warn("notify_queue", "当前固件 fskv 不支持遍历, 跳过断电恢复")
        return
    end
    local iter = fskv.iter()
    if not iter then
        log.warn("notify_queue", "fskv.iter 失败, 跳过断电恢复")
        return
    end
    local fallback_channel = defaultChannels()[1]
    local count = 0
    local to_delete = {}  -- 删除操作放到遍历结束后执行
    local ok, err = pcall(function()
        while true do
            local key = fskv.next(iter)
            if not key then
                break
            end
            -- 兼容旧版 "msg-t" 前缀的遗留键
            if type(key) == "string" and (key:sub(1, #FSKV_KEY_PREFIX) == FSKV_KEY_PREFIX or key:sub(1, 5) == "msg-t") then
                local value = fskv.get(key)
                local channel, msg = fallback_channel, value
                local ok_dec, data = pcall(json.decode, value)
                if ok_dec and type(data) == "table" and type(data.channel) == "string" and type(data.msg) == "string" then
                    channel, msg = data.channel, data.msg
                end
                if notify_channels[channel] and type(msg) == "string" and msg ~= "" then
                    table.insert(msg_queue, { id = key, channel = channel, msg = msg, retry = 1, persisted = true })
                    count = count + 1
                    log.info("notify_queue", "恢复队列消息", key, "渠道", channel)
                else
                    -- 渠道已失效或内容异常, 记为待删孤儿键
                    log.warn("notify_queue", "丢弃无效持久化消息", key)
                    table.insert(to_delete, key)
                end
            end
        end
    end)
    for _, k in ipairs(to_delete) do
        pcall(fskv.del, k)
    end
    if not ok then
        log.error("notify_queue", "fskv 恢复异常", err)
    end
    if count > 0 then
        log.info("notify_queue", "断电恢复完成", "共", count, "条")
        sys.publish("NEW_MSG")
    end
end

-- 启动消息轮询任务
function notify_queue.startPoll()
    restoreFromFskv()
    TaskManager.createLoop(POLL_TASK_NAME, function()
        poll()
    end, 100, function(success, err)
        if not success then
            log.error("notify_queue", "poll task failed:", err)
        end
    end)
end

-- 停止消息轮询任务
function notify_queue.stopPoll()
    TaskManager.stopLoop(POLL_TASK_NAME)
end

-- 清理所有任务
function notify_queue.cleanup()
    notify_queue.stopPoll()
end

-- 自动启动轮询任务
sys.taskInit(function()
    sys.waitUntil("IP_READY", config.NETWORK_TIMEOUT_SHORT or 10000)
    notify_queue.startPoll()
end)

return notify_queue
