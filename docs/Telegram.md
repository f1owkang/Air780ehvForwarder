# Telegram Bot

设备直接调用 Telegram Bot API。运行网络需能访问 `api.telegram.org`。

## 短信转发

1. 用 BotFather 创建机器人，将 token 填入设备本地 `script/config.lua` 的 `TGBOT_TOKEN`。
2. 私聊目标先向机器人发送 `/start`。群组需要加入机器人并允许它发言。频道需要授予机器人发帖权限。
3. 在 `FORWARD_RULES` 增加规则。数字聊天 ID 可填字符串，公开频道也可填 `@频道用户名`。

```lua
{ channel = "telegram", keyword = "all", chat_id = "-1001234567890" },
```

## 私聊配置

把允许管理设备的 Telegram **用户数字 ID** 填入 `TGBOT_ADMIN_IDS`，例如 `{ "123456789" }`。填空表时设备只推送，不轮询指令。群组和频道可接收转发，配置指令仅在管理员私聊中处理。

私聊发送 `配置` 查看用法，发送 `规则` 查看转发规则。修改操作发出后，可在 60 秒内发送 `确认` 或 `取消`。配置与 QQ 共用，确认需要在发起操作的平台完成。

管理指令用 `getUpdates` 长轮询。使用私聊管理时，同一个 token 只交给一台设备轮询，并清除为该机器人设置的 Webhook。设备启动时跳过积压的管理指令。[Telegram Bot API](https://core.telegram.org/bots/api#getupdates)
