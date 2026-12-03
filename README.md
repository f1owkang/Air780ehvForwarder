<div align="center">

# 📨 Air780EHV 短信转发器

**基于 LuatOS 的 Air780EHV 智能短信转发器 —— 短信一到，送达你的每个聊天软件**

![version](https://img.shields.io/badge/Version-1.6.1-blue)
![chip](https://img.shields.io/badge/Chip-Air780EHV-green)
![platform](https://img.shields.io/badge/Platform-LuatOS%20·%20Lua-orange)
![channel](https://img.shields.io/badge/Channel-8%20种-purple)
![license](https://img.shields.io/badge/License-Apache%202.0-green)

[功能特性](#功能特性) · [硬件要求](#硬件要求) · [快速开始](#快速开始) · [转发渠道](#转发渠道) · [Qbot-交互](#qbot-交互) · [已知问题](#已知问题) · [开源协议](#开源协议)

</div>

> [!WARNING]
> 请确保在合法合规的前提下使用本设备（如转发本人短信、服务器告警通知等），遵守相关法律法规。QQ 推送受官方频控：每好友/每群 20 条/分钟、1000 条/天。

## 模块简介

验证码、银行动账、服务器告警……插在抽屉旧手机里的 SIM 卡，短信总是错过。本项目把 SIM 卡装进 Air780EHV 4G 模组，运行 LuatOS 固件：**收到短信后按关键词或 Lua 正则匹配规则，异步转发**到企业微信、飞书、钉钉、自定义 webhook、邮件、QQ 等渠道；还可以在 QQ 里直接和设备对话——查状态、查最近短信、远程发短信。

转发失败进入备用通知队列自动重试并写入 fskv（需配置第 5 节备用渠道，断电可恢复）；网络异常自动开关飞行模式自救；看门狗、定时内存回收、可配置定时重启，专为长期无人值守设计。

## 功能特性

| 特性 | 说明 |
| --- | --- |
| 🎯 智能匹配 | `keyword` 关键词（不区分大小写）或 `regular` Lua 正则，二选一；一条短信可命中多条规则同时转发 |
| 📤 多渠道转发 | 企业微信 / 飞书 / 钉钉（支持加签）/ 自定义 POST / SMTP 邮件 / QQ / Telegram / PushPlus |
| 💬 Qbot 交互 | 设备直连（无需服务器），QQ 单聊或群 @ 下发指令，被动回复不受频控限制 |
| 📊 设备信息附加 | 信号强度（RSRP/CSQ）、运营商、开机自动定位（可配置周期刷新）链接、开机时长自动附加到通知内容 |
| 🛡️ 容错机制 | 转发失败自动进入备用通知队列并写入 fskv（断电可恢复，需配置第 5 节至少一个备用渠道）；连续失败自动开关飞行模式恢复网络；供电电压监控低电告警 |
| ⚡ 无人值守 | 硬看门狗（9s 超时）、定时内存回收、定时重启（默认 72h，重启前检查活跃任务） |
| 📟 多种控制入口 | 短信控制指令、QQ 指令、电源键短按/双击/长按快捷操作（电源键功能视平台，Air780EHV 不可用） |

## 仓库目录

| 目录 | 内容 |
| --- | --- |
| [script/](script/) | Luatools 烧录入口、配置示例及固件模块 |
| [docs/](docs/) | [Telegram 配置](docs/Telegram.md)、硬件手册、变更日志及真机验收 |
| [firmware/](firmware/) | 已验证的底层固件及校验信息 |
| [tools/](tools/) | PC 冒烟测试及发布打包脚本 |

`script/` 下按职责分组。`bot/` 放 QQ 和 Telegram 机器人，`core/` 放配置与任务管理，`device/` 放启动和硬件模块，`forward/` 放规则与通知队列，`net/` 放网络客户端，`sms/` 放短信处理。Luatools 会将 Lua 文件铺平到设备的脚本区，模块使用全局唯一的文件名加载，例如 `require "sms_store"`。[合宙 Lua 模块加载说明](https://docs.openluat.com/faq/2026-09-14/)

## 硬件要求

- **模组**：Air780EHV（本项目目标芯片，实测 101 号固件）；同平台 Air780E / Air780EP 亦可
- **固件**：需包含 websocket 核心库（Air780EHV 各编号固件均自带）；本项目使用 **LuatOS-SoC_V2058_Air780EHV_101.soc**（101 号 64 位固件）
- **网络**：4G SIM 卡（注意确认流量卡是否支持收发短信）
- **供电**：3.3V–4.2V
- **工具**：[Luatools 烧录工具](https://luatos.com/luatools/download/last)

[推荐淘宝购买链接](https://item.taobao.com/item.htm?id=989345949846)

## 快速开始

1. **硬件连接**：SIM 卡插入卡槽，接好 4G 天线，USB 连接电脑；
2. **配置**：复制 [`script/config.example.lua`](script/config.example.lua) 为 `script/config.lua`（后者已被 gitignore，真实凭据不会入库）。所有需要修改的配置**全部集中**在这个文件，分五节——第 1~3 节（系统与网络 / Qbot / 短信控制安全）按需调整，第 4 节**转发规则 `FORWARD_RULES`** 至少配置一条渠道规则，第 5 节备用通知可选：

```lua
FORWARD_RULES = {
    -- 所有短信转发到企业微信
    {
        channel = "wecom",
        keyword = "all",
        webhook = "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=your-key"
    },
}
```

3. **烧录**：Luatools 选择 `script` 文件夹，核对下载列表包含各子目录中的 Lua 模块。旧工程升级时，重新导入脚本列表。固件优先选择仓库内 [`firmware/LuatOS-SoC_V2058_Air780EHV_101.soc`](firmware/LuatOS-SoC_V2058_Air780EHV_101.soc)（发布包内同样附带），也可使用外部同版本固件。下载失败请先**关闭电脑蓝牙**（蓝牙虚拟串口会干扰 Luatools 下载）；
4. **验证**：向设备发送一条短信，目标渠道应收到消息；串口日志出现 `匹配到规则` 与 `转发成功` 即成功。
5. **完整验收**：按 [`docs/验收清单.md`](docs/验收清单.md) 逐项检查转发、兜底、定位、Qbot、日志脱敏与无人值守能力。发布包内容与自检结果见 [`docs/发布说明.md`](docs/发布说明.md)。

## 转发渠道

每条规则 = `channel` + 匹配字段（`keyword` / `regular` 二选一）+ 渠道专属字段，写在 [`script/config.lua`](script/config.lua) 第 4 节 `FORWARD_RULES`：

| 渠道 | channel 值 | 专属字段 |
| --- | --- | --- |
| 企业微信 | `wecom` | `webhook` |
| 飞书 | `feishu` | `webhook`，可选 `secret` 签名 |
| 钉钉 | `dingding` | `webhook`，可选 `secret` 加签 |
| 自定义 POST | `custom_post` | `webhook`、`content_type`、`post_body`（`{msg}` 占位符会被替换为消息内容；`content_type` 含 `json` 时发 JSON，否则发表单编码） |
| PushPlus | `pushplus` | `token` 必填，`title` 和群组编码 `topic` 可选。备用通知用 `PUSHPLUS_TOKEN`、`PUSHPLUS_TITLE`、`PUSHPLUS_TOPIC`，优先级排在自定义 POST 后。接口返回成功表示已受理。[PushPlus 官方接口](https://www.pushplus.plus/doc/guide/api.html) |
| 邮件 | `email` | `smtp_server`、`smtp_port`、`smtp_ssl`、`smtp_username`、`smtp_password`、`email_from`、`email_to` |
| QQ 推送 | `qq` | `openid`（单聊）或 `group_openid`（群），需在 `config.lua` 配置 `QQBOT_APPID/SECRET` |

<details>
<summary>各渠道配置示例（点击展开）</summary>

```lua
-- 企业微信
{
    channel = "wecom",
    keyword = "all",
    webhook = "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=your-webhook-key"
}

-- 飞书
{
    channel = "feishu",
    keyword = "验证码",
    webhook = "https://open.feishu.cn/open-apis/bot/v2/hook/your-webhook-id"
}

-- 钉钉（secret 可选，配置后走加签模式）
{
    channel = "dingding",
    keyword = "all",
    webhook = "https://oapi.dingtalk.com/robot/send?access_token=your-token",
    secret = "your-secret"
}

-- 自定义 POST
{
    channel = "custom_post",
    keyword = "百度",
    webhook = "https://your-api-endpoint.com/webhook",
    content_type = "application/json",
    post_body = {
        title = "通知标题",
        desp = "通知内容: {msg}"
    }
}

-- 邮件（SSL，适用于 QQ 邮箱/163/Gmail 等主流邮箱）
{
    channel = "email",
    keyword = "all",
    smtp_server = "smtp.qq.com",
    smtp_port = 465,
    smtp_ssl = true,
    smtp_username = "user@qq.com",
    smtp_password = "授权码",       -- QQ 邮箱需使用授权码而非登录密码
    email_from = "user@qq.com",
    email_to = "recipient@example.com"
}

-- QQ 单聊推送（openid 从 Qbot 欢迎回复中获取）
{
    channel = "qq",
    keyword = "all",
    openid = "your-openid"
}

-- QQ 群推送（group_openid 从串口日志"收到群@消息"处获取）
{
    channel = "qq",
    keyword = "all",
    group_openid = "your-group-openid"
}
```
</details>

<details>
<summary>常用邮箱 SMTP 参数（点击展开）</summary>

| 邮箱 | SMTP 服务器 | 端口 | 说明 |
|------|-----------|------|------|
| QQ 邮箱 | smtp.qq.com | 465 | 需开启 SMTP 服务并获取授权码 |
| 163 邮箱 | smtp.163.com | 465 | 需开启 SMTP 服务并设置授权密码 |
| Gmail | smtp.gmail.com | 465 | 需启用应用专用密码 |
| Outlook | smtp.office365.com | 587 | 支持明文/STARTTLS 场景可设 `smtp_ssl = false` |
</details>

<details>
<summary>匹配规则与 Lua pattern 语法（点击展开）</summary>

- `keyword`：字面关键词部分匹配、不区分大小写，消息中包含关键词即命中；`"all"` 匹配所有消息；`%`、`+` 等字符无需转义；与 `regular` 同时配置时以 `regular` 为准；
- `regular`：Lua pattern 正则，**区分大小写**，适合精确场景；与 `keyword` 二选一；
- 注意：Lua pattern **不支持 `|` 或语法**，匹配多个不同关键词请分别建规则。

```lua
-- 匹配以"验证码"开头的消息
{ channel = "feishu", regular = "^验证码", webhook = "https://..." }

-- 匹配 4-6 位连续数字（如验证码）
{ channel = "dingding", regular = "%d%d%d%d%d?%d?", webhook = "https://..." }
```

| 语法 | 说明 | 语法 | 说明 |
|------|------|------|------|
| `%d` | 数字 | `%a` | 字母 |
| `%w` | 字母+数字 | `%s` | 空白字符 |
| `.` | 任意字符 | `%l` / `%u` | 小写 / 大写字母 |
| `*` | 0 次或多次 | `+` | 1 次或多次 |
| `?` | 0 次或 1 次 | `^` / `$` | 开头 / 结尾 |
| `[set]` | 字符集 | `%` | 转义特殊字符 |
</details>

## Qbot 交互

设备直连 Qbot，无需任何服务器。在 QQ 里私聊或在群里 @它 即可下发指令；回复均为被动消息，不受主动消息频控限制。长连接心跳流量约 30–50MB/月；流量紧张可开启**夜间省流**（`QQBOT_NIGHT_SAVE = true`）：每天 23:30~07:00（可配，支持跨零点）wss 自动休眠，时段结束自动恢复，休眠期间短信转发不受影响（走 REST 推送），仅夜间指令暂时不可用。

**开启步骤：**

1. 在 [q.qq.com](https://q.qq.com/) 创建 Qbot，获取 **AppID** 和 **AppSecret**；
2. 修改 `config.lua`：

```lua
QQBOT_ENABLED = true,
QQBOT_APPID = "你的AppID",
QQBOT_SECRET = "你的AppSecret",
QQBOT_ALLOW = {},  -- 先留空
```

3. 烧录后在 QQ 给机器人发一条消息，机器人会回复**欢迎消息**——内含你的 openid 和配置方法（每个 openid 最多回复 3 次，防止刷回复）；
4. 填入白名单并重新烧录：

```lua
QQBOT_ALLOW = { "你的openid" },
```

**指令一览：**

| 指令 | 说明 |
|------|------|
| `帮助` / `help` | 分组指令菜单 |
| `状态` / `status` | **一屏全览**：信号（RSRP/CSQ/RSRQ/SNR）、网络、电源电压、时间、定位（地图链接）、设备标识（打码）、内存、规则数、短信缓存 |
| `规则` / `rules` | 转发规则列表（目标打码显示） |
| `流量` / `查流量` / `traffic` | 向运营商发送流量查询短信 |
| `短信 [N]` / `sms [N]` | 最近收到的 N 条短信（默认 5，上限 20，fskv 持久化） |
| `发短信 号码 内容` | 通过设备 SIM 卡发送短信 |
| `测试` / `test` | 触发一次测试转发 |
| `重载规则` / `reload` | 重新加载转发规则 |
| `飞行模式` / `flymode` | 开关一次飞行模式（网络自愈） |
| `重启` / `reboot` | 重启设备（需再发 `确认` 二次确认，`取消` 可撤销） |

**原生菜单**：Qbot 连接成功后自动在**单聊窗口底部注册官方菜单**（状态 / 短信 / 规则 / 更多▾），点击即把指令填入输入框发送，无需打字；`QQBOT_MENU = false` 可关闭。

> ⚠️ **白名单权限提示**：`QQBOT_ALLOW` 中的账号可通过 `短信` 指令读取最近短信（含发件号码与正文），并可执行 `发短信`、`重启` 等操作。请只加入可信账号；群聊中同样按成员 openid 校验，不要把不可信成员的 openid 加入白名单。

#### 在 QQ 私聊中修改配置

白名单用户私聊发送 `配置`，可查看通知开关和规则、目标编号。修改后在 60 秒内私聊发送 `确认`，也可发送 `取消`。保存成功后立即生效，重启后自动加载。

| 指令示例 | 效果 |
| --- | --- |
| `配置 上线 开` | 过滤上线通知 |
| `配置 设备 关` | 通知正文不再附加设备信息 |
| `配置 规则 1 关键词 余额` | 规则 1 改用字面关键词匹配 |
| `配置 规则 1 模式 ^余额` | 规则 1 改用区分大小写的 Lua pattern |
| `配置 规则 1 目标 2` | 规则 1 改用本地配置第 2 条规则的渠道和连接参数 |
| `配置 规则 1 启用 关` | 暂停规则 1 |
| `配置 恢复` | 清除全部远程修改，恢复本地配置 |

目标编号按 `config.lua` 的 `FORWARD_RULES` 顺序排列。新增规则、配置新目标或更换凭据时，从本地更新。重新排列或删除本地规则前，先执行 `配置 恢复`，避免原有覆盖值套用到不同规则。

**生命周期欢迎**：用户添加机器人为好友时自动私信欢迎（含 openid 与配置方法）；机器人被拉入群时自动发送群问候（说明 @指令 与白名单要求）。欢迎额度与防刷限制共用（每 openid 3 次）。

**管理端可选配置**（[q.qq.com](https://q.qq.com/) 控制台）：在「指令配置」中把常用指令登记为官方 `/` 斜杠指令（上限 24 个），输入 `/` 即可拉起官方指令面板，体验更原生。

**输入体验：**

- 支持 `/` 前缀（`/状态`、`/help`），全角字符自动转半角，多余空格自动忽略；
- 群里只 @机器人 不带内容 = 打开指令菜单；
- 未知指令给出前缀建议（如发送 `zt` 会提示是否想找 `状态`）并附菜单；
- `重启` 等危险操作需在 60 秒内发送 `确认` 才会执行，发送 `取消` 可撤销。

消息排版原则：emoji 保持克制（仅 ✅ 成功 / ❌ 失败 / ⚠️ 危险三类语义符号），信息展示靠 markdown 排版——加粗标签、分组列表、引用提示行、代码框与链接。

**Markdown 排版与按钮**：markdown 排版默认开启（`QQBOT_MARKDOWN = true`），菜单/状态等回复以 markdown 格式发送（标题加粗、配置行代码框，需机器人具备 markdown 消息权限）；无权限时自动回退纯文本并去除样式符号。再设 `QQBOT_BUTTONS = true` 后，**指令菜单附带按钮键盘**（8 个常用指令两行排列），**重启确认消息附带「确认/取消」按钮**——按钮为回调式（点击直达后台执行、不在会话留下指令文本，非白名单点击会收到欢迎引导）；指令权限由 openid 白名单把关。按钮同样无权限时自动逐级降级（md+按钮 → 纯 markdown → 纯文本）。

群聊使用需把机器人拉入群并 @它；白名单对单聊用户与群成员统一生效（非白名单群成员同样会收到含其 openid 的欢迎引导）。

## 已知问题

- **Air780EHV 电源键**：硬件手册中 PWRKEY 为专用开机键（PIN7），并非普通 GPIO，因此短按/双击/长按快捷操作在 Air780EHV 上不可用；`POWERKEY_PIN` 仅适用于把 PWRKEY 映射为 GPIO 的其他平台（如 EC618），请勿填写硬件手册中的 GPIO35（Air780EHV 上该脚是 LCD_CS）；
- 备用通知为兜底通道（转发规则全部失败/无规则/来电时启用），自动挑选第一个已配置的渠道（`FEISHU_WEBHOOK` → `DINGTALK_WEBHOOK` → `WECOM_WEBHOOK` → `CUSTOM_POST_URL`），全部留空则不启用、也不会做无意义重试；
- 定位依赖 LuatOS 基站定位服务，开机联网后自动请求一次（`PRODUCT_KEY` 已内置）；`LOCATION_INTERVAL` 仅控制后续周期刷新，设为 0 不影响开机定位；
- **消息 URL 白名单**：若机器人在管理端启用了 URL 白名单，消息中的链接（如定位地图 `apis.map.qq.com`）需报备域名后才会显示，未报备时链接可能被客户端屏蔽；
- Qbot 的事件权限与个人开发者沙箱限制需以你的机器人实际权限为准，鉴权失败会在串口日志体现（连续断开重连）。

## 进阶用法

<details>
<summary>如何添加新的转发渠道？</summary>

1. 在 `forward_rules.lua` 中实现渠道发送函数；
2. 在 `sendByChannel()` 中添加 `channel` 判断分支；
3. 在 `config.lua` 的 `FORWARD_RULES` 段补充配置示例。
</details>

<details>
<summary>如何使用短信控制与电源键操作？</summary>

**短信控制**：向设备发送 `SMS,接收号码,短信内容` 格式的短信（支持国际号码），仅 **`config.lua` 第 3 节 `SMS_ADMIN_NUMBERS` 白名单中的管理员号码**可触发（空表全部拒绝，首次触发时串口日志会打印发件号码）；触发后设备代发，并在转发内容尾部附加 `#CTRL` 标记：

```
SMS,13800138000,这是一条测试短信
```

**电源键操作**（仅 EC618 等 PWRKEY 映射为 GPIO 的平台；Air780EHV 的 PWRKEY 为专用开机键，此功能不可用）：

| 操作 | 动作 |
|------|------|
| 短按 | 发送测试消息 `#ALIVE` |
| 双击 | 发送开机测试消息 `#BOOT_TEST_xxx` |
| 长按 | 查询流量（向运营商发送查询短信） |
</details>

<details>
<summary>如何监控状态与排障？</summary>

**信号强度判读**（通知中自动附加）：

| RSRP (dBm) | 状态 |
|------------|------|
| -50 ~ -80 | 信号优秀 |
| -80 ~ -90 | 信号良好 |
| -90 ~ -100 | 信号一般 |
| < -100 | 信号较差 |

**常见问题：**

1. *无法接收短信*：检查 SIM 卡是否插好、信号强度、是否已注册网络；
2. *转发失败*：检查 webhook URL、网络连接、目标渠道服务状态；
3. *设备频繁重启*：检查供电稳定性、看门狗配置、内存状况；
4. *下载/烧录失败*：**关闭电脑蓝牙**（蓝牙虚拟串口会干扰 Luatools 下载），重插 USB 或更换数据线，确认驱动正常。

**调试命令**（串口 REPL 或临时脚本）：

> 串口日志默认只记录短信正文长度（`LOG_SMS_CONTENT = false`），需要查看原文时在 `config.lua` 中改为 `true`；号码默认打码，非管理员短信控制提示会打印完整发件号码用于配置白名单。公开分享日志前请注意脱敏。日志级别由 `LOG_LEVEL` 控制（`DEBUG/INFO/WARN/ERROR`）。

```lua
-- 查看网络与信号
log.info("signal", mobile.rsrp(), mobile.csq())

-- 发送测试消息（经转发规则）
forward_rules.forwardMessage("#TEST_MESSAGE", "TEST")

-- 查看设备标识
log.info("device", mobile_service.getDeviceIdentityText())
```
</details>

<details>
<summary>主从机串口转发（ROLE = SLAVE）</summary>

`config.lua` 中 `ROLE = "SLAVE"` 时，设备配置 UART1@115200，通过串口转发数据（用于主机代为联网的场景）；默认 `MASTER` 独立工作，无需改动。
</details>

## 更新日志

详见 [docs/CHANGELOG.md](docs/CHANGELOG.md)。

## 致谢

- 上游项目 [lostmaniac/air780e_forwarder](https://github.com/lostmaniac/air780e_forwarder)（MIT License, Copyright (c) lostmaniac——本项目衍生部分的原版权声明同样适用）
- [LuatOS](https://luatos.com) 及合宙开源社区

## 开源协议

[Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)

---

<div align="center">

**Made with ❤ by [f1owkang](https://github.com/f1owkang)**

</div>
