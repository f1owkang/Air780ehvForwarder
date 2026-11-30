-- 电源键处理: GPIO 中断 + 短按/双击/长按动作
-- 从 main.lua 拆出; 平台引脚自动匹配, 支持 POWERKEY_PIN=false 显式关闭.

local util_forward = require "util_forward"
local util_notify = require "util_notify"
local util_mobile = require "util_mobile"

local pin_table = {
    ["EC618"] = 35,
    ["EC718P"] = 46,
    ["AIR780E"] = 35,
    ["AIR780EP"] = 35,
    ["AIR780E4G"] = 35,
}

local util_powerkey = {}
local single_click_timer = nil

local function send_test_message(tag, msg_type, text)
    local forward_success = util_forward.forwardMessage(text, msg_type)
    if forward_success then
        log.info("util_powerkey", tag, "已提交转发规则")
    else
        log.info("util_powerkey", tag, "转发规则未命中/失败, 使用备用通知")
        util_notify.add(text)
    end
end

--- 初始化电源键 (平台未匹配/显式关闭时只记录日志)
-- @return boolean 是否完成 GPIO 配置
function util_powerkey.init()
    local bsp = rtos.bsp()
    local pin = config.POWERKEY_PIN
    if pin == nil then
        pin = pin_table[bsp]
    end

    log.info("util_powerkey", "硬件平台:", bsp, "电源键引脚:", pin or "未找到")
    if pin == false then
        log.info("util_powerkey", "电源键功能已显式关闭 (POWERKEY_PIN=false)")
        return false
    end
    if not pin then
        log.warn("util_powerkey", "未找到支持的平台电源键引脚配置")
        return false
    end

    local last_press_time, last_release_time = 0, 0
    -- gpio.setup 在非法引脚/固件不支持时可能抛错; 不能让它中断 main 的模块加载
    local ok_setup, gpio_result = pcall(gpio.setup, pin, function()
        local current_time = mcu.ticks()
        local pin_state = gpio.get(pin)
        log.debug("util_powerkey", "电源键中断触发，引脚状态:", pin_state)

        -- 按下
        if pin_state == 0 then
            last_press_time = current_time
            log.debug("util_powerkey", "电源键按下")
            return
        end
        -- 释放
        if last_press_time == 0 then -- 开机前已经按下, 开机后释放
            log.debug("util_powerkey", "电源键释放，但按下时间为0，忽略")
            return
        end
        if current_time - last_release_time < 250 then -- 防止连按
            log.debug("util_powerkey", "电源键连按，忽略")
            return
        end
        local duration = current_time - last_press_time
        last_release_time = current_time
        log.info("util_powerkey", "电源键释放，持续时间:", duration, "ms")

        if duration > 2000 then
            sys.publish("POWERKEY_LONG_PRESS", duration)
        elseif duration > 50 then
            sys.publish("POWERKEY_SHORT_PRESS", duration)
        end
    end, gpio.PULLUP)

    if not ok_setup then
        log.error("util_powerkey", "电源键GPIO配置异常", "引脚", pin, gpio_result)
        return false
    end
    log.info("util_powerkey", "电源键GPIO配置结果:", gpio_result)

    -- 短按/双击: 500ms 内第二次短按视为双击
    sys.subscribe("POWERKEY_SHORT_PRESS", function()
        if single_click_timer then
            sys.timerStop(single_click_timer)
            single_click_timer = nil
            log.info("util_powerkey", "检测到双击，发送开机通知测试")
            send_test_message("双击测试", "BOOT_TEST",
                "#BOOT_TEST_" .. tostring(pm.lastReson() or "unknown"))
        else
            single_click_timer = sys.timerStart(function()
                single_click_timer = nil
                log.info("util_powerkey", "短按电源键，发送测试通知")
                send_test_message("短按测试", "TEST", "#ALIVE")
            end, 500)
        end
    end)

    -- 长按查询流量
    sys.subscribe("POWERKEY_LONG_PRESS", function(duration)
        log.info("util_powerkey", "收到电源键长按事件，持续时间:", duration, "ms")
        util_mobile.queryTraffic()
    end)

    return true
end

return util_powerkey
