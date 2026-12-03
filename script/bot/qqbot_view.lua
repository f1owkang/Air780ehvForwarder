-- Qbot 消息视图构造 (状态卡片/规则列表/欢迎文案)

local mobile_service = require "mobile_service"
local cell_location = require "cell_location"
local forward_rules = require "forward_rules"
local sms_store = require "sms_store"
local qqbot_text = require "qqbot_text"
local http_client = require "http_client"

local mdBold = qqbot_text.mdBold
local mdCode = qqbot_text.mdCode
local mdLink = qqbot_text.mdLink
local maskNumber = qqbot_text.maskNumber

local qqbot_view = {}

--- 综合状态卡片: 合并原 信号/设备/定位/时间 指令, 一屏全览 (加粗标签排版, 不用装饰 emoji)
-- @param state 当前 Qbot 连接状态文本
function qqbot_view.buildStatus(state)
    local lines = { mdBold("设备状态"), "" }

    -- 信号
    local rsrp, csq = mobile.rsrp(), mobile.csq()
    if rsrp and rsrp ~= 0 then
        local grade = (rsrp >= -80 and "优") or (rsrp >= -90 and "良") or (rsrp >= -100 and "一般") or "差"
        local sig = mdBold("信号") .. "　" .. rsrp .. " dBm（" .. grade .. "）"
        if csq and csq >= 0 and csq <= 31 then
            sig = sig .. " · CSQ " .. csq
        end
        -- RSRQ/SNR 补充网络质量细节 (固件不支持时跳过, 不阻断整个状态卡片)
        local ok_q, rsrq = pcall(mobile.rsrq)
        if ok_q and type(rsrq) == "number" and rsrq ~= 0 then
            sig = sig .. " · RSRQ " .. string.format("%.1f", rsrq) .. " dB"
        end
        local ok_s, snr = pcall(mobile.snr)
        if ok_s and type(snr) == "number" and snr ~= 0 then
            sig = sig .. " · SNR " .. string.format("%.1f", snr) .. " dB"
        end
        lines[#lines + 1] = sig
    else
        lines[#lines + 1] = mdBold("信号") .. "　获取失败"
    end

    -- 供电电压 (低电时状态卡片可见, 配合 main.lua 的周期告警)
    local volt = mobile_service.getVoltage()
    if volt then
        local volt_text = string.format("%.2f V", volt / 1000)
        if volt < (config.BAT_LOW_MV or 3500) then
            volt_text = volt_text .. "（偏低）"
        end
        lines[#lines + 1] = mdBold("电源") .. "　" .. volt_text
    end

    -- 网络
    local oper = mobile_service.getOper(true)
    lines[#lines + 1] = mdBold("网络") .. "　" .. mobile_service.status() .. " · " .. (oper ~= "" and oper or "未知运营商")

    -- 时间与开机时长
    local synced = os.time() > 1714500000
    local sec = math.floor(mcu.ticks() / 1000)
    lines[#lines + 1] = mdBold("时间") .. "　" .. os.date("%Y-%m-%d %H:%M:%S") .. (synced and "（已同步）" or "（未同步）")
        .. " · 开机 " .. string.format("%02d:%02d:%02d", math.floor(sec / 3600), math.floor((sec % 3600) / 60), sec % 60)

    -- 定位 (后台周期刷新的缓存)
    local _, _, map_link = cell_location.get()
    lines[#lines + 1] = mdBold("定位") .. "　" .. (map_link ~= "" and mdLink("查看地图", map_link) or "暂无（开机定位可能尚未完成）")

    -- 设备标识 (打码展示)
    local ids = mobile_service.getDeviceIdentifiers()
    local imei = type(ids.imei) == "string" and (ids.imei:sub(1, 6) .. "***") or "未知"
    local number = mobile_service.getLocalNumber(2)
    if not number or number == "" then
        local fallback = config.FALLBACK_LOCAL_NUMBER
        number = (type(fallback) == "string" and fallback ~= "") and fallback or nil
    end
    lines[#lines + 1] = mdBold("设备") .. "　IMEI " .. imei .. " · 本机 " .. (number and maskNumber(number) or "未知")

    -- 运行概况
    lines[#lines + 1] = mdBold("运行") .. "　内存 " .. string.format("%.1f", collectgarbage("count")) .. " KB"
        .. " · 规则 " .. #(forward_rules.getRules() or {}) .. " 条 · 短信缓存 " .. sms_store.count() .. " 条"
    lines[#lines + 1] = mdBold("Qbot") .. "　" .. state

    return table.concat(lines, "\n")
end

--- 转发规则列表 (目标地址/标识打码), 与状态卡片同款加粗标签排版
function qqbot_view.buildRulesList()
    local rules = forward_rules.getRules() or {}
    if #rules == 0 then
        return table.concat({
            mdBold("转发规则") .. "（0 条）",
            "",
            "未配置，请编辑 config.lua 第 4 节 FORWARD_RULES",
        }, "\n")
    end
    local lines = { mdBold("转发规则") .. "（" .. #rules .. " 条）", "" }
    for i, r in ipairs(rules) do
        local match_desc = r.regular and ("正则：" .. tostring(r.regular))
            or (r.keyword and ("关键词：" .. tostring(r.keyword)) or "全部短信")
        local target = ""
        if type(r.webhook) == "string" then
            target = http_client.maskUrl(r.webhook)
        elseif type(r.openid) == "string" then
            target = "QQ " .. r.openid:sub(1, 6) .. "***"
        elseif type(r.group_openid) == "string" then
            target = "QQ群 " .. r.group_openid:sub(1, 6) .. "***"
        elseif r.email_to then
            target = "邮件 " .. tostring(r.email_to)
        else
            target = tostring(r.channel or "?")
        end
        lines[#lines + 1] = "- " .. mdBold(tostring(i)) .. "　" .. match_desc .. " → " .. target
    end
    return table.concat(lines, "\n")
end

--- 欢迎引导文案 (含 openid 与配置方法), 与指令菜单同款加粗标签排版
function qqbot_view.buildWelcomeText(openid)
    return table.concat({
        mdBold("欢迎使用 Air780EHV 短信转发器"),
        "",
        "- " .. mdBold("你的 openid") .. "　" .. mdCode(openid),
        "- " .. mdBold("配置方法") .. "　编辑 script/config.lua 的 QQBOT_ALLOW，填入该 openid",
        "- " .. mdBold("生效方式") .. "　重新烧录后发送「帮助」查看指令菜单",
    }, "\n")
end

return qqbot_view
