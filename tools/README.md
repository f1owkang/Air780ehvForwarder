# 开发辅助工具

## smoke_test.lua

在 PC 上用最小桩环境加载 `script/` 下全部模块，并对以下逻辑做回归检查：

- 模块加载 / 语法 / `require` 依赖顺序；
- 配置归一化（数值范围/布尔/引脚类型回退）；
- 日志脱敏开关（`LOG_SMS_CONTENT`）与号码打码；
- Webhook 飞书/钉钉签名辅助；
- Qbot URL 白名单（REST/网关绕过）与夜间省流窗口；
- Qbot REST 客户端（token 缓存/主动消息 URL）；
- Qbot 文本辅助（号码打码、显示宽度、stripMd、全角/斜杠归一、UTF-8 截断边界）；
- Qbot 视图构造（状态卡片/规则列表/欢迎文案）；
- Qbot 指令分发（帮助/状态/规则/未知/重启确认/取消）；
- 短信环形缓存（fskv 持久化，新→旧顺序）；
- 基站定位 `productKey` 传递与坐标缓存；
- 非字符串 webhook secret 回退（通道 + 规则转发）；
- 规则字段类型防御（non-string regular/keyword）；
- `custom_post` 表单编码、`%` 转义、模板隔离、post_body/content_type 类型回退；
- 渠道业务错误码（HTTP 200 + `errcode/code` 非 0）；
- 漫游/仅短信注册状态判断；飞行模式自愈/流量查询返回值；
- `keyword` 字面匹配（含 `%`/`+` 等字符）与 `regular = "all"` 语义；
- 转发全部失败时进入备用通知、未配置备用渠道时不空转；
- 来电/挂断空号码通知不崩溃；
- 电源键模块（false 关闭/指定 GPIO/长按事件注册）；
- 短信控制白名单（管理员代发/非管理员拒绝）；
- 短信编码修复（合法 UTF-8/空内容/iconv 缺失）；
- 备用通知队列（配置渠道入队/全部留空丢弃）；
- 备用通知轮询（成功出队/失败重试+fskv 持久化）；
- `FILTER_BOOT_NOTIFY` 过滤；
- 短信回调元数据缺失；
- Qbot 推送参数校验；
- SMTP 多行响应/命令顺序/邮件格式/凭据日志隐藏（脚本化假服务器）。

### 运行

需要 Lua 5.3+（项目代码使用 `//` 整除与 `table.unpack`）。在仓库根目录执行：

```bash
lua tools/smoke_test.lua
```

没有本地 Lua 时，可用 Node.js + Fengari：

```bash
npm install -g fengari-node-cli
fengari tools/smoke_test.lua
```

## build_release.ps1

从 `script/main.lua` 读取版本号，生成 `dist/Air780ehvForwarder_v<version>.zip` 与 `dist/SHA256SUMS.txt`：

```powershell
pwsh -File tools/build_release.ps1
```

默认要求工作区已提交（发布包对应已提交源码）。开发调试可加 `-AllowDirty`。脚本按发布目录和文件类型选取内容，真实 `script/config.lua` 不参与打包。固件仅收录通过 SHA256 校验的 V2058 文件。旧版本 zip 保留供回滚。

### 边界

- 桩只模拟 LuatOS API 的返回值和协程调度，**不能替代真机烧录验证**；
- 不覆盖 `sys.wait` 的真实挂起、网络时序、WebSocket 协议、SMTP 握手和 GPIO/电源键行为；
- 测试使用 `script/config.example.lua`，不会读取本地真实 `script/config.lua`。
