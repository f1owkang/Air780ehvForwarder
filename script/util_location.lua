local util_location = {}
local TaskManager = require("util_task")

-- Lua 5.1 兼容层: 部分固件提供全局 unpack, 新固件只有 table.unpack
local unpack = table.unpack or unpack

-- 使用局部变量避免全局污染
local PRODUCT_KEY = "v32xEAKsGTIEQxtqgwCldp5aPlcnPs3K"
local lbsLoc = require("lbsLoc")

-- 任务名称常量
local CELLINFO_TASK_NAME = "util_location_cellinfo"
local REFRESH_TASK_NAME = "util_location_refresh"

local cache = { lbs_data = { 0, 0 } }

--- 格式化经纬度 (保留小数点后 6 位, 去除末尾的 0)
-- @param value 经纬度
-- @return 格式化后的经纬度
local function formatCoord(value)
    local str = string.format("%.6f", tonumber(value) or 0)
    str = str:gsub("%.?0+$", "")
    return tonumber(str)
end

--- 生成地图链接
-- @param lat 纬度
-- @param lng 经度
-- @return 地图链接 or ""
local function getMapLink(lat, lng)
    lat, lng = lat or 0, lng or 0
    local map_link = ""
    if lat ~= 0 and lng ~= 0 then map_link = "https://apis.map.qq.com/uri/v1/marker?coord_type=1&marker=title:+;coord:" .. lat .. "," .. lng end
    log.debug("util_location.getMapLink", map_link)
    return map_link
end

--- lbsLoc.request 回调
-- time 为服务器返回的时间字节串, 但固件版本差异下也可能是数字/表, 必须做类型防护
local function getLocCb(result, lat, lng, addr, time, locType)
    local time_text = "?"
    if type(time) == "string" then
        local ok, hex = pcall(function() return time:toHex() end)
        if ok then
            time_text = hex
        end
    end
    log.info("util_location.getLocCb", "result,lat,lng,time,locType:", result, lat, lng, time_text, locType)
    -- 获取经纬度成功, 坐标系WGS84
    if result == 0 and tonumber(lat) and tonumber(lng) then
        cache.lbs_data = { lat, lng }
    else
        log.warn("util_location.getLocCb", "定位失败", result)
    end
end

--- 刷新基站信息
-- @param timeout 超时时间(单位: 秒)
local function refreshCellInfo(timeout)
    log.info("util_location.refreshCellInfo", "start")
    if cache.is_req_cell_info_running then
        log.info("util_location.refreshCellInfo", "running, wait...")
    else
        cache.is_req_cell_info_running = true
        local ok, err = pcall(mobile.reqCellInfo, timeout or 20) -- 单位: 秒
        if not ok then
            cache.is_req_cell_info_running = false
            log.error("util_location.refreshCellInfo", "请求小区信息异常:", err)
            return
        end
    end
    -- 带超时兜底: 无网时 CELL_INFO_UPDATE 可能永不发布, 不能让任务永久挂死
    local got = sys.waitUntil("CELL_INFO_UPDATE", 30000)
    if not got then
        log.warn("util_location.refreshCellInfo", "等待 CELL_INFO_UPDATE 超时")
    end
    cache.is_req_cell_info_running = false
    log.info("util_location.refreshCellInfo", "end")
end

--- 刷新基站定位信息
-- @param timeout 超时时间(单位: 毫秒)
-- @return boolean 是否启动/提交了刷新
function util_location.refresh(timeout)
    timeout = type(timeout) == "number" and timeout or 20000

    -- 防止重复刷新互相删除任务: 上一次 refresh 尚未走完时直接跳过
    if cache.refresh_running then
        log.info("util_location", "上一次定位刷新尚未结束, 跳过本次")
        return false
    end
    cache.refresh_running = true

    local task = TaskManager.create(REFRESH_TASK_NAME, function()
        local ok, err = pcall(function()
            refreshCellInfo()
            -- 第 4 个参数是 productKey: 不传时 lbsLoc 会读取全局 _G.PRODUCT_KEY,
            -- 本项目未定义该全局变量, 必须显式传入, 否则定位请求必然失败
            lbsLoc.request(getLocCb, nil, timeout, PRODUCT_KEY)
        end)
        cache.refresh_running = false
        if not ok then
            log.error("util_location", "定位刷新异常:", err)
        end
    end)
    if not task then
        cache.refresh_running = false
        log.error("util_location", "定位刷新任务创建失败")
        return false
    end
    return true
end

--- 获取位置信息
-- @return lat
-- @return lng
-- @return map_link
function util_location.get()
    local lat, lng = unpack(cache.lbs_data)
    lat, lng = formatCoord(lat), formatCoord(lng)
    return lat, lng, getMapLink(lat, lng)
end

-- 启动基站信息刷新任务（替代原来的无限循环任务）
-- 注意: 该刷新走网络信令, 过于频繁会增加耗电与运营商侧流量计数, 间隔由 config.CELLINFO_INTERVAL 控制
function util_location.startCellInfoRefresh()
    local interval = config.CELLINFO_INTERVAL or 300000  -- 默认 5 分钟, 原硬编码 30 秒
    if interval < 60000 then
        interval = 60000  -- 下限 1 分钟, 防止误配成高频
    end
    TaskManager.createLoop(CELLINFO_TASK_NAME, function()
        refreshCellInfo()
    end, interval, function(success, err)
        if not success then
            log.error("util_location", "cellinfo refresh task failed:", err)
        end
    end)
end

-- 停止基站信息刷新任务
function util_location.stopCellInfoRefresh()
    TaskManager.stopLoop(CELLINFO_TASK_NAME)
end

-- 清理所有任务
function util_location.cleanup()
    util_location.stopCellInfoRefresh()
    TaskManager.delete(REFRESH_TASK_NAME)
    cache.refresh_running = false
    cache.is_req_cell_info_running = false
end

sys.subscribe("CELL_INFO_UPDATE", function() log.debug("EVENT.CELL_INFO_UPDATE") end)

-- 模块加载时自动启动基站信息刷新
sys.taskInit(function()
    sys.waitUntil("IP_READY", config.NETWORK_TIMEOUT_SHORT or 10000)
    util_location.startCellInfoRefresh()
end)

return util_location
