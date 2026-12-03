local runtime_config = {}
local KEY = "qqbot_config_v1"
local switches = {
    ["上线"] = "FILTER_BOOT_NOTIFY",
    ["设备"] = "NOTIFY_APPEND_MORE_INFO",
}
local base
local edits = {}
local defaults = {}

local function ruleAt(index)
    local rule = index and base[index]
    return type(rule) == "table" and rule or nil
end

local function valid(key, value)
    for _, field in pairs(switches) do
        if key == field then return type(value) == "boolean" end
    end
    local index, field = key:match("^(%d+)_(%a+)$")
    if not ruleAt(tonumber(index)) then return false end
    if field == "target" then
        return type(value) == "number" and ruleAt(value) ~= nil
    elseif field == "enabled" then
        return type(value) == "boolean"
    elseif field == "keyword" or field == "regular" then
        return type(value) == "string" and #value > 0 and #value <= 128
            and (field == "keyword" or pcall(string.find, "", value))
    end
    return false
end

local function apply(values)
    for field, default in pairs(defaults) do
        config[field] = values[field]
        if config[field] == nil then config[field] = default end
    end
    local rules = {}
    for i, original in ipairs(base) do
        rules[i] = original
        if type(original) == "table" then
            local prefix = i .. "_"
            local target = ruleAt(values[prefix .. "target"]) or original
            local rule = {}
            -- 渠道参数整组复制，避免将旧渠道的凭据混入新渠道
            for key, value in pairs(target) do rule[key] = value end
            rule.keyword, rule.regular = original.keyword, original.regular
            rule.enabled = original.enabled
            if values[prefix .. "enabled"] ~= nil then rule.enabled = values[prefix .. "enabled"] end
            if values[prefix .. "keyword"] then
                rule.keyword, rule.regular = values[prefix .. "keyword"], nil
            elseif values[prefix .. "regular"] then
                rule.keyword, rule.regular = nil, values[prefix .. "regular"]
            end
            rules[i] = rule
        end
    end
    config.FORWARD_RULES = rules
end

function runtime_config.load()
    base = type(config.FORWARD_RULES) == "table" and config.FORWARD_RULES or {}
    edits = {}
    for _, field in pairs(switches) do defaults[field] = config[field] == true end
    local read_ok, raw = pcall(fskv.get, KEY)
    if not read_ok or type(raw) ~= "string" then return end
    local ok, saved = pcall(json.decode, raw)
    if ok and type(saved) == "table" then
        for key, value in pairs(saved) do
            if type(key) == "string" and valid(key, value) then edits[key] = value end
        end
        apply(edits)
    end
end

function runtime_config.prepare(arg)
    local switch, state = arg:match("^(%S+)%s+(%S+)$")
    local key, value
    if switches[switch] and (state == "开" or state == "关") then
        key, value = switches[switch], state == "开"
    else
        local index, field, input = arg:match("^规则%s+(%d+)%s+(%S+)%s+(.+)$")
        local fields = { ["目标"] = "target", ["启用"] = "enabled", ["关键词"] = "keyword", ["模式"] = "regular" }
        local code = fields[field]
        if index and code then
            key = tonumber(index) .. "_" .. code
            value = input
            if code == "target" then value = tonumber(input) end
            if code == "enabled" and (input == "开" or input == "关") then value = input == "开" end
        end
    end
    if arg ~= "恢复" and (not key or not valid(key, value)) then return nil end
    return function()
        local next_edits = {}
        if key then
            for k, v in pairs(edits) do next_edits[k] = v end
            next_edits[key] = value
            if key:match("_keyword$") then next_edits[key:gsub("_keyword$", "_regular")] = nil end
            if key:match("_regular$") then next_edits[key:gsub("_regular$", "_keyword")] = nil end
        end
        local encoded = json.encode(next_edits)
        if type(encoded) ~= "string" or #encoded > 4095 or not fskv.set(KEY, encoded) then return false end
        edits = next_edits
        apply(edits)
        return true
    end
end

function runtime_config.describe()
    local lines = {
        "配置 上线 开/关（过滤上线通知，当前：" .. (config.FILTER_BOOT_NOTIFY and "开" or "关") .. "）",
        "配置 设备 开/关（通知附加设备信息，当前：" .. (config.NOTIFY_APPEND_MORE_INFO and "开" or "关") .. "）",
        "配置 规则 编号 关键词 内容",
        "配置 规则 编号 模式 Lua pattern",
        "配置 规则 编号 目标 目标编号",
        "配置 规则 编号 启用 开/关",
        "配置 恢复（清除全部远程修改）",
    }
    for i, rule in ipairs(base) do
        if type(rule) == "table" then
            local current = config.FORWARD_RULES[i]
            lines[#lines + 1] = i .. "｜目标 " .. tostring(rule.channel)
                .. "｜规则 " .. (current.enabled == false and "关闭" or "启用")
                .. "，使用目标 " .. (edits[i .. "_target"] or i)
        end
    end
    return table.concat(lines, "\n")
end

return runtime_config
