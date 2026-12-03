local notify_queue = require "notify_queue"
local smtp_client = require "smtp_client"
local mobile_service = require "mobile_service"
local log_redact = require "log_redact"
local forward_channels = require "forward_channels"
local TaskManager = require "task_manager"
local tgbot = require "tgbot"
local pushplus_client = require "pushplus_client"

local forward_rules = {}

-- 转发任务序号 (TaskManager 任务名唯一)
local forward_seq = 0

-- 转发规则配置 (统一在 config.lua 的 FORWARD_RULES 段)
local forward_rules = {}

-- 支持的规则渠道 (两套通知体系的命名不同: 规则转发用 dingding, 备用通知用 dingtalk)
local VALID_CHANNELS = {
    wecom = true,
    feishu = true,
    dingding = true,
    custom_post = true,
    email = true,
    qq = true,
    telegram = true,
    pushplus = true,
}

--- 解析并校验当前转发规则
local function refreshForwardRules()
    local raw = type(config.FORWARD_RULES) == "table" and config.FORWARD_RULES or {}
    local valid = {}
    for i, rule in ipairs(raw) do
        if type(rule) ~= "table" then
            log.error("forward_rules", "规则格式错误, 已跳过", "索引", i, type(rule))
        else
            valid[#valid + 1] = rule
            if not VALID_CHANNELS[rule.channel] then
                log.warn("forward_rules", "规则渠道未知", "索引", i, "渠道", tostring(rule.channel))
            end
            if rule.regular ~= nil and type(rule.regular) ~= "string" then
                log.warn("forward_rules", "规则 regular 字段应为字符串", "索引", i)
            end
            if rule.keyword ~= nil and type(rule.keyword) ~= "string" then
                log.warn("forward_rules", "规则 keyword 字段应为字符串", "索引", i)
            end
            if rule.keyword ~= nil and rule.regular ~= nil then
                log.warn("forward_rules", "规则同时配置 keyword 与 regular, 以 regular 为准", "索引", i)
            end
            if rule.keyword == "" or rule.regular == "" then
                log.warn("forward_rules", "规则匹配字段为空, 将匹配所有消息", "索引", i)
            end
            if rule.keyword == nil and rule.regular == nil then
                log.warn("forward_rules", "规则未配置匹配条件, 将匹配所有消息", "索引", i)
            end
            if rule.channel == "custom_post" and type(rule.post_body) ~= "table" then
                log.warn("forward_rules", "custom_post 未配置 post_body, 将使用默认消息体", "索引", i)
            end
        end
    end
    forward_rules = valid
end

refreshForwardRules()


-- 规则匹配条件的日志描述
local function matchDesc(rule)
    if rule.regular then
        return "正则:" .. tostring(rule.regular)
    elseif rule.keyword then
        return "关键词:" .. tostring(rule.keyword)
    else
        return "无匹配条件(匹配所有)"
    end
end

-- 初始化转发规则
local function initForwardRules()
    log.info("forward_rules", "初始化转发规则", "规则数量", #forward_rules)

    -- 打印所有规则用于调试
    for i, rule in ipairs(forward_rules) do
        log.info("forward_rules", "规则" .. i, "渠道", rule.channel, matchDesc(rule), "webhook", rule.webhook and "已配置" or "未配置")
    end

    return true
end

-- 匹配函数
-- keyword: 关键词部分匹配，不区分大小写
-- regular: Lua正则模式匹配，区分大小写
local function matchRule(content, rule)
    if not content then
        return false
    end

    local pattern = rule.regular or rule.keyword

    if not pattern then
        log.warn("forward_rules", "规则未配置keyword或regular，将匹配所有消息")
        return true
    end

    if rule.regular then
        -- 正则模式匹配 (区分大小写); "all" 只对 keyword 有特殊含义
        if type(pattern) ~= "string" then
            log.error("forward_rules", "正则规则内容不是字符串", tostring(pattern))
            return false
        end
        local ok, result = pcall(string.find, content, pattern)
        if not ok then
            log.error("forward_rules", "正则模式语法错误", pattern, result)
            return false
        end
        return result ~= nil
    else
        -- 关键词部分匹配，不区分大小写
        if type(pattern) ~= "string" then
            log.error("forward_rules", "关键词规则内容不是字符串", tostring(pattern))
            return false
        end
        -- keyword 大小写不敏感, "ALL" 也应等价于 "all"
        if string.lower(pattern) == "all" then
            return true
        end
        -- keyword 是字面关键词, 不是 Lua pattern: 必须用 plain 模式,
        -- 否则 "100%" / "a+b" 等关键词会被当成模式, 轻则误匹配, 重则 error
        return string.find(string.lower(content), string.lower(pattern), 1, true) ~= nil
    end
end

-- 根据渠道发送消息
local function sendByChannel(msg, channel, rule)
    if not msg or msg == "" then
        log.error("forward_rules", "消息内容为空")
        return false
    end

    log.info("forward_rules", "根据渠道发送消息", "渠道", channel, "消息", log_redact.sms(msg))

    local success = false

    if channel == "wecom" then
        success = forward_channels.wecom(msg, rule.webhook)
    elseif channel == "feishu" then
        success = forward_channels.feishu(msg, rule.webhook, rule.secret)
    elseif channel == "dingding" then
        success = forward_channels.dingding(msg, rule.webhook, rule.secret)
    elseif channel == "custom_post" then
        success = forward_channels.customPost(msg, rule.webhook, rule.content_type, rule.post_body)
    elseif channel == "email" then
        success = smtp_client.send(rule, msg)
    elseif channel == "telegram" then
        success = tgbot.send(rule.chat_id, msg)
    elseif channel == "pushplus" then
        success = pushplus_client.send(msg, rule.token, rule.title, rule.topic) == 200
    elseif channel == "qq" then
        -- qqbot 顶层 require 了本模块, 存在循环依赖, 这里在运行期惰性加载
        local qqbot = qqbot
        if not qqbot then
            local ok, mod = pcall(require, "qqbot")
            if ok then
                qqbot = mod
            end
        end
        if qqbot and qqbot.pushToUser then
            if rule.group_openid and rule.group_openid ~= "" then
                success = qqbot.pushToGroup(rule.group_openid, msg)
            elseif rule.openid and rule.openid ~= "" then
                success = qqbot.pushToUser(rule.openid, msg)
            else
                log.error("forward_rules", "qq 渠道缺少 openid 或 group_openid 字段")
                success = false
            end
        else
            log.error("forward_rules", "Qbot 模块未加载 (qqbot)")
            success = false
        end
    else
        log.error("forward_rules", "不支持的转发渠道", channel)
        return false
    end

    return success
end

-- 匹配所有规则并记录日志, 返回命中的规则表
local function matchRules(msg)
    local matched_rules = {}
    for i, rule in ipairs(forward_rules) do
        if rule.enabled ~= false and matchRule(msg, rule) then
            table.insert(matched_rules, rule)
            log.info("forward_rules", "匹配到规则", "索引", i, "渠道", rule.channel, matchDesc(rule))
        end
    end
    return matched_rules
end

-- 对命中的规则逐个异步转发 (1 秒限速)
-- 注意: 必须用 sysplus.taskInitEx 创建的协程 (TaskManager.create),
-- libnet(SMTP 渠道) 的 waitMsg 在普通 sys.taskInit 协程里会报 "taskInitEx启动的task才能使用waitMsg"
local function dispatchRules(content, matched_rules)
    forward_seq = forward_seq + 1
    TaskManager.create("forward_" .. forward_seq, function()
        local success_count = 0
        for i, rule in ipairs(matched_rules) do
            log.info("forward_rules", "执行转发规则", i .. "/" .. #matched_rules, "渠道", rule.channel)

            -- 单条规则异常不能中断整个任务, 否则后续规则和备用通知兜底都会被跳过
            local call_ok, sent = pcall(sendByChannel, content, rule.channel, rule)
            if not call_ok then
                log.error("forward_rules", "转发渠道异常", "渠道", rule.channel, sent)
            elseif sent then
                success_count = success_count + 1
                log.info("forward_rules", "转发成功", "渠道", rule.channel)
            else
                log.error("forward_rules", "转发失败", "渠道", rule.channel)
            end

            -- 避免请求过于频繁
            if i < #matched_rules then
                sys.wait(1000)
            end
        end
        log.info("forward_rules", "转发完成", "成功", success_count, "总计", #matched_rules)

        -- 所有命中规则均失败时进入备用通知队列
        -- 未配置备用渠道时只记录日志, 避免无意义重试与误触发飞行模式
        if success_count == 0 and #matched_rules > 0 then
            if notify_queue.hasChannel and notify_queue.hasChannel() then
                log.warn("forward_rules", "全部转发渠道失败, 转入备用通知队列")
                notify_queue.add(content)
            else
                log.error("forward_rules", "全部转发渠道失败, 且未配置备用通知渠道")
            end
        end
    end)
end

--- 通用消息转发函数（异步版本）
-- @param msg 消息内容
-- @param msg_type 消息类型 (可选)
function forward_rules.forwardMessage(msg, msg_type)
    if type(msg) ~= "string" or msg == "" then
        log.warn("forward_rules", "消息内容为空，跳过转发")
        return false
    end

    -- 上线通知过滤: 与备用通知队列保持同一语义 (转发规则匹配 "all" 时也应生效)
    if config.FILTER_BOOT_NOTIFY and msg:find("#BOOT_", 1, true) then
        log.info("forward_rules", "过滤上线通知", "消息", log_redact.sms(msg))
        return false
    end

    if not forward_rules or #forward_rules == 0 then
        log.warn("forward_rules", "没有配置转发规则，跳过转发")
        return false
    end

    log.info("forward_rules", "开始转发消息", "类型", msg_type or "未知", "内容", log_redact.sms(msg))

    local matched_rules = matchRules(msg)
    if #matched_rules == 0 then
        log.warn("forward_rules", "没有匹配到任何转发规则")
        return false
    end

    log.info("forward_rules", "匹配到规则数量", #matched_rules)
    dispatchRules(msg, matched_rules)
    return true  -- 表示任务已启动
end

--- 主要的转发函数
-- @param msg 消息内容
-- @param sender_number 发件人号码
-- @param time 接收时间
function forward_rules.forwardSms(msg, sender_number, time)
    if type(msg) ~= "string" or msg == "" then
        log.warn("forward_rules", "短信内容为空，跳过转发")
        return false
    end
    sender_number = tostring(sender_number or "")
    time = tostring(time or "")

    if not forward_rules or #forward_rules == 0 then
        log.warn("forward_rules", "没有配置转发规则，使用默认转发")
        local queued = notify_queue.add({ msg, "", "发件号码: " .. sender_number, "发件时间: " .. time, "#SMS" })
        if not queued then
            log.error("forward_rules", "无转发规则且未配置备用通知渠道, 短信未转发")
        end
        return queued
    end

    log.info("forward_rules", "开始转发短信", "发件人", log_redact.maskNumber(sender_number), "内容", log_redact.sms(msg), "时间", time)

    local full_msg = { msg, "", "发件号码: " .. sender_number, "发件时间: " .. time, "#SMS" }
    local content = table.concat(full_msg, "\n")

    -- 添加设备信息（如果配置启用）
    if config.NOTIFY_APPEND_MORE_INFO and not string.find(msg, "开机时长:") then
        content = content .. mobile_service.appendDeviceInfo()
    end

    local matched_rules = matchRules(msg)
    if #matched_rules == 0 then
        log.warn("forward_rules", "没有匹配到任何转发规则")
        return false
    end

    log.info("forward_rules", "匹配到规则数量", #matched_rules)
    dispatchRules(content, matched_rules)
    return true
end

--- 重新加载转发规则
function forward_rules.reloadRules()
    log.info("forward_rules", "重新加载转发规则")
    refreshForwardRules()
    return initForwardRules()
end

--- 获取当前转发规则
function forward_rules.getRules()
    return forward_rules
end

--- 初始化转发模块
function forward_rules.init()
    log.info("forward_rules", "初始化转发模块")
    return initForwardRules()
end

return forward_rules
