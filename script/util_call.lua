-- 通话事件通知 (CC_IND -> util_notify)
-- 从 main.lua 拆出, 只负责来电/挂断事件组装, 不持有设备连接状态.

local util_notify = require "util_notify"
local util_log = require "util_log"

local is_calling = false

--- 安全读取通话号码 (cc 对象/方法缺失时返回空串)
local function lastNumber()
    if cc == nil then
        return ""
    end
    local ok, number = pcall(function() return cc.lastNum() end)
    if not ok then
        return ""
    end
    return tostring(number or "")
end

sys.subscribe("CC_IND", function(status)
    if cc == nil then return end

    if status == "INCOMINGCALL" then
        -- 来电事件, 期间会重复触发
        if is_calling then return end
        is_calling = true

        local number = lastNumber()
        log.info("cc_status", "INCOMINGCALL", "来电事件", util_log.maskNumber(number))

        -- 发送通知
        util_notify.add({ "来电号码: " .. number, "来电时间: " .. os.date("%Y-%m-%d %H:%M:%S"), "#CALL #CALL_IN" })
        return
    end

    if status == "DISCONNECTED" then
        -- 挂断事件
        is_calling = false
        local number = lastNumber()
        log.info("cc_status", "DISCONNECTED", "挂断事件", util_log.maskNumber(number))

        -- 发送通知
        util_notify.add({ "来电号码: " .. number, "挂断时间: " .. os.date("%Y-%m-%d %H:%M:%S"), "#CALL #CALL_DISCONNECTED" })
        return
    end

    log.info("cc_status", status)
end)

return true
