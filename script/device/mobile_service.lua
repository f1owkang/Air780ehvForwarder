local mobile_service = {}
local cell_location = require "cell_location"
local log_redact = require "log_redact"

-- 飞行模式自愈重入保护: 定时任务/Qbot 指令/备用通知可能同时触发
local flymode_running = false

--- 移动网络是否已注册: 1=本地 5/6/7=漫游或仅短信 8/9/10=受限服务
-- @param status 可选, 不传则读取 mobile.status()
-- @return boolean
function mobile_service.isNetworkRegistered(status)
    local st = status or mobile.status()
    return st == 1 or st == 5 or st == 6 or st == 7 or st == 8 or st == 9 or st == 10
end

--- 执行一次飞行模式自愈 (必须在协程中调用, 禁止在回调里直接调用)
-- @param timeout 等待 IP_READY 的超时时间(毫秒)
-- @return boolean 网络是否恢复
function mobile_service.flymodeCycle(timeout)
    if flymode_running then
        log.warn("mobile_service", "飞行模式自愈已在进行中, 跳过本次")
        return false
    end
    flymode_running = true
    timeout = timeout or (config and config.NETWORK_TIMEOUT_DEFAULT) or 60000
    log.warn("mobile_service", "飞行模式自愈开始")
    local cycle_ok, cycle_err = pcall(function()
        mobile.flymode(0, true)
        sys.wait(3000)   -- 保持飞行模式 3 秒, 让网络模块完全掉线
        mobile.flymode(0, false)
    end)
    if not cycle_ok then
        log.error("mobile_service", "飞行模式切换异常, 尝试恢复网络", cycle_err)
        pcall(mobile.flymode, 0, false)
        flymode_running = false
        return false
    end
    local ok = sys.waitUntil("IP_READY", timeout)
    flymode_running = false
    log.info("mobile_service", "飞行模式自愈结束", ok and "网络已就绪" or "网络未就绪")
    return ok
end

--- 获取本机号码，支持多种方法和重试机制
-- @param max_retries number, 最大重试次数，默认3次 (非协程环境不能等待, 重试间隔为 0)
-- @return string|nil, 获取到的号码或nil
function mobile_service.getLocalNumber(max_retries)
    max_retries = max_retries or 3
    local sim_id = mobile.simid()
    local network_status = mobile.status()
    log.info("mobile_service.getLocalNumber", "开始获取本机号码",
             "SIMID:", sim_id, "网络状态:", network_status, "最大重试:", max_retries)

    -- 简化版本：不使用sys.wait，避免在非协程环境中出错
    for retry = 1, max_retries do
        -- 检查网络状态 (漫游/仅短信注册也算已注册)
        if mobile_service.isNetworkRegistered(network_status) then
            -- 方法1: 直接获取号码
            local number = mobile.number(sim_id)
            if number and number ~= "" and number ~= "00000000000" then
                log.info("mobile_service.getLocalNumber", "方法1获取成功", "号码:", log_redact.maskNumber(number), "重试次数:", retry)
                return number
            end
            -- 方法2: 通过IMSI推断（部分运营商可以从IMSI推断号码段）
            local imsi = mobile.imsi(sim_id)
            log.info("mobile_service.getLocalNumber", "尝试方法2: IMSI分析", "IMSI", imsi and "已获取" or "无")
            -- 方法3: 通过ICCID分析SIM卡信息
            local iccid = mobile.iccid(sim_id)
            log.info("mobile_service.getLocalNumber", "尝试方法3: ICCID分析", "ICCID", iccid and "已获取" or "无")
        else
            log.warn("mobile_service.getLocalNumber", "网络未注册", "状态:", network_status, "重试:", retry)
        end

        log.warn("mobile_service.getLocalNumber", "获取失败", "重试:", retry)
        -- 在非协程环境中不能使用sys.wait，所以直接重试
        if retry < max_retries then
            network_status = mobile.status()
        end
    end

    log.error("mobile_service.getLocalNumber", "获取失败，已达到最大重试次数")
    return nil
end
--- 获取设备唯一标识符（用于替代号码显示）
-- @return table, 包含各种设备标识
function mobile_service.getDeviceIdentifiers()
    local identifiers = {}
    -- IMEI
    local imei = mobile.imei()
    if imei and imei ~= "" then
        identifiers.imei = imei
    end
    -- IMSI
    local imsi = mobile.imsi()
    if imsi and imsi ~= "" then
        identifiers.imsi = imsi
        -- 从IMSI提取运营商信息和部分号码信息
        if #imsi >= 15 then
            identifiers.mcc = imsi:sub(1, 3)  -- 移动国家代码
            identifiers.mnc = imsi:sub(4, 5)  -- 移动网络代码
            identifiers.msin = imsi:sub(6)   -- 用户标识
        end
    end
    -- ICCID
    local iccid = mobile.iccid()
    if iccid and iccid ~= "" then
        identifiers.iccid = iccid
    end
    -- SIM卡ID
    local simid = mobile.simid()
    identifiers.simid = simid
    -- 不在串口日志中输出完整 IMEI/IMSI/ICCID (敏感设备标识), 只记录是否获取成功
    log.info("mobile_service.getDeviceIdentifiers", "设备标识符",
        "IMEI", identifiers.imei and "已获取" or "无",
        "IMSI", identifiers.imsi and "已获取" or "无",
        "ICCID", identifiers.iccid and "已获取" or "无",
        "SIM", tostring(simid))
    return identifiers
end
--- 生成设备标识文本（用于通知显示）
-- @return string, 设备标识文本
function mobile_service.getDeviceIdentityText()
    local identifiers = mobile_service.getDeviceIdentifiers()
    local text = ""
    if identifiers.imei then
        text = text .. "IMEI: " .. identifiers.imei .. "\n"
    end
    if identifiers.imsi then
        -- 完整显示IMSI
        text = text .. "IMSI: " .. identifiers.imsi .. "\n"
    end
    if identifiers.iccid then
        -- 完整显示ICCID
        text = text .. "SIM卡: " .. identifiers.iccid
    end
    return text
end
--- 验证 pin 码
-- @param pin_code string, pin 码
function mobile_service.pinVerify(pin_code)
    local sim_id = mobile.simid()
    pin_code = tostring(pin_code or "")
    if #pin_code < 4 or #pin_code > 8 then
        log.warn("mobile_service.pinVerify", "pin 码长度不正确")
        return
    end
    local cpin_is_ready = mobile.simPin(sim_id)
    if cpin_is_ready then
        log.info("mobile_service.pinVerify", "无需验证 pin 码")
        return
    end
    cpin_is_ready = mobile.simPin(sim_id, mobile.PIN_VERIFY, pin_code)
    log.info("mobile_service.pinVerify", "验证 pin 码" .. (cpin_is_ready and "成功" or "失败"))
end
-- 运营商数据
local oper_data = {
    -- 中国移动
    ["46000"] = { "CM", "中国移动", { "10086", "CXLL" } },
    ["46002"] = { "CM", "中国移动", { "10086", "CXLL" } },
    ["46007"] = { "CM", "中国移动", { "10086", "CXLL" } },
    ["46008"] = { "CM", "中国移动", { "10086", "CXLL" } },
    -- 中国联通
    ["46001"] = { "CU", "中国联通", { "10010", "2082" } },
    ["46006"] = { "CU", "中国联通", { "10010", "2082" } },
    ["46009"] = { "CU", "中国联通", { "10010", "2082" } },
    ["46010"] = { "CU", "中国联通", { "10010", "2082" } },
    -- 中国电信
    ["46003"] = { "CT", "中国电信", { "10001", "108" } },
    ["46005"] = { "CT", "中国电信", { "10001", "108" } },
    ["46011"] = { "CT", "中国电信", { "10001", "108" } },
    ["46012"] = { "CT", "中国电信", { "10001", "108" } },
    -- 中国广电
    ["46015"] = { "CB", "中国广电" },
}
--- 获取 MCC 和 MNC
-- @return MCC or -1
-- @return MNC or -1
function mobile_service.getMccMnc()
    local imsi = mobile.imsi(mobile.simid()) or ""
    if #imsi < 5 then
        return -1, -1
    end
    return string.sub(imsi, 1, 3), string.sub(imsi, 4, 5)
end
--- 获取 Band
-- @return Band or -1
function mobile_service.getBand()
    local info = (mobile.getCellInfo() or {})[1] or {}
    return info.band or -1
end

--- 读取供电电压 (VBAT, 毫伏), 用于状态展示与低电告警
-- adc.read 返回 (原始值, 计算值mV), 必须取第二个返回值
-- @return number|nil 电压毫伏值, 固件/平台不支持或读取失败时返回 nil
function mobile_service.getVoltage()
    local ok, mv = pcall(function()
        if adc == nil or adc.CH_VBAT == nil then
            return nil
        end
        adc.open(adc.CH_VBAT)
        local _, v = adc.read(adc.CH_VBAT)
        adc.close(adc.CH_VBAT)
        if type(v) == "number" and v > 0 then
            return v
        end
        return nil
    end)
    if ok then
        return mv
    end
    return nil
end
--- 获取运营商
-- @param is_zh 是否返回中文
-- @return 运营商 or ""
function mobile_service.getOper(is_zh)
    local imsi = mobile.imsi(mobile.simid()) or ""
    local mcc, mnc = string.sub(imsi, 1, 3), string.sub(imsi, 4, 5)
    local mcc_mnc = mcc .. mnc
    local oper = oper_data[mcc_mnc]
    if oper then
        return is_zh and oper[2] or oper[1]
    else
        return mcc_mnc
    end
end
--- 发送查询流量短信
-- @return boolean 是否已提交发送
function mobile_service.queryTraffic()
    local call_ok, result = pcall(function()
        local imsi = mobile.imsi(mobile.simid()) or ""
        local mcc_mnc = string.sub(imsi, 1, 5)
        local oper = oper_data[mcc_mnc]
        if oper and oper[3] then
            local ok = sms.send(oper[3][1], oper[3][2])
            if not ok then
                log.error("mobile_service.queryTraffic", "查询流量短信发送失败", oper[3][1], oper[3][2])
            end
            return ok
        end
        log.warn("mobile_service.queryTraffic", "查询流量代码未配置", mcc_mnc)
        return false
    end)
    if not call_ok then
        log.error("mobile_service.queryTraffic", "查询流量异常", result)
        return false
    end
    return result == true
end
--- 获取网络状态
-- @return 网络状态
function mobile_service.status()
    local codes = {
        [0] = "网络未注册",
        [1] = "网络已注册",
        [2] = "网络搜索中",
        [3] = "网络注册被拒绝",
        [4] = "网络状态未知",
        [5] = "网络已注册,漫游",
        [6] = "网络已注册,仅SMS",
        [7] = "网络已注册,漫游,仅SMS",
        [8] = "网络已注册,紧急服务",
        [9] = "网络已注册,非主要服务",
        [10] = "网络已注册,非主要服务,漫游",
    }
    local mobile_status = mobile.status()
    if mobile_status and mobile_status >= 0 and mobile_status <= 10 then
        return codes[mobile_status] or "未知网络状态"
    end
    return "未知网络状态"
end
--- 追加设备信息
--- @return string
local function buildDeviceInfo()
    local msg = "\n"
    -- 本机号码
    local number = mobile_service.getLocalNumber(2)  -- 减少重试次数, 避免阻塞回调
    local number_source = ""
    if number and number ~= "" then
        number_source = "(系统获取)"
    elseif config.FALLBACK_LOCAL_NUMBER and config.FALLBACK_LOCAL_NUMBER ~= "" then
        number = config.FALLBACK_LOCAL_NUMBER
        number_source = "(备用号码)"
    end
    if number and number ~= "" then
        msg = msg .. "\n本机号码: " .. number .. " " .. number_source
        log.info("mobile_service", "本机号码获取成功", log_redact.maskNumber(number), number_source)
    else
        log.warn("mobile_service", "无法获取本机号码，系统接口返回空，备用号码未配置")
        -- 添加设备标识信息作为替代
        local identity_text = mobile_service.getDeviceIdentityText()
        if identity_text ~= "" then
            msg = msg .. "\n设备标识:\n" .. identity_text
        end
    end
    -- 开机时长
    local ms = mcu.ticks()
    local seconds = math.floor(ms / 1000)
    local minutes = math.floor(seconds / 60)
    local hours = math.floor(minutes / 60)
    seconds = seconds % 60
    minutes = minutes % 60
    local boot_time = string.format("%02d:%02d:%02d", hours, minutes, seconds)
    if ms >= 0 then
        msg = msg .. "\n开机时长: " .. boot_time
    end
    -- 运营商
    local oper = mobile_service.getOper(true)
    if oper ~= "" then
        msg = msg .. "\n运营商: " .. oper
    end
    -- 信号强度
    local rsrp = mobile.rsrp()
    local csq = mobile.csq()
    if rsrp and rsrp ~= 0 then
        msg = msg .. "\n信号强度: " .. rsrp .. "dBm (RSRP)"
        if csq and csq >= 0 and csq <= 31 then
            msg = msg .. " CSQ:" .. csq
        end
    else
        msg = msg .. "\n信号强度: 获取失败"
    end
    -- 位置
    local _, _, map_link = cell_location.get()
    if map_link ~= "" then
        msg = msg .. "\n位置: " .. map_link
    end
    return msg
end

--- 追加设备信息 (任何设备接口异常都不影响通知/短信转发主流程)
--- @return string
function mobile_service.appendDeviceInfo()
    local ok, msg = pcall(buildDeviceInfo)
    if ok and type(msg) == "string" then
        return msg
    end
    log.error("mobile_service", "设备信息追加异常", msg)
    return "\n设备信息获取失败"
end

return mobile_service
