-- 配置归一化: 对关键数值/布尔/引脚字段做类型与范围兜底
-- 目的: 旧配置缺字段或误填类型时, 不在任务/定时器里出现 nil/string 比较错误.

local config_normalize = {}

-- { key, default, min } ; 数值 < min 时回退 default
local NUMERIC = {
    { "NETWORK_TIMEOUT_DEFAULT", 60000,       1000 },
    { "NETWORK_TIMEOUT_LONG",    300000,      1000 },
    { "NETWORK_TIMEOUT_SHORT",   10000,       1000 },
    { "RESTART_INTERVAL",        72 * 3600000, 60000 },
    { "FLYMODE_INTERVAL",        12 * 3600000, 0 },
    { "SNTP_INTERVAL",           6 * 3600000,  0 },
    { "QUERY_TRAFFIC_INTERVAL",  0,            0 },
    { "LOCATION_INTERVAL",       0,            0 },
    { "CELLINFO_INTERVAL",       300000,       60000 },
    { "REPORT_INTERVAL",         0,            0 },
    { "BAT_LOW_MV",              3500,         1 },
    { "BAT_CHECK_INTERVAL",      600000,       60000 },
    { "NOTIFY_RETRY_MAX",        20,           0 },
    { "FLYMODE_THRESHOLD",       4,            1 },
}

local BOOLEAN = {
    "BOOT_NOTIFY", "FILTER_BOOT_NOTIFY", "NOTIFY_APPEND_MORE_INFO", "LOG_SMS_CONTENT",
    "RESTART_ENABLED", "FLYMODE_ENABLE", "BAT_MONITOR",
    "QQBOT_ENABLED", "QQBOT_MARKDOWN", "QQBOT_BUTTONS", "QQBOT_MENU", "QQBOT_NIGHT_SAVE",
}

local PIN_KEYS = { "POWERKEY_PIN", "NETLED_PIN" }

-- 敏感字符串: 类型错误日志中禁止打印原值
local SENSITIVE_STRING_KEYS = {
    ["PIN_CODE"] = true,
    ["FALLBACK_LOCAL_NUMBER"] = true,
    ["QQBOT_SECRET"] = true,
    ["FEISHU_SECRET"] = true,
    ["DINGTALK_SECRET"] = true,
}

-- 字符串字段: 缺失或类型错误时回退默认
local STRING_DEFAULTS = {
    ["ROLE"] = "MASTER",
    ["FALLBACK_LOCAL_NUMBER"] = "",
    ["PIN_CODE"] = "",
    ["FEISHU_WEBHOOK"] = "",
    ["FEISHU_SECRET"] = "",
    ["WECOM_WEBHOOK"] = "",
    ["DINGTALK_WEBHOOK"] = "",
    ["DINGTALK_SECRET"] = "",
    ["CUSTOM_POST_URL"] = "",
    ["CUSTOM_POST_CONTENT_TYPE"] = "application/x-www-form-urlencoded",
    ["QQBOT_APPID"] = "",
    ["QQBOT_SECRET"] = "",
    ["QQBOT_NIGHT_START"] = "23:30",
    ["QQBOT_NIGHT_END"] = "07:00",
}

-- 表字段: 类型错误时回退空表
local TABLE_DEFAULTS = {
    ["FORWARD_RULES"] = true,
    ["SMS_ADMIN_NUMBERS"] = true,
    ["QQBOT_ALLOW"] = true,
}

--- 归一化配置表 (就地修改并返回)
-- @param cfg config 表
-- @return table 归一化后的 config
function config_normalize.normalize(cfg)
    if type(cfg) ~= "table" then
        return cfg
    end

    for _, item in ipairs(NUMERIC) do
        local key, default, min = item[1], item[2], item[3]
        local v = cfg[key]
        if type(v) ~= "number" or v < min then
            if v ~= nil then
                log.warn("config_normalize", "配置值无效, 使用默认值", key, v, default)
            end
            cfg[key] = default
        end
    end

    for _, key in ipairs(BOOLEAN) do
        local v = cfg[key]
        if v ~= nil and type(v) ~= "boolean" then
            log.warn("config_normalize", "布尔配置类型错误, 按 false 处理", key, v)
            cfg[key] = false
        end
    end

    for _, key in ipairs(PIN_KEYS) do
        local v = cfg[key]
        if v ~= nil and v ~= false and type(v) ~= "number" then
            log.warn("config_normalize", "引脚配置类型错误, 按未配置处理", key, v)
            cfg[key] = nil
        end
    end

    for key, default in pairs(STRING_DEFAULTS) do
        local v = cfg[key]
        if v == nil then
            cfg[key] = default
        elseif type(v) ~= "string" then
            local shown = SENSITIVE_STRING_KEYS[key] and "[已隐藏]" or v
            log.warn("config_normalize", "字符串配置类型错误, 使用默认值", key, shown, default)
            cfg[key] = default
        end
    end
    if type(cfg.ROLE) == "string" then
        cfg.ROLE = cfg.ROLE:upper()
    end

    for key in pairs(TABLE_DEFAULTS) do
        if type(cfg[key]) ~= "table" then
            log.warn("config_normalize", "表配置类型错误, 使用空表", key, type(cfg[key]))
            cfg[key] = {}
        end
    end

    return cfg
end

return config_normalize
