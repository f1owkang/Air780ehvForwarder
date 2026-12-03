# AGENTS.md

## 项目概述

基于 LuatOS 的短信转发器固件（纯 Lua，无构建系统；真机烧录看串口日志是最终验证标准，另有 `tools/smoke_test.lua` 桩环境冒烟测试）。接收短信后按 `config.lua` 中 `FORWARD_RULES` 的规则匹配（关键词或 Lua pattern），转发到企业微信/飞书/钉钉/自定义 webhook/邮件/QQ 等渠道。**全部源码位于 `script/` 目录**（Luatools 烧录时直接选择该文件夹）；文档统一在 `docs/`（CHANGELOG、硬件手册、设计文档），根目录仅保留 README / AGENTS / LICENSE。

## Git 与签名

- 仓库托管于 [f1owkang/Air780ehvForwarder](https://github.com/f1owkang/Air780ehvForwarder)（main 分支）；push 等对外发布操作需用户明确指示后执行。
- 提交必须 GPG 签名：优先直接 `git commit -S` 使用现有配置，仅当签名失败时才排查，不要预先改动密钥配置。
- 签名证书存于智能卡（不可导出），无需也无法读出私钥。

## 安全红线

- 禁止读取、打印或复制任何真实凭据：`config.lua` 等文件中的 webhook key / secret / SMTP 密码 / `QQBOT_SECRET`（示例占位符除外），以及 GPG/SSH 私钥等本机凭据。
- 对外发送与发布操作（git push、上传文件、向真实 webhook 地址发调试请求）必须先获得用户明确指示，不得自行执行。

**目标硬件：Air780EHV**（用户确认，使用 LuatOS-SoC_V2058 的 101 号 64 位固件）。本项目改编自 Air780E/EP 的上游工程，`PROJECT` 已更正为 `air780ehv_forwarder`。硬件问题先查 `docs/Air780EHV硬件手册V1.1.pdf`。

## 运行与验证方式

- 代码只能在 LuatOS 固件环境（设备上）运行：依赖 `sys`/`sysplus`/`log`/`mobile`/`sms`/`socket`/`fskv`/`crypto`/`json`/`http`/`uart`/`libnet` 等全局 API。
- 烧录用 LuatOS 官方 Luatools 工具，脚本直接选择 `script` 文件夹；日志通过串口/USB 查看（`log.setLevel("DEBUG")`）。
- 真机验证仍是最终标准；另可在 PC 上用 `lua tools/smoke_test.lua` 跑桩环境冒烟测试（Lua 5.3+，或 Fengari），覆盖模块加载、定位参数、custom_post 编码、备用通知兜底、SMS 回调健壮性等纯逻辑，详见 `tools/README.md`。

## 文件结构与职责

源码全部位于 `script/` 目录：

- `main.lua` — 入口。看门狗（9 秒超时、3 秒喂狗）、DNS、短信回调、定时任务（飞行模式/重启/电池）、SLAVE 模式串口转发；联网后的初始化与周期任务由 `device_boot` 启动，电源键与来电通知分别由 `power_key`/`voice_call` 处理；缺少/损坏 `config.lua` 时在协程中安全停机并 `sys.run()`。
- `config.lua` — **本地实际配置**（已 gitignore），从模板 `config.example.lua` 复制而来；五节：系统与网络（日志级别、超时、定时任务、FLYMODE、`POWERKEY_PIN`、`NETLED_PIN`）/ Qbot（`QQBOT_*`）/ 短信控制安全（`SMS_ADMIN_NUMBERS`）/ 转发规则（`FORWARD_RULES`）/ 备用通知（`FEISHU_WEBHOOK` 等）。字段取值的处理要求见下方「安全红线」一节。
- `forward_rules.lua` — 转发引擎：`matchRule()`（keyword 为字面部分匹配、不区分大小写，`string.find(..., true)`；regular 为区分大小写的 Lua pattern，二选一；`keyword = "all"` 匹配全部，regular 中的 `"all"` 按字面 pattern 处理）、`sendByChannel()` 与任务调度；企业微信/飞书/钉钉/custom_post 的具体发送实现在 `forward_channels.lua`；email 渠道委托给 `smtp_client.send(rule, msg)`。渠道 HTTP 200 时还会用 `http_client.errorCode()` 检查业务 `errcode/code`。
- `forward_channels.lua` — 规则转发的具体渠道实现（企业微信/飞书/钉钉/自定义 POST）。
- `notify_queue.lua` + `notify_channels.lua` — 备用通知队列（转发失败、来电等走这里）。队列轮询 + 重试，`#SMS`/`#CALL` 消息失败后会写入 fskv 断电恢复。渠道实现按 key 索引，配置键在 `config.lua` 第 5 节（默认留空 = 未启用）；默认渠道为第一个已配置的渠道（feishu → dingtalk → wecom → custom_post → pushplus），全部留空时 `notify_queue.add` 直接丢弃并返回，不再放入队列重试。`forward_rules` 在一条短信的所有命中规则均失败时会调用 `notify_queue.add` 兜底（需已配置备用渠道）。
- `smtp_client.lua` — SMTP 邮件（AUTH LOGIN，SSL 465 / 明文 25，正文 base64；用户名/密码命令日志强制隐藏）。
- `http_client.lua` — 对 `http.request` 的统一封装 `fetch(timeout, method, url, headers, body)`，所有 HTTP 必须走它（会联动网络 LED 和 GC）；`errorCode(response)` 解析企业微信/钉钉 `errcode` 与飞书 `code`，HTTP 200 时也必须检查。
- `webhook_sign.lua` — 飞书/钉钉 webhook 签名（规则转发与备用通知共用，避免两套签名算法漂移）。
- `mobile_service.lua` — 本机号码/IMEI/IMSI/ICCID/运营商/信号（RSRP+CSQ）/流量查询短信/PIN 验证/`appendDeviceInfo()`；`isNetworkRegistered()` 统一判断本地/漫游/仅短信注册；`flymodeCycle()` 统一飞行模式自愈（带重入保护，保持 3 秒后恢复并等待 IP_READY，必须在协程中调用）。
- `qqbot.lua` — Qbot 通道（设备直连，API v2 wss 网关协议：token 鉴权、IDENTIFY/RESUME、心跳、指数退避重连、openid 白名单、非白名单欢迎引导（含 openid 与配置方法，每 openid 上限 3 次）、生命周期事件（好友欢迎/进群问候）、表驱动指令系统（别名/全角归一//前缀/危险指令二次确认）、被动回复、原生菜单同步）。WebSocket 鉴权统一使用 `QQBot <access_token>`。交互走被动回复；短信通知可经转发规则 `qq` 渠道主动推送（`pushToUser`/`pushToGroup`，仅需 token，不依赖 wss 连接，频控每好友/群 1000 条/天）。配置在 `config.lua` 的 `QQBOT_*` 键。REST 请求强制域名白名单 + URL 校验（http/https、拒绝 IP 字面量/userinfo/显式端口），新增外发请求必须走同样的校验。
- `qqbot_text.lua` — Qbot 纯文本辅助（markdown 样式、显示宽度/对齐、脱敏、全角归一），可独立测试。
- `qqbot_net.lua` — Qbot URL 白名单校验（REST/网关）与夜间省流窗口，可独立测试。
- `qqbot_api.lua` — Qbot REST 客户端（token 获取/缓存、api.sgroup.qq.com 调用、消息发送、原生菜单、富文本能力探测）。
- `qqbot_view.lua` — Qbot 视图构造（状态卡片/规则列表/欢迎文案），只拼装文本。
- `qqbot_cmd.lua` — Qbot 指令系统（表驱动指令、帮助菜单、二次确认、指令分发），状态通过 provider 注入。
- `device_boot.lua` — 联网后的开机初始化与周期任务（LED/转发/Qbot/开机通知/SNTP/定位/重启定时器）。
- `sms_codec.lua` — 短信文本编码修复（UTF-8 校验 + GB2312 iconv 兜底）。
- `sms_cmd.lua` — 短信控制（管理员白名单、`SMS,号码,内容` 代发短信、`#CTRL` 标记）。
- `tgbot.lua` — Telegram Bot API，`telegram` 规则渠道用 `sendMessage` 推送，可选长轮询接收白名单私聊配置指令。
- `pushplus_client.lua` — PushPlus HTTPS JSON 发送，供 `pushplus` 规则和备用通知共用，检查 HTTP 状态与业务 `code`。
- `runtime_config.lua` — QQ 与 Telegram 共用的运行配置覆盖，启动时加载 fskv，确认保存后重载转发规则。
- `voice_call.lua` — 通话事件（CC_IND）来电/挂断通知。
- `power_key.lua` — 电源键 GPIO（短按/双击/长按）。
- `config_normalize.lua` — 启动时配置归一化（超时/定时器/阈值/布尔/引脚字段类型与范围兜底）。
- `text_utf8.lua` — 通用 UTF-8 按字节安全截断（供 Qbot 回复与短信缓存复用）。
- `sms_store.lua` — fskv 持久化的最近短信环形缓存（20 条），main.lua 短信回调写入，Qbot `短信` 指令读取。
- `log_redact.lua` — 日志脱敏辅助：`sms()` 默认只返回正文长度（`config.LOG_SMS_CONTENT = true` 时返回原文），`maskNumber()` 做号码打码；main/forward_rules/notify_queue/notify_channels/qqbot/mobile_service 的正文/号码日志统一走这里。
- `cell_location.lua` — 基站定位；`PRODUCT_KEY` 在模块内定义并显式传给 `lbsLoc.request`（库默认读全局 `_G.PRODUCT_KEY`，不传会失败）；开机联网后由 `main.lua` 触发一次定位，`LOCATION_INTERVAL` 仅控制周期刷新；`network_led.lua` — 网络状态 LED（`NETLED_PIN` 默认 GPIO27，false 关闭；`gpio.setup` 只执行一次）；`task_manager.lua` — 命名任务管理（pcall 包裹、`createLoop`、重启前 `cleanupAllTasks()` 会用到）。
- README.md 是面向用户的配置说明，`docs/CHANGELOG.md` 记录版本，`docs/验收清单.md` 是真机验收步骤。
- `tools/smoke_test.lua` 是 PC 桩环境冒烟测试（不属于固件，不会被 Luatools 烧录）；`.mimosa/` 是扫描工具生成的目录，非项目代码。

## 两条消息通路（重要边界）

1. **规则转发**：`config.FORWARD_RULES` 规则 → `forward_rules.forwardSms()/forwardMessage()` → `sendByChannel()`（实现在 forward_rules.lua）。渠道名：`wecom`、`feishu`、`dingding`、`custom_post`、`email`、`qq`、`telegram`、`pushplus`。QQ 渠道由 `qqbot.pushToUser/pushToGroup` 实现，Telegram 渠道由 `tgbot.send` 实现。
2. **备用通知**：`notify_queue.add(msg, channels)` → `notify_channels.lua`。渠道 key：`custom_post`、`dingtalk`、`feishu`、`wecom`、`pushplus`、`serial`，配置在 `config.lua`。

⚠️ 命名陷阱：规则转发用 `dingding`，备用通知用 `dingtalk`。添加新渠道时两套体系要分别接入：规则转发改 `forward_rules.lua`，备用通知改 `notify_channels.lua`。

## LuatOS 协程规范（改代码必守）

- 所有阻塞/异步操作（HTTP、sys.wait、SMTP）必须在 `sys.taskInit()` 或任务协程内执行；**严禁在回调（GPIO 中断、sms 回调、uart 回调）里直接 `sys.wait()`**。
- 消息转发靠 `sys.taskInit` 包裹的协程异步执行，多渠道间 `sys.wait(1000)` 限速。
- 内存敏感：`http_client.fetch` 前后都会 `collectgarbage("collect")`，另有每小时全局 GC——写新网络代码时保持该习惯。

## 代码约定

- 入口 `main.lua` 和本地配置 `config.lua` 位于 `script/` 根目录。模块按 `bot/`、`core/`、`device/`、`forward/`、`net/`、`sms/` 分组。文件用职责清楚的小写下划线命名，并在整个 `script/` 下保持文件名唯一。Luatools 下载脚本时会铺平目录，设备端用 `require "sms_store"` 这类文件名加载。
- 模块在 `main.lua` 中以全局变量加载（`config = require "config"`、`forward_rules = require "forward_rules"` 等），各模块直接引用全局 `config` 和 `log`——新增模块必须同步在 `main.lua` 按依赖顺序 require。
- 注释、日志、文档全部使用中文；日志用 `log.info/warn/error(模块名, ...)` 风格。
- 长任务用 `TaskManager.create/createLoop`（带 pcall 错误捕获），不要裸起协程。

## 硬件相关注意（Air780EHV）

- 用户固件：**LuatOS-SoC_V2058_Air780EHV_101.soc**（101 号 64 位）。仓库 `firmware/` 提供该固件。websocket 核心库在 Air780EHV"所有固件全部支持"列表中，101 号可用。
- `power_key.lua` 的 `pin_table` 只有 EC618/EC718P/AIR780E/AIR780EP/AIR780E4G 的电源键引脚。Air780EHV 的 PWRKEY（硬件手册 PIN7）是专用开机键，不是普通 GPIO，因此**不要**在 `POWERKEY_PIN` 填 GPIO35（Air780EHV 上 GPIO35 是 LCD_CS）；Air780EHV 上电源键快捷功能不可用，`rtos.bsp()` 不匹配时会跳过并打印日志。其他平台若 `rtos.bsp()` 返回值不匹配，可按硬件手册在 `config.POWERKEY_PIN` 指定。
- 网络状态 LED 默认 `NETLED_PIN = 27`（GPIO27，硬件手册 PIN16）；若实际开发板 LED 不在该脚，按原理图修改；设为 `false` 可关闭。
- SLAVE 角色走 UART1@115200；短信控制指令格式 `SMS,接收号码,内容`，仅 `config.SMS_ADMIN_NUMBERS` 白名单号码可触发（空表全部拒绝），触发后转发消息尾加 `#CTRL` 标记。
