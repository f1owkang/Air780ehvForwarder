-- 最近短信环形缓存 (fskv 持久化, 断电不丢失)
-- 供 Qbot 等交互通道查询最近收到的短信

local util_text = require "util_text"
local util_log = require "util_log"

local util_sms_store = {}

local MAX_COUNT = 20            -- 环形容量(条)
local MAX_CONTENT_BYTES = 300   -- 单条内容截断长度(字节)

--- fskv 数值读取 (键缺失/类型异常时返回默认值; LuatOS 的 tonumber(nil) 会直接抛错, 必须先判型)
local function kvNumber(key, default)
    local v = fskv.get(key)
    if type(v) == "number" then
        return v
    end
    if type(v) == "string" then
        return tonumber(v) or default
    end
    return default
end

--- 保存一条最近短信
-- @param sender 发件号码
-- @param content 短信内容
-- @param time 接收时间文本
function util_sms_store.save(sender, content, time)
    if type(content) ~= "string" or content == "" then
        return
    end

    -- 缓存失败绝不能影响短信转发主流程
    local ok, err = pcall(function()
        local idx = kvNumber("sms_recent_idx", 0)
        local total = kvNumber("sms_recent_total", 0)

        idx = idx % MAX_COUNT + 1
        if total < MAX_COUNT then
            total = total + 1
        end

        fskv.set("sms_recent_idx", idx)
        fskv.set("sms_recent_total", total)
        fskv.set("sms_recent_" .. idx, json.encode({
            sender = tostring(sender or ""),
            content = util_text.utf8Sub(content, MAX_CONTENT_BYTES),
            time = tostring(time or ""),
        }))
        log.debug("util_sms_store", "缓存短信", idx .. "/" .. total,
            util_log.maskNumber(tostring(sender or "")))
    end)
    if not ok then
        log.error("util_sms_store", "缓存短信失败(不影响转发)", err)
    end
end

--- 取最近 n 条短信 (新→旧)
-- @return table 数组, 元素为 {sender, content, time}
function util_sms_store.recent(n)
    if type(n) ~= "number" then
        n = tonumber(n) or 5
    end
    n = math.min(math.max(n, 1), MAX_COUNT)

    local idx = kvNumber("sms_recent_idx", 0)
    local total = kvNumber("sms_recent_total", 0)

    local list = {}
    for i = 0, math.min(n, total) - 1 do
        -- 环形下标兼容 fskv 中可能存在的损坏/越界值, 避免 while 长时间循环
        local pos = ((idx - i - 1) % MAX_COUNT) + 1
        local raw = fskv.get("sms_recent_" .. pos)
        if type(raw) == "string" and raw ~= "" then
            local ok, item = pcall(json.decode, raw)
            if ok and type(item) == "table" then
                table.insert(list, item)
            end
        end
    end
    return list
end

--- 已缓存条数
function util_sms_store.count()
    return kvNumber("sms_recent_total", 0)
end

--- 最近 n 条短信的文本格式 (直接用于聊天回复)
-- markdown 开关关闭时返回纯文本, 避免客户端显示字面量 "**"
local function mdBold(s)
    return config.QQBOT_MARKDOWN and ("**" .. s .. "**") or s
end

function util_sms_store.recentText(n)
    local list = util_sms_store.recent(n)
    if #list == 0 then
        return mdBold("最近短信") .. "（0 条）\n\n暂无短信记录"
    end
    local parts = { mdBold("最近短信") .. string.format("（%d 条）", #list) }
    for i, item in ipairs(list) do
        table.insert(parts, string.format("%s　%s　来自 %s\n%s",
            mdBold(tostring(i)), item.time or "", item.sender or "", item.content or ""))
    end
    return table.concat(parts, "\n\n")
end

return util_sms_store
