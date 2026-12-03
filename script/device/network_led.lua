local network_led = {}
local TaskManager = require("task_manager")

local netled_default_duration = 200
local netled_default_interval = 3000

local netled_duration = netled_default_duration
local netled_interval = netled_default_interval

local netled_inited = false
local netled_ctl = nil          -- gpio 输出函数 (gpio.setup 返回值)

local CONTROL_TASK_NAME = "network_led_control"

--- 注册网络后开始闪烁 (引脚由 config.NETLED_PIN 控制, false 关闭)
function network_led.init()
    if netled_inited then return end
    netled_inited = true

    local pin = config.NETLED_PIN
    if pin == false then
        log.info("network_led", "网络状态 LED 已禁用 (NETLED_PIN=false)")
        return
    end
    pin = pin or 27

    -- gpio.setup 在引脚非法/固件不支持时可能抛错; 不能让它中断 main 的联网初始化任务
    local ok_setup, ctl = pcall(gpio.setup, pin, 0, gpio.PULLUP)
    netled_ctl = ok_setup and ctl or nil
    if type(netled_ctl) ~= "function" then
        log.warn("network_led", "GPIO 初始化失败, 网络状态 LED 不可用", "引脚", pin,
            ok_setup and "" or ctl)
        netled_ctl = nil
        return
    end
    pcall(netled_ctl, 0)

    TaskManager.createLoop(CONTROL_TASK_NAME, function()
        if netled_ctl then pcall(netled_ctl, 1) end
        sys.waitUntil("NET_LED_UPDATE", netled_duration)
        if netled_ctl then pcall(netled_ctl, 0) end
        sys.waitUntil("NET_LED_UPDATE", netled_interval)
    end, 0, function(success, err)
        if not success then
            log.error("network_led", "control task failed:", err)
        end
    end)
end

function network_led.blink(duration, interval, restore)
    if duration == netled_duration and interval == netled_interval then return end
    netled_duration = duration or netled_default_duration
    netled_interval = interval or netled_default_interval
    log.debug("EVENT.NET_LED_UPDATE", duration, interval, restore)
    sys.publish("NET_LED_UPDATE")
    if restore then sys.timerStart(network_led.blink, restore) end
end

-- 停止网络 LED 控制任务
function network_led.stop()
    TaskManager.stopLoop(CONTROL_TASK_NAME)
    if netled_ctl then
        pcall(netled_ctl, 0)
    end
    netled_inited = false
end

-- 清理所有 LED 相关任务
function network_led.cleanup()
    network_led.stop()
end

return network_led
