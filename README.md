# Codex 额度悬浮窗

这是一个 Windows 个人 Codex 插件。它通过 Codex App Server 的只读接口读取当前 ChatGPT 账号的主周额度，并在桌面显示为常驻悬浮窗。

<img width="852" height="1074" alt="image" src="https://github.com/user-attachments/assets/d6df4ce8-bbda-472e-9da1-71e7cf4a4004" />


## 功能

- 显示主周额度剩余百分比、更新时间和重置时间。
- 使用每通道 8-bit RGB 连续色彩；10% 及以下保持红色系。
- 默认置顶、可拖动、记忆位置，并提供系统托盘菜单。
- 每 60 秒刷新；额度更新通知会触发即时刷新。
- 插件的 `SessionStart` Hook 会确保窗口单实例运行。

## 使用

安装并启用插件后，在 Codex 中审查并信任插件 Hook。之后新任务开始时会自动启动悬浮窗。

也可以让 Codex 执行：

- “打开 Codex 额度悬浮窗”
- “立即刷新额度悬浮窗”
- “关闭 Codex 额度悬浮窗”
- “诊断 Codex 额度悬浮窗”

悬浮窗右键或托盘图标菜单可以刷新、切换置顶和退出。

## 隐私

插件不读取 `auth.json`，也不保存账号令牌、邮箱或额度响应。身份验证由本机 Codex App Server 处理；本地只保存窗口位置和置顶设置。
