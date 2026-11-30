-- Qbot 网络/时间辅助 (URL 白名单校验、夜间省流窗口)
-- 从 util_qqbot 拆出, 纯函数, 可独立测试.

local util_qqbot_net = {}

-- REST 接口允许访问的域名白名单
local REST_HOSTS = {
    ["api.bot.qq.com"] = true,     -- 换取 access token
    ["api.sgroup.qq.com"] = true,  -- 网关地址与被动回复接口
}

--- 夜间省流窗口: 返回距窗口结束的毫秒数, 不在窗口内(或未启用/时间未同步)返回 0
-- 窗口支持跨零点 (如 23:30 ~ 07:00); 窗口内 wss 休眠, 短信转发仍走 REST 不受影响
local night_config_warned = false
function util_qqbot_net.nightWindowRemaining()
    if not config.QQBOT_NIGHT_SAVE then
        return 0
    end
    -- 时间未同步时 os.date 不可信, 跳过夜间策略保持在线
    if os.time() < 1714500000 then
        return 0
    end
    local sh, sm = tostring(config.QQBOT_NIGHT_START or "23:30"):match("^(%d%d?):(%d%d?)$")
    local eh, em = tostring(config.QQBOT_NIGHT_END or "07:00"):match("^(%d%d?):(%d%d?)$")
    if not sh or not eh then
        if not night_config_warned then
            night_config_warned = true
            log.warn("util_qqbot_net", "夜间省流配置格式错误, 应为 \"HH:MM\"", config.QQBOT_NIGHT_START, config.QQBOT_NIGHT_END)
        end
        return 0
    end
    local t = os.date("*t")
    local now_min = t.hour * 60 + t.min
    local start_min = tonumber(sh) * 60 + tonumber(sm)
    local end_min = tonumber(eh) * 60 + tonumber(em)
    if start_min == end_min then
        return 0
    end
    local in_window
    if start_min < end_min then
        in_window = now_min >= start_min and now_min < end_min
    else
        in_window = now_min >= start_min or now_min < end_min  -- 跨零点
    end
    if not in_window then
        return 0
    end
    local remain_min
    if start_min < end_min then
        remain_min = end_min - now_min
    elseif now_min >= start_min then
        remain_min = 24 * 60 - now_min + end_min
    else
        remain_min = end_min - now_min
    end
    return remain_min * 60000 + 60000  -- 多等 1 分钟兜底, 避免边界抖动
end

--- 校验 QQ openid/group_openid: 仅字母/数字/下划线/连字符, 长度 1~128
-- 所有拼接到 REST 路径的 openid 必须先经过此校验, 防止路径注入
function util_qqbot_net.isValidOpenid(s)
    return type(s) == "string" and #s > 0 and #s <= 128 and s:match("^[%w%-_]+$") ~= nil
end

--- 校验外发 REST URL: 仅 HTTPS 且 host 必须在白名单内 (拒绝 localhost/环回/私网/保留地址等一切非白名单目标)
function util_qqbot_net.checkRestUrl(url)
    if type(url) ~= "string" then
        return false
    end
    local scheme, host = url:match("^(https)://([^/^?#]+)")
    if not scheme or not host then
        return false
    end
    host = host:lower()
    if host:find("@") or host:find(":") then
        return false    -- 拒绝 userinfo 和显式端口/IPv6 字面量
    end
    return REST_HOSTS[host] == true
end

--- 校验服务端下发的 wss 网关地址: 仅 WSS + *.qq.com 域名, 拒绝 IP 字面量(含环回/私网/保留地址)
function util_qqbot_net.checkGatewayUrl(url)
    if type(url) ~= "string" then
        return false
    end
    local scheme, host = url:match("^(wss)://([^/^?#]+)")
    if not scheme or not host then
        return false
    end
    host = host:lower()
    if host:find("@") or host:find(":") then
        return false
    end
    if host:match("^%d+%.%d+%.%d+%.%d+$") then
        return false    -- 拒绝 IP 直连
    end
    return host:match("%.qq%.com$") ~= nil
end

return util_qqbot_net
