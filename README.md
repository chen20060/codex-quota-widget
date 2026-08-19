# Codex 额度悬浮窗

这是一个 Windows 个人 Codex 插件。它通过 Codex App Server 的只读接口读取当前 ChatGPT 账号的主周额度，并在桌面显示为常驻悬浮窗。

<img width="480" height="540" alt="image" src="https://github.com/user-attachments/assets/fd93cb27-486d-4552-a6a8-17d83367112a" />


## 功能

- 显示主周额度剩余百分比、更新时间和重置时间。
- 可选显示当前 ChatGPT 套餐标签，每种套餐使用独立颜色。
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

悬浮窗右键或托盘图标菜单可以刷新、显示/隐藏套餐标签、切换置顶和退出。

## 套餐标签

套餐来自 Codex App Server 的 `planType`，优先使用当前额度桶的值，并回退到当前 ChatGPT 账号的值。界面将协议中的 `prolite`、`pro` 分别显示为 `Pro x5`、`Pro x20`；这是显示别名，不代表 App Server 提供了独立的倍率字段。未知套餐显示为灰色 `Unknown`，不会被错误归类。

## 隐私

插件不读取 `auth.json`，也不保存账号令牌、邮箱、套餐或额度响应。身份验证由本机 Codex App Server 处理；本地只保存窗口位置、置顶和是否显示套餐标签的设置。
