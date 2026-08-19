---
name: quota-widget
description: 管理 Windows 桌面上的 Codex 额度悬浮窗。用户要求打开、显示、关闭、刷新或诊断 Codex/ChatGPT 周额度小组件时使用。
---

# Codex 额度悬浮窗

只管理此插件附带的本地 Windows 小组件。不要读取或输出 Codex 的认证文件、令牌或邮箱。

脚本均位于 `${PLUGIN_ROOT}/scripts/`。在 Windows PowerShell 中执行：

- 打开或显示窗口：`powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "${PLUGIN_ROOT}/scripts/start-widget.ps1" -ShowIfRunning -PassThru`
- 立即刷新：`powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "${PLUGIN_ROOT}/scripts/refresh-widget.ps1"`
- 关闭窗口：`powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "${PLUGIN_ROOT}/scripts/stop-widget.ps1"`
- 诊断：`powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "${PLUGIN_ROOT}/scripts/diagnose-widget.ps1"`

启动和刷新操作是幂等的。套餐标签可以在托盘菜单中显示或隐藏，不会修改账号数据。诊断失败时，报告脚本输出并建议用户确认 Codex 已登录 ChatGPT；不要代替用户启动登录流程。
