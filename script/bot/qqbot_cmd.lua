-- Qbot 指令系统: 表驱动指令、帮助菜单生成、指令分发
-- 连接状态由 setStateProvider 提供。

local sms_store = require "sms_store"
local forward_rules = require "forward_rules"
local mobile_service = require "mobile_service"
local qqbot_text = require "qqbot_text"
local qqbot_view = require "qqbot_view"
local runtime_config = require "runtime_config"

local mdBold = qqbot_text.mdBold
local strWidth = qqbot_text.strWidth
local padWidth = qqbot_text.padWidth
local utf8Sub = qqbot_text.utf8Sub
local normalizeInput = qqbot_text.normalizeInput

local qqbot_cmd = {}

-- openid -> { action, expire } 危险指令二次确认 (mcu.ticks 毫秒)
local pending_confirm = {}

--- 清理已过期的二次确认记录, 避免长期运行后按 openid 累积
local function cleanupPending(now)
    for openid, p in pairs(pending_confirm) do
        if type(p) ~= "table" or type(p.expire) ~= "number" or p.expire < now then
            pending_confirm[openid] = nil
        end
    end
end

-- 当前 Qbot 连接状态由 qqbot 注入 (默认 OFFLINE)
local state_provider = function() return "OFFLINE" end

--- 注入连接状态提供者 (qqbot 在状态变量定义后调用)
function qqbot_cmd.setStateProvider(fn)
    if type(fn) == "function" then
        state_provider = fn
    end
end

local function buildStatus()
    return qqbot_view.buildStatus(state_provider())
end

local buildRulesList = qqbot_view.buildRulesList

local function cmdRecentSms(arg)
    local n = tonumber(arg) or 5
    return sms_store.recentText(n)
end

local function cmdSendSms(arg)
    local num, text = arg:match("^([%+]?%d%d%d%d%d%d?%d?%d?%d?%d?%d?%d?%d?%d?%d?%d?)%s+(.+)$")
    if not num or not text then
        return "用法：发短信 号码 内容\n示例：发短信 13800138000 你好"
    end
    local ok = sms.send(num, text)
    log.info("qqbot_cmd", "指令发短信", num, ok)
    return (ok and "✅ 已提交发送：" or "❌ 发送失败：") .. num
end

local function cmdTest()
    local ok = forward_rules.forwardMessage("#QQBOT_TEST", "QQBOT")
    if ok then
        return "✅ 已触发测试转发（经转发规则发送）"
    end
    return "❌ 测试转发未发出：没有匹配到转发规则或已配置过滤"
end

local function cmdReload()
    forward_rules.reloadRules()
    return "✅ 已重新加载转发规则，当前 " .. #(forward_rules.getRules() or {}) .. " 条"
end

local function cmdTraffic()
    local ok = mobile_service.queryTraffic()
    if ok then
        return "已向运营商发送流量查询短信，回复将以短信到达并按规则转发"
    end
    return "❌ 未发送流量查询短信：未识别运营商或短信提交失败"
end

local function cmdFlymode()
    log.warn("qqbot_cmd", "指令触发飞行模式自愈")
    local ok = mobile_service.flymodeCycle()
    return (ok and "✅ 飞行模式已执行，网络已恢复" or "⚠️ 飞行模式已执行，网络暂未就绪")
        .. "\n网络状态：" .. mobile_service.status() .. "\nQbot 通道将自动重连"
end

--- 构建按钮键盘: entries 为字符串或 { label, style } (style: 0=灰色线框, 1=蓝色线框), 每行最多 4 个
-- 使用回调按钮(action type=1): 点击触发 INTERACTION_CREATE 直达后台, 不在会话里留下指令文本;
-- permission type=2 所有人可点: type=0 指定用户在部分客户端会误报"无权限操作",
-- 真正的权限由指令层 openid 白名单把关
local function buildKeyboard(openid, entries)
    if not openid then
        return nil
    end
    local rows, row = {}, {}
    for i, e in ipairs(entries) do
        local label, style = e, 1
        if type(e) == "table" then
            label, style = e[1], e[2] or 1
        end
        row[#row + 1] = {
            id = tostring(i),
            render_data = { label = label, visited_label = label .. " ✓", style = style },
            action = {
                type = 1,
                permission = { type = 2 },
                data = label,
                -- 低版本客户端不支持回调按钮时的提示文案 (官方必填字段)
                unsupport_tips = label,
            },
        }
        if #row >= 4 then
            rows[#rows + 1] = { buttons = row }
            row = {}
        end
    end
    if #row > 0 then
        rows[#rows + 1] = { buttons = row }
    end
    return { rows = rows }
end

local function cmdReboot(arg, ctx)
    if not ctx or not ctx.openid then
        return "无法确认操作者身份"
    end
    local now = mcu.ticks()
    cleanupPending(now)
    pending_confirm[ctx.openid] = { action = "reboot", expire = now + 60000 }
    local text = table.concat({
        "⚠️ " .. mdBold("确认重启设备"),
        "",
        "重启将清理全部任务并断开连接，约 1 分钟后自动恢复。",
        "",
        "- " .. mdBold("确认") .. "　60 秒内重启设备",
        "- " .. mdBold("取消") .. "　放弃本次操作",
    }, "\n")
    if config.QQBOT_BUTTONS then
        return { text = text, keyboard = buildKeyboard(ctx.openid, { "确认", { "取消", 0 } }) }
    end
    return text
end

local function cmdConfirm(arg, ctx)
    if not ctx or not ctx.openid then
        return "无法确认操作者身份"
    end
    local p = pending_confirm[ctx.openid]
    if p and p.action == "config" and not ctx.private then
        return "请在私聊中确认配置修改"
    end
    pending_confirm[ctx.openid] = nil
    if not p or mcu.ticks() > p.expire then
        return "没有待确认的操作"
    end
    if p.action == "config" then
        if not p.apply() then return "配置保存失败，当前设置未修改" end
        forward_rules.reloadRules()
        return "配置已保存并生效"
    elseif p.action == "reboot" then
        -- 先回复再重启: 3 秒后请求 main.lua 的统一重启协程完成清理与复位
        -- (定时器回调里严禁 sys.wait, 只发事件)
        sys.timerStart(function()
            log.warn("qqbot_cmd", "指令触发重启")
            sys.publish("DEVICE_RESTART")
        end, 3000)
        return "✅ 已确认，设备 3 秒后重启…"
    end
    return "未知操作"
end

local function cmdConfig(arg, ctx)
    if not ctx.private or not ctx.openid then return "请在私聊中管理配置" end
    if arg == "" then return runtime_config.describe() end
    local apply = runtime_config.prepare(arg)
    if not apply then return "配置参数无效，发送「配置」查看用法和编号" end
    local now = mcu.ticks()
    cleanupPending(now)
    pending_confirm[ctx.openid] = { action = "config", apply = apply, expire = now + 60000 }
    return "待确认：配置 " .. arg .. "\n请在 60 秒内发送「确认」，或发送「取消」。"
end

local function cmdCancel(arg, ctx)
    if not ctx or not ctx.openid then
        return "无法确认操作者身份"
    end
    local p = pending_confirm[ctx.openid]
    pending_confirm[ctx.openid] = nil
    if p then
        return "已取消"
    end
    return "没有待确认的操作"
end

local buildHelp                 -- 前向声明, 由 COMMANDS 自动生成

-- 指令表: keys 为触发词(小写), group 决定帮助菜单分组, hidden 不出现在帮助中
-- menu 为帮助菜单显示名(默认取首个触发词), menu=false 表示只触发不上菜单
local COMMANDS = {
    { group = "查询", keys = { "帮助", "help", "?" }, menu = false, desc = "显示本帮助", fn = function(arg, ctx)
        local text = buildHelp()
        if config.QQBOT_BUTTONS then
            return {
                text = text,
                keyboard = buildKeyboard(ctx and ctx.openid, {
                    "状态", "规则", "流量", "短信",
                    { "测试", 1 }, { "重载规则", 0 }, { "飞行模式", 0 }, { "重启", 0 },
                }),
            }
        end
        return text
    end },
    { group = "查询", keys = { "状态", "status" }, desc = "信号/网络/定位/设备一屏全览", fn = function() return buildStatus() end },
    { group = "查询", keys = { "规则", "rules" }, desc = "转发规则列表（目标打码）", fn = buildRulesList },
    { group = "查询", keys = { "流量", "查流量", "traffic" }, desc = "发短信向运营商查流量", fn = cmdTraffic },
    { group = "短信", keys = { "短信", "sms" }, menu = "短信 [N]", desc = "最近 N 条（默认 5）", fn = cmdRecentSms },
    { group = "短信", keys = { "发短信" }, desc = "设备代发：发短信 号码 内容", fn = cmdSendSms },
    { group = "短信", keys = { "测试", "test" }, desc = "触发一次测试转发", fn = cmdTest },
    { group = "控制", keys = { "重载规则", "reload" }, desc = "重新加载转发配置", fn = cmdReload },
    { group = "控制", keys = { "配置" }, desc = "私聊查看和修改通知及转发配置", fn = cmdConfig },
    { group = "控制", keys = { "飞行模式", "flymode" }, desc = "开关一次（网络自愈）", fn = cmdFlymode },
    { group = "控制", keys = { "重启", "reboot" }, desc = "需二次确认，可取消", fn = cmdReboot },
    { keys = { "确认", "confirm" }, desc = "", hidden = true, fn = cmdConfirm },
    { keys = { "取消", "cancel" }, desc = "", hidden = true, fn = cmdCancel },
}

-- 触发词 -> 指令项 的索引
local cmd_map = {}
for _, c in ipairs(COMMANDS) do
    for _, k in ipairs(c.keys) do
        cmd_map[k:lower()] = c
    end
end

-- 帮助菜单分组顺序 (与原生菜单/按钮键盘一致: 查询在上, 控制在下)
local MENU_GROUPS = { "查询", "短信", "控制" }

buildHelp = function()
    -- 从 COMMANDS 自动生成, 指令表即唯一数据源, 避免菜单与实现漂移
    local groups = {}
    for _, name in ipairs(MENU_GROUPS) do
        groups[name] = {}
    end
    local name_width = 0
    for _, c in ipairs(COMMANDS) do
        if not c.hidden and c.menu ~= false and c.group and c.desc and c.desc ~= "" then
            local label = (type(c.menu) == "string" and c.menu) or c.keys[1]
            table.insert(groups[c.group], { label, c.desc })
            name_width = math.max(name_width, strWidth(label))
        end
    end
    local lines = { mdBold("指令菜单") }
    for _, gname in ipairs(MENU_GROUPS) do
        local items = groups[gname]
        if #items > 0 then
            lines[#lines + 1] = ""
            lines[#lines + 1] = mdBold(gname)
            lines[#lines + 1] = ""  -- 列表前必须空行, 否则 QQ 客户端不渲染列表
            for _, it in ipairs(items) do
                lines[#lines + 1] = "- " .. padWidth(it[1], name_width) .. "　" .. it[2]
            end
        end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "> / 前缀 · @机器人 打开菜单 · 危险操作需二次确认"
    return table.concat(lines, "\n")
end

--- 指令入口: 归一化后查表分发, 返回回复文本 (异常与未知指令均返回提示)
function qqbot_cmd.handleCommand(raw, ctx)
    local s = normalizeInput(raw)
    if s == "" then
        return buildHelp()
    end

    local cmd, arg = s:match("^(%S+)%s*(.-)$")
    cmd = cmd:lower()

    local entry = cmd_map[cmd]
    if not entry then
        -- 支持指令与参数连写, 如 "短信10" / "sms10"
        local base, num = cmd:match("^(%D+)(%d+)$")
        if base then
            entry = cmd_map[base]
            if entry then
                arg = (arg ~= "" and (num .. " " .. arg)) or num
            end
        end
    end
    if entry then
        local ok, reply = pcall(entry.fn, arg, ctx or {})
        if ok then
            -- 指令可返回字符串, 或 { text, keyboard } 结构 (附按钮)
            if type(reply) == "table" then
                reply.text = utf8Sub(reply.text or "指令执行完毕", 1500)
                return reply
            end
            return utf8Sub(reply or "指令执行完毕", 1500)
        end
        log.error("qqbot_cmd", "指令执行异常", cmd, reply)
        return "❌ 指令执行出错：" .. tostring(reply)
    end

    -- 未知指令: 基于前缀给出建议 (输入是某触发词的前缀, 或触发词是输入的前缀)
    local suggest = {}
    for k in pairs(cmd_map) do
        if #k > 1 and #cmd > 0 and (k:sub(1, #cmd) == cmd or cmd:sub(1, #k) == k) then
            suggest[#suggest + 1] = k
        end
    end
    local head = "未知指令：" .. cmd
    if #suggest > 0 then
        table.sort(suggest)
        if #suggest > 4 then
            for i = #suggest, 5, -1 do suggest[i] = nil end
        end
        head = head .. "\n你是想找：" .. table.concat(suggest, " / ") .. " ？"
    end
    return head .. "\n\n" .. buildHelp()
end

return qqbot_cmd
