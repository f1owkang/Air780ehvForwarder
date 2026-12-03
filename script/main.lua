PROJECT = "air780ehv_forwarder"
VERSION = "1.6.0"

log.info("main", PROJECT, VERSION)
log.info("main", "开机原因", pm.lastReson())

sys = require "sys"
sysplus = require "sysplus"

-- config.lua 为本地配置(已 gitignore), 首次使用请复制 config.example.lua 为 config.lua 并修改
local ok_config, loaded_config = pcall(require, "config")
if not ok_config or type(loaded_config) ~= "table" then
    log.error("main", "缺少 config.lua 或格式错误! 请复制 script/config.example.lua 为 script/config.lua, 修改后重新烧录")
    if not ok_config then
        log.error("main", "加载错误", loaded_config)
    else
        log.error("main", "config.lua 的返回值不是 table")
    end
    -- sys.wait 只能在协程中调用: 进入常驻空转, 不再加载后续模块
    sys.taskInit(function()
        while true do
            sys.wait(60000)
        end
    end)
    sys.run()
    return
end
config = loaded_config

-- 日志级别 (DEBUG/INFO/WARN/ERROR), 非法值回退 DEBUG
local log_level = type(config.LOG_LEVEL) == "string" and config.LOG_LEVEL:upper() or "DEBUG"
if log_level ~= "DEBUG" and log_level ~= "INFO" and log_level ~= "WARN" and log_level ~= "ERROR" then
    log_level = "DEBUG"
end
log.setLevel(log_level)
log.info("main", "日志级别", log_level)

-- 关键配置归一化: 旧配置缺字段/误填类型时, 避免任务与定时器中出现 nil/string 比较错误
config_normalize = require "config_normalize"
config_normalize.normalize(config)

-- 添加硬狗防止程序卡死
wdt.init(9000)
sys.timerLoopStart(wdt.feed, 3000)


-- 定时回收内存, 避免长期运行内存增长
sys.timerLoopStart(function()
       log.info("回收一次内存")
       collectgarbage("collect")
end,3600000) -- 每小时回收一次内存


-- 设置 DNS
socket.setDNS(nil, 1, "119.29.29.29")
socket.setDNS(nil, 2, "223.5.5.5")

-- SIM 自动恢复, 周期性获取小区信息, 网络遇到严重故障时尝试自动恢复等功能
mobile.setAuto(10000, 300000, 8, true, 120000)


-- 初始化 fskv
log.info("main", "fskv.init", fskv.init())
runtime_config = require "runtime_config"
runtime_config.load()

-- 加载模块
log_redact = require "log_redact"
webhook_sign = require "webhook_sign"
http_client = require "http_client"
pushplus_client = require "pushplus_client"
tgbot = require "tgbot"
network_led = require "network_led"
mobile_service = require "mobile_service"
cell_location = require "cell_location"
notify_queue = require "notify_queue"
voice_call = require "voice_call"
forward_rules = require "forward_rules"
sms_cmd = require "sms_cmd"
power_key = require "power_key"
task_manager = require "task_manager"
text_utf8 = require "text_utf8"
sms_store = require "sms_store"
sms_codec = require "sms_codec"
qqbot_text = require "qqbot_text"
qqbot_net = require "qqbot_net"
qqbot_api = require "qqbot_api"
qqbot_view = require "qqbot_view"
qqbot_cmd = require "qqbot_cmd"
qqbot = require "qqbot"
device_boot = require "device_boot"

-- 电源键初始化 (GPIO + 短按/双击/长按事件)
power_key.init()



if config.ROLE == "SLAVE" then
    -- 串口配置
    uart.setup(1, 115200, 8, 1, uart.NONE)
    -- 串口接收回调
    uart.on(1, "receive", function(id, len)
        -- 限制单次读取最大数据量，防止内存溢出
        local max_read_len = 1024  -- 最大1KB
        if len > max_read_len then
            len = max_read_len
            log.warn("uart", "数据量过大，截断处理", len)
        end

        local data = uart.read(id, len)
        if not data or data == "" then
            return
        end

        log.info("uart", "读取数据", id, len, log_redact.sms(data))
        -- 从机, 通过串口发送数据
        uart.write(1, data)
    end)
end

-- 短信接收回调
sms.setNewSmsCb(function(sender_number, sms_content, m)
    -- 元数据缺失或字段异常时不能让回调中断, 否则这条短信会直接丢失
    m = type(m) == "table" and m or {}
    local year = tonumber(m.year) or 0
    if year > 0 and year < 100 then
        year = year + 2000
    end
    local time = string.format("%04d/%02d/%02d %02d:%02d:%02d",
        year, tonumber(m.mon) or 0, tonumber(m.day) or 0,
        tonumber(m.hour) or 0, tonumber(m.min) or 0, tonumber(m.sec) or 0)
    sms_content = type(sms_content) == "string" and sms_content or ""
    sms_content = sms_codec.fix(sms_content)
    log.info("smsCallback", time, log_redact.maskNumber(sender_number), log_redact.sms(sms_content))

    -- 缓存最近短信, 供 Qbot 等交互通道查询
    sms_store.save(sender_number, sms_content, time)

    -- 短信控制 + 转发 (内部处理管理员白名单)
    sms_cmd.handle(sender_number, sms_content, time)
end)

-- 联网后的初始化与周期任务由 device_boot 启动
device_boot.start()

sys.taskInit(function()
    if type(config.PIN_CODE) ~= "string" or config.PIN_CODE == "" then
        return
    end
    -- 开机等待短时间仍未联网, 再进行 pin 验证
    if not sys.waitUntil("IP_READY", config.NETWORK_TIMEOUT_SHORT or 10000) then
        mobile_service.pinVerify(config.PIN_CODE)
    end
end)

-- 定时开关飞行模式 (定时器回调不能 sys.wait, 交给任务执行完整的掉线/恢复)
-- 上一次自愈未结束时跳过, 避免同名任务被删除后卡在飞行模式
if type(config.FLYMODE_INTERVAL) == "number" and config.FLYMODE_INTERVAL >= 1000 * 60 then
    sys.timerLoopStart(function()
        if not task_manager.exists("flymode_cycle") then
            task_manager.create("flymode_cycle", function()
                mobile_service.flymodeCycle()
            end)
        end
    end, config.FLYMODE_INTERVAL)
end

-- 通话相关事件统一由 voice_call 模块订阅处理

-- 全局任务清理函数
--- 清理模块时单模块异常不能阻塞设备重启
local function safeCleanup(name, fn)
    if type(fn) ~= "function" then
        return
    end
    local ok, err = pcall(fn)
    if not ok then
        log.error("main", "模块清理异常, 继续重启", name, err)
    end
end

function cleanupAllTasks()
    log.info("main", "开始清理所有任务")

    -- 清理各模块任务
    safeCleanup("notify_queue", notify_queue.cleanup)
    safeCleanup("cell_location", cell_location.cleanup)
    safeCleanup("network_led", network_led.cleanup)
    safeCleanup("qqbot", qqbot.cleanup)

    -- 清理任务管理器中的所有任务
    safeCleanup("task_manager", task_manager.cleanup)

    log.info("main", "所有任务清理完成")
end

-- 设置调试模式
task_manager.setDebug(false)  -- 可设置为true查看详细日志

-- 统一重启协程: 所有重启请求(DEVICE_RESTART 事件)都在协程内完成清理与复位,
-- 定时器/回调里严禁 sys.wait, 只发事件
sys.taskInit(function()
    while true do
        sys.waitUntil("DEVICE_RESTART")
        log.info("main", "执行设备重启流程")
        cleanupAllTasks()
        sys.wait(1000)  -- 等待任务清理完成
        rtos.restart()
    end
end)

-- 供电电压监控: 周期读取 VBAT, 低于阈值时走备用通知告警 (config.BAT_MONITOR 关闭则跳过)
sys.taskInit(function()
    if config.BAT_MONITOR == false then
        log.info("main", "电压监控已禁用", "BAT_MONITOR", config.BAT_MONITOR)
        return
    end
    sys.waitUntil("IP_READY", config.NETWORK_TIMEOUT_LONG or 300000)
    local low_threshold = config.BAT_LOW_MV or 3500  -- 毫伏
    local last_warn = 0
    while true do
        local mv = mobile_service.getVoltage()
        if mv and mv > 0 then
            log.info("main", "供电电压", string.format("%.2f V", mv / 1000))
            -- 只在读数处于合理区间(3.0~6.0V)时才判定低电, 异常读数只记录不告警, 防止误报刷屏
            if mv >= 3000 and mv < low_threshold and mcu.ticks() - last_warn > 3600000 then  -- 低电每小时最多告警一次
                last_warn = mcu.ticks()
                log.warn("main", "供电电压过低", mv .. "mV < " .. low_threshold .. "mV")
                notify_queue.add("#BAT_LOW 供电电压过低: " .. string.format("%.2f V", mv / 1000)
                    .. "（阈值 " .. string.format("%.2f V", low_threshold / 1000) .. "），请检查供电")
            end
        end
        sys.wait(config.BAT_CHECK_INTERVAL or 600000)  -- 默认 10 分钟一次
    end
end)

sys.run()
