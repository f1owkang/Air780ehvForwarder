-- 联网后的开机初始化与周期任务
-- 从 main.lua 拆出: 等 IP_READY -> LED/转发/Qbot -> 开机通知 -> 周期任务/重启定时器.

local util_netled = require "util_netled"
local util_forward = require "util_forward"
local util_qqbot = require "util_qqbot"
local util_notify = require "util_notify"
local util_mobile = require "util_mobile"
local util_location = require "util_location"
local util_task = require "util_task"

local util_boot = {}
local started = false

-- 常驻任务不用于判断"是否有操作正在进行", 否则每次定时重启都会误判为活跃并延迟 60 秒
local LONG_LIVED_TASKS = {
    util_notify_poll = true,
    util_netled_control = true,
    util_location_cellinfo = true,
    qqbot_main = true,
    qqbot_watchdog = true,
}

local function startBootNotify()
    if not config.BOOT_NOTIFY then
        log.info("util_boot", "开机通知已禁用", "BOOT_NOTIFY", config.BOOT_NOTIFY)
        return
    end

    local boot_reason = tostring(pm.lastReson() or "unknown")

    log.info("util_boot", "准备发送开机通知", "BOOT_NOTIFY", config.BOOT_NOTIFY, "开机原因", boot_reason)

    -- 先声明再赋值: 回调闭包内引用的 timer_id 必须是这个 local
    local timer_id
    timer_id = sys.timerStart(function()
        -- 5 秒后再拼设备信息, 给开机定位留出完成时间
        local boot_msg = "#BOOT_" .. boot_reason
        if config.NOTIFY_APPEND_MORE_INFO then
            boot_msg = boot_msg .. util_mobile.appendDeviceInfo()
        end
        log.info("util_boot", "定时器触发，开始发送开机通知", "消息长度", #boot_msg, "定时器ID", timer_id)

        local forward_success = util_forward.forwardMessage(boot_msg, "BOOT")
        if forward_success then
            log.info("util_boot", "开机通知已提交转发规则")
        else
            log.info("util_boot", "转发规则发送失败或无规则，使用默认通知方式")
            local queued = util_notify.add(boot_msg)
            log.info("util_boot", "开机通知入队结果", queued)
        end
    end, 1000 * 5)

    log.info("util_boot", "定时器已启动", "ID", timer_id, "延迟", 5000, "毫秒")
end

local function startPeriodicTasks()
    -- 定时同步时间
    if os.time() < 1714500000 then
        socket.sntp()
    end
    if type(config.SNTP_INTERVAL) == "number" and config.SNTP_INTERVAL >= 1000 * 60 then
        sys.timerLoopStart(socket.sntp, config.SNTP_INTERVAL)
    end

    -- 定时查询流量
    if type(config.QUERY_TRAFFIC_INTERVAL) == "number" and config.QUERY_TRAFFIC_INTERVAL >= 1000 * 60 then
        sys.timerLoopStart(util_mobile.queryTraffic, config.QUERY_TRAFFIC_INTERVAL)
    end

    -- 定时基站定位 (可选); 开机首次定位已在 start() 中触发
    if type(config.LOCATION_INTERVAL) == "number" and config.LOCATION_INTERVAL >= 1000 * 60 then
        sys.timerLoopStart(util_location.refresh, config.LOCATION_INTERVAL)
    end

    -- 定时上报
    if type(config.REPORT_INTERVAL) == "number" and config.REPORT_INTERVAL >= 1000 * 60 then
        sys.timerLoopStart(function() util_notify.add("#ALIVE_REPORT") end, config.REPORT_INTERVAL)
    end
end

local function startRestartTimer()
    local restart_enabled = config.RESTART_ENABLED
    local restart_interval = config.RESTART_INTERVAL or (72 * 60 * 60 * 1000)

    if not restart_enabled then
        log.info("util_boot", "设备自动重启已禁用")
        return
    end

    -- 定时器回调里严禁 sys.wait, 统一发 DEVICE_RESTART 事件
    sys.timerLoopStart(function()
        log.info("util_boot", "准备重启设备", "重启间隔", restart_interval / 1000 / 60, "分钟")

        local active_tasks = {}
        for _, task_name in ipairs(util_task.list()) do
            if not LONG_LIVED_TASKS[task_name] then
                active_tasks[#active_tasks + 1] = task_name
            end
        end
        if #active_tasks > 0 then
            log.info("util_boot", "发现活跃任务，延迟重启", "任务数量", #active_tasks)
            for _, task_name in ipairs(active_tasks) do
                log.info("util_boot", "活跃任务", task_name)
            end
            sys.timerStart(function()
                log.info("util_boot", "延迟重启设备")
                sys.publish("DEVICE_RESTART")
            end, 60000)
        else
            log.info("util_boot", "无活跃任务，立即重启设备")
            sys.publish("DEVICE_RESTART")
        end
    end, restart_interval)
end

--- 启动联网后的初始化任务 (只执行一次)
function util_boot.start()
    if started then
        return
    end
    started = true

    sys.taskInit(function()
        -- 等待网络环境准备就绪 (老配置缺少超时字段时使用安全默认值)
        sys.waitUntil("IP_READY", config.NETWORK_TIMEOUT_LONG or 300000)

        util_netled.init()

        if util_forward.init() then
            log.info("util_boot", "转发模块初始化成功")
        else
            log.error("util_boot", "转发模块初始化失败")
        end

        -- 启动 Qbot 交互通道 (独立任务, 异常不影响转发主流程)
        util_qqbot.start()

        -- 先发起定位, 5 秒后的开机通知有机会带上位置
        util_location.refresh()

        startBootNotify()
        startPeriodicTasks()
        startRestartTimer()
    end)
end

return util_boot
