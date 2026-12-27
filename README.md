# photkey's Personal Scoop Bucket

个人自用 [Scoop](https://scoop.sh) Bucket，内置**进程占用时强制更新**机制：在更新或卸载应用前，自动检测并优雅关闭（超时则强制结束）占用应用目录的进程、子进程及 Scoop shim 包装进程，避免出现「进程被占用」导致更新失败。

## 快速开始

### 1. 开启 Scoop 运行中进程放行配置（一次性设置）

官方 Scoop 会在执行 Manifest 钩子之前检查进程占用；开启此项后，Scoop 会先完成新版本下载与校验，再交由本 Bucket 的 `pre_uninstall` 钩子自动关闭旧进程并无缝替换：

```powershell
scoop config ignore_running_processes true
```

### 2. 添加 Bucket 并安装软件

```powershell
scoop bucket add mybucket https://github.com/photkey/scoop-bucket

scoop install mybucket/cliproxyapi
scoop install mybucket/sidelight
scoop install mybucket/removebg
```

## 收录软件

| 应用 | 说明 | 命令 / 入口 | 数据持久化 |
| :--- | :--- | :--- | :--- |
| **cliproxyapi** | [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) 本地多协议 AI CLI 代理服务 | `cli-proxy-api` | `persist\cliproxyapi\config.yaml` |
| **sidelight** | [Sidelight](https://github.com/second-light/Sidelight) Apple 设备侧载工具（GUI + CLI 合并包） | 开始菜单 `Sidelight`、`Sidelight`、`sidelight-cli` | `%APPDATA%\Sidelight` |
| **removebg** | [remove-bg-cli](https://github.com/remove-bg/remove-bg-cli) remove.bg 命令行抠图工具 | `removebg` | 环境变量 `REMOVE_BG_API_KEY` |

## 强制更新工作原理

1. **先下载、后停机**：借助 `ignore_running_processes = true`，`scoop update` 会先下载新版并校验 SHA256（下载失败零影响）。
2. **统一停进程脚本**（`scripts/stop-app.ps1`）：在 `pre_uninstall` 阶段自动执行：
   - 扫描可执行路径位于 `apps\<app>\`（含 `current` 和具体版本目录）的所有进程及其派生子进程；
   - 追踪直接父级 Scoop shim 进程（`shims\*.exe`），绝不误伤当前终端及祖先进程；
   - 对 GUI 进程先发送 `CloseMainWindow()` 等待最多 3 秒优雅保存退出，超时或无窗口进程直接 `Stop-Process -Force`；
   - 等待所有目标进程与 shim 进程退出并释放文件句柄后，由 Scoop 完成替换（更新后保持停止，不自动重启）。
3. **跨命令生效**：原生 `scoop update <app>`、`scoop update *`、`scoop update -f <app>` 与 `scoop uninstall <app>` 均自动生效。

## 新增软件指南

在 `bucket/<app>.json` 中加入以下两段钩子即可自动获得强制更新能力：

```json
"post_install": [
    "if (-not (get_config IGNORE_RUNNING_PROCESSES)) {",
    "    warn \"Tip: Run 'scoop config ignore_running_processes true' to allow forced updates while $app is running.\"",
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
.\bin\checkver.ps1 -u          # 自动更新 Manifest 版本与哈希
.\bin\checkhashes.ps1          # 校验 Manifest 哈希
.\bin\formatjson.ps1           # 按 Scoop 规范格式化 JSON
.\bin\test.ps1                 # 运行 Pester 规范与单元测试
```
