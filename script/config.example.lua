-- ============================================================
-- 项目配置文件 —— 所有需要修改的配置全部集中在本文件
--
--   第 1 节: 系统与网络
--   第 2 节: Qbot
--   第 3 节: 短信控制安全
--   第 4 节: 转发规则 (FORWARD_RULES)
--   第 5 节: 备用通知
--
--   各渠道完整配置示例见 README.md "转发渠道" 一节
-- ============================================================
return {

    -- ==================== 1. 系统与网络 ====================

    -- 角色类型, 用于区分主从机, 仅当使用串口转发时才需要配置
    -- MASTER: 主机, 可主动联网; SLAVE: 从机, 不可主动联网, 通过串口发送数据
    -- 配置值会统一转大写 (slave 等价于 SLAVE)
    ROLE = "MASTER",

    -- 日志级别: DEBUG / INFO / WARN / ERROR
    -- DEBUG 会输出网络请求等详细日志, 长期运行建议 INFO; 非法值回退 DEBUG
    LOG_LEVEL = "DEBUG",

    -- 电源键引脚 (GPIO 编号)
    -- nil = 按平台自动匹配; false = 显式关闭电源键快捷功能
    -- 仅适用于把 PWRKEY 映射为普通 GPIO 的平台
    -- 注意: Air780EHV 的 PWRKEY 是专用开机键, 不能作为 GPIO 读取, 电源键快捷键功能不可用
    POWERKEY_PIN = nil,

    -- 网络状态 LED 引脚 (GPIO 编号), false = 关闭
    -- Air780EHV 开发板默认 GPIO27; 自定义硬件请按实际原理图修改
    -- 非数字/非 false 的值会按未配置处理 (使用默认 GPIO27)
    NETLED_PIN = 27,

    -- 设备自动重启配置
    RESTART_ENABLED = true,                    -- 是否启用自动重启
    RESTART_INTERVAL = 72 * 60 * 60 * 1000,    -- 重启间隔，72小时

    -- 定时查询流量间隔, 单位毫秒, 设置为 0 关闭
    QUERY_TRAFFIC_INTERVAL = 0,

    -- 定时基站定位间隔, 单位毫秒, 设置为 0 关闭周期定位
    -- 注意: 开机联网后总会自动定位一次, 坐标用于开机通知与「状态」指令
    LOCATION_INTERVAL = 0,

    -- 基站小区信息刷新间隔, 单位毫秒 (走网络信令, 过频会增加流量计数与耗电)
    CELLINFO_INTERVAL = 300000,                -- 默认 5 分钟; 低于 1 分钟回退默认值

    -- 定时开关飞行模式间隔, 单位毫秒, 设置为 0 关闭
    FLYMODE_INTERVAL = 1000 * 60 * 60 * 12,

    -- 定时同步时间间隔, 单位毫秒, 设置为 0 关闭
    SNTP_INTERVAL = 1000 * 60 * 60 * 6,

    -- 定时上报间隔, 单位毫秒, 设置为 0 关闭
    REPORT_INTERVAL = 0,

    -- 供电电压监控: 周期读取 VBAT, 低于阈值走备用通知告警 (每小时最多一条)
    BAT_MONITOR = true,                        -- 设置为 false 关闭
    BAT_LOW_MV = 3500,                         -- 低电阈值, 毫伏
    BAT_CHECK_INTERVAL = 600000,               -- 检测间隔, 默认 10 分钟

    -- 开机通知 (会消耗流量)
    BOOT_NOTIFY = true,

    -- 是否过滤上线通知 (设置为false可以收到开机通知)
    FILTER_BOOT_NOTIFY = false,

    -- 通知内容追加更多信息 (通知内容增加会导致流量消耗增加)
    NOTIFY_APPEND_MORE_INFO = true,

    -- 日志中是否打印短信/通知正文
    -- 默认 false: 串口日志只记录内容长度, 避免验证码/银行动账等信息泄漏
    -- 排查转发问题时改为 true 可查看完整内容
    LOG_SMS_CONTENT = false,

    -- 通知最大重发次数 (0 = 失败后不重发, 仅尝试一次)
    NOTIFY_RETRY_MAX = 20,

    -- 本机号码, 优先使用 mobile.number() 接口获取, 如果获取不到则使用此号码
    -- 留空表示不设置备用号码; 公开模板不要填写真实号码, 实际使用时填自己的号码
    FALLBACK_LOCAL_NUMBER = "",

    -- SIM 卡 pin 码
    PIN_CODE = "",

    -- 网络超时配置 (单位: 毫秒)
    NETWORK_TIMEOUT_DEFAULT = 1000 * 60,      -- 默认1分钟
    NETWORK_TIMEOUT_LONG = 1000 * 60 * 5,     -- 长超时5分钟
    NETWORK_TIMEOUT_SHORT = 1000 * 10,        -- 短超时10秒

    -- 网络恢复配置
    FLYMODE_THRESHOLD = 4,                     -- 连续失败多少次才开启飞行模式
    FLYMODE_ENABLE = true,                     -- 是否启用飞行模式自动恢复

    -- ==================== 2. Qbot ====================
    -- 设备直连 Qbot, 单聊/群@下发指令, 开启步骤见 README "Qbot 交互"
    QQBOT_ENABLED = false,
    QQBOT_APPID = "",
    QQBOT_SECRET = "",

    -- 消息用 markdown 格式发送 (需机器人具备 markdown 消息权限; 无权限自动回退纯文本并去除样式符号)
    QQBOT_MARKDOWN = true,

    -- 指令菜单/确认消息附带按钮键盘, 点击即发送对应指令 (需 markdown 权限)
    QQBOT_BUTTONS = false,

    -- 连接成功后自动同步单聊窗口底部的原生菜单 (状态/短信/规则/更多, 幂等)
    QQBOT_MENU = true,

    -- 夜间省流策略: 默认 false = 24 小时长连 (指令随时可用, 流量约 30-50MB/月)
    -- 设为 true 后: 每天 QQBOT_NIGHT_START ~ QQBOT_NIGHT_END 时段 wss 自动断开休眠,
    -- 时段结束后自动恢复长连; 时段格式 "HH:MM", 支持跨零点 (如 23:30 ~ 07:00)
    -- 休眠期间: 短信转发不受影响 (qq 渠道走 REST 推送, 不依赖 wss); QQ 指令与按钮暂时不可用
    QQBOT_NIGHT_SAVE = false,
    QQBOT_NIGHT_START = "23:30",
    QQBOT_NIGHT_END = "07:00",

    -- 允许下指令的 QQ openid 白名单 (防止他人操控设备)
    -- 未配置的用户发消息会收到欢迎回复(含其 openid 与配置方法), 每个 openid 最多 3 次
    -- 安全提示: 白名单账号可读取最近短信(含号码/正文)、代发短信、重启设备, 只加入可信账号
    QQBOT_ALLOW = {
        -- "你的openid",
    },

    -- Telegram BotFather 签发的 token；留空禁用 Telegram
    TGBOT_TOKEN = "",
    -- 允许私聊管理配置的 Telegram 用户数字 ID，建议使用字符串
    -- 空表仅禁用指令轮询，仍可使用 telegram 转发渠道
    TGBOT_ADMIN_IDS = {},

    -- ==================== 3. 短信控制安全 ====================
    -- 允许触发 "SMS,号码,内容" 短信控制指令的管理员号码白名单
    -- 空表 = 全部拒绝; 首次触发时串口日志会打印发件号码, 复制进来即可
    SMS_ADMIN_NUMBERS = {
        -- "13800138000",
    },

    -- ==================== 4. 转发规则 ====================
    -- 每条规则 = channel + 匹配字段(keyword/regular 二选一) + 渠道专属字段
    -- channel: wecom / feishu / dingding / custom_post / email / qq / telegram / pushplus
    -- keyword: 关键词部分匹配, 不区分大小写, "all" 匹配所有消息
    -- regular: Lua 正则模式匹配, 区分大小写 (与 keyword 二选一)
    FORWARD_RULES = {
        -- { channel = "telegram", keyword = "all", chat_id = "-1001234567890" },
        -- { channel = "pushplus", keyword = "all", token = "your-pushplus-token", title = "短信转发通知", topic = "" },
        {
            channel = "wecom",
            keyword = "all",
            webhook = "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=your-webhook-key"
        },

        -- QQ 单聊推送 (openid 从 Qbot 欢迎回复中获取)
        -- {
        --     channel = "qq",
        --     keyword = "all",
        --     openid = "your-openid"
        -- },

        -- QQ 群推送 (group_openid 从串口日志"收到群@消息"处获取)
        -- {
        --     channel = "qq",
        --     keyword = "all",
        --     group_openid = "your-group-openid"
        -- },

        -- 邮件 (QQ 邮箱需使用授权码而非登录密码)
        -- {
        --     channel = "email",
        --     keyword = "验证码",
        --     smtp_server = "smtp.qq.com", smtp_port = 465, smtp_ssl = true,
        --     smtp_username = "user@qq.com", smtp_password = "授权码",
        --     email_from = "user@qq.com", email_to = "recipient@example.com"
        -- },
    },

    -- ==================== 5. 备用通知 ====================
    -- 转发规则全部失败/无规则时的兜底渠道, 留空 = 不启用
    -- 自动挑选第一个已配置的渠道 (feishu -> dingtalk -> wecom -> custom_post -> pushplus)
    FEISHU_WEBHOOK = "",
    FEISHU_SECRET = "",                      -- 可选, 飞书签名
    WECOM_WEBHOOK = "",
    DINGTALK_WEBHOOK = "",
    DINGTALK_SECRET = "",                    -- 可选, 钉钉加签
    CUSTOM_POST_URL = "",
    CUSTOM_POST_CONTENT_TYPE = "application/x-www-form-urlencoded",
    CUSTOM_POST_BODY_TABLE = nil,            -- 例: { title = "通知", desp = "{msg}" }
    PUSHPLUS_TOKEN = "",
    PUSHPLUS_TITLE = "短信转发通知",
    PUSHPLUS_TOPIC = "",                    -- 可选，群组编码
}
