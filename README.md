# photkey 个人 Scoop 软件源

个人自用 [Scoop](https://scoop.sh) 软件源（Bucket），内置**进程占用时强制更新**机制：在更新或卸载应用前，自动检测并优雅关闭（超时则强制结束）占用应用目录的进程、子进程及 Scoop shim 包装进程，彻底解决应用运行中执行 `scoop update` 报错「进程被占用」的问题。

## 快速开始

### 1. 开启 Scoop 运行中进程放行配置（一次性设置）

官方 Scoop 默认会在执行软件清单（Manifest）钩子之前拦截正在运行的进程；开启此项后，Scoop 会先完成新版本下载与校验，再交由本软件源的 `pre_uninstall` 钩子自动关闭旧进程并无缝替换：

```powershell
scoop config ignore_running_processes true
```

### 2. 添加软件源并安装应用

```powershell
scoop bucket add photkey https://github.com/photkey/bucket

scoop install photkey/arke
scoop install photkey/cliproxyapi
scoop install photkey/sidelight
scoop install photkey/removebg
```

## 收录软件

| 应用名称 | 简介 | 命令 / 入口 | 数据持久化 |
| :--- | :--- | :--- | :--- |
| **arke** | [Arke](https://github.com/Koimsurai/Arke)：基于 Rust 与 GPUI 打造的高性能 Windows 文件资源管理器，响应迅速不卡顿 | 开始菜单 `Arke`、`arke` | `%APPDATA%\Arke` |
| **cliproxyapi** | [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)：将多种 AI CLI 工具封装为兼容 OpenAI / Gemini / Claude / Codex 协议的本地 API 代理服务 | `cli-proxy-api` | `persist\cliproxyapi\config.yaml` |
| **sidelight** | [Sidelight](https://github.com/second-light/Sidelight)：跨平台 Apple 设备侧载工具（合并 GUI 便携版与 CLI），支持增量秒级更新、Wi-Fi 自动续签且 Windows 免装 iTunes | 开始菜单 `Sidelight`、`Sidelight`、`sidelight-cli` | `%APPDATA%\Sidelight` |
| **removebg** | [remove-bg-cli](https://github.com/remove-bg/remove-bg-cli)：remove.bg 官方命令行工具，用于批量自动去除图片背景 | `removebg` | 环境变量 `REMOVE_BG_API_KEY` |

## 强制更新工作原理

1. **先下载、后停机**：借助 `ignore_running_processes = true`，`scoop update` 会先下载新版本并校验 SHA256（下载或校验失败对当前运行中的应用零影响）。
2. **统一停进程脚本**（`scripts/stop-app.ps1`）：在 `pre_uninstall` 阶段自动执行：
   - 仅扫描可执行文件路径位于 `apps\<应用名>\`（包含 `current` 与具体版本目录）下的应用自身进程，**绝不误杀通过文件管理器或启动器打开的其他外部程序**；
   - 自动追踪直接父级 Scoop shim 进程（`shims\*.exe`），并严格排除当前终端及祖先进程，避免误杀终端；
   - 对带窗口的 GUI 进程先发送关闭消息（`CloseMainWindow()`）等待最多 3 秒以保存状态，超时或无窗口进程再执行 `Stop-Process -Force`；
   - 等待所有目标进程与 shim 进程退出并释放文件句柄后，由 Scoop 顺利完成新版替换（更新后保持停止状态，不自动重启）。
3. **全命令自动生效**：原生 `scoop update <应用名>`、`scoop update *`、`scoop update -f <应用名>` 与 `scoop uninstall <应用名>` 均自动生效。

## 新增软件指南

在 `bucket/<应用名>.json` 中加入以下两段钩子即可自动获得强制更新能力：

```json
"post_install": [
    "if (-not (get_config IGNORE_RUNNING_PROCESSES)) {",
    "    warn \"提示：请运行 'scoop config ignore_running_processes true'，以支持在 $app 运行时自动关闭进程并强制更新。\"",
    "}"
],
"pre_uninstall": [
    "$stopScript = if ($bucket) { \"$bucketsdir\\$bucket\\scripts\\stop-app.ps1\" } elseif ($install.url -and (Test-Path $install.url)) { Join-Path (Split-Path (Split-Path $install.url -Parent) -Parent) 'scripts\\stop-app.ps1' }",
    "if ($stopScript -and (Test-Path $stopScript)) { & $stopScript -AppDir (Split-Path $dir -Parent) -AppName $app }"
]
```

## 本地维护命令

```powershell
.\bin\checkver.ps1             # 检查上游最新版本
.\bin\checkver.ps1 -u          # 自动更新软件清单版本号与哈希
.\bin\checkhashes.ps1          # 校验软件清单下载哈希
.\bin\formatjson.ps1           # 按 Scoop 规范格式化 JSON
.\bin\test.ps1                 # 运行 Pester 规范与单元测试
```
