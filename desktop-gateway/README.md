# desktop-gateway —— 把手机端内置网关的 Go 行为搬到桌面

`workbuddy-agent-apk` 的网关是 `workbuddy2api-panel` 的 Go 源码交叉编译成 `libwb2api.so`
（cgo / `GOOS=android` / `-tags timetzdata`）后由 App 当子进程托管。二进制是 Android ELF，
**没法直接搬到 Windows/macOS/Linux 上跑**；能搬的是"同一份源码 + 同一批补丁"。

上游 `linguo2625469/workbuddy2api-panel` 已于 2026-10-21 停止维护（`73a7560`），而手机端
那份网关是**打过补丁的**私有副本（作者只发 APK，不发 Go 源码）。本目录把这批补丁重新实现
成可复现的补丁集：**基线 = 上游 73a7560，补丁 = 手机端已记录的四类改动**。

## 为什么按"补丁"而不是"整棵源码"

- 上游仓库是 MIT，整棵拷贝会让本仓库同时维护一份 210 文件的 Go 代码，且与本仓库
  「不存放 Go 源码 / 大体积二进制」的既有约定冲突；
- 补丁能一眼看出**改了手机端的哪些行为**，出问题能逐条回退；
- 上游源码在 GitHub 与本地都可得，`build-desktop.ps1` 会自动取基线校验并打补丁。

## 十四个补丁（前四个对齐手机端 CHANGELOG，其余是桌面端修复/增强）

| 补丁 | 手机端来源 | 内容 |
|---|---|---|
| `0001` 凭证导出 | 3.13.4（issue #3）+ 面板早期实现 | `GET /panel/api/accounts/export`、`GET /panel/api/accounts/{uid}/export`；元素与 `auths/workbuddy-*.json` 同构（嵌套形 auth/account + realm；`device_token` 仅非空时输出）；批量带 `Content-Disposition: workbuddy-accounts-<yyyyMMdd-HHmmss>.json` 与 `X-Exported-Count` / `X-Skipped-Count`；面板加「导出 / 导出全部」按钮（`download()` 走 fetch+blob，因为 api_key 在 localStorage，`<a href>` 带不上 Authorization 头） |
| `0002` 导入兼容 | 3.11.2 | `import/cockpit` 新增 `parseImportAccounts`：兼容 cockpit 扁平数组、面板单账号对象、面板批量嵌套数组；`expiresAt` 秒→毫秒归一；`realm` / `enterpriseId` / `device_token` 落盘；导入循环显式 realm 优先 |
| `0003` DSH 指纹改写 | 3.10.2 / 3.11.1 | `sanitizeRewrites` 增加四条最小改写（`running on`→`running within`、`via …Web GUI`→`through`、`that means this GUI`→`which means`、`Relative paths resolve from`→`against`），预检串同步扩充。上游按整段逐字拦截，改一个词即不再命中，语义不变 |
| `0004` 取证落盘 | 3.10.2 | `ErrContentBlocked` 时把出站 body 原样落到 `<state 同目录>/content-blocks/`（单份 ≤8 MiB、留 20 份，文件名带纳秒保证按名排序=按时间排序）；新增 `logging.content_block_dump_enabled/_max_mb/_keep`（缺省 true/8/20，改动需重启） |
| `0005` 本机免密 / 一键登录 | 桌面端新增 | `allow_localhost_no_key`（缺省 false，边界见下节）+ 面板支持 `#key=` 一次性登录 |
| `0006` 图形外壳 | 桌面端新增 | `wb2api-ui.exe`：窗口启停网关、状态、日志、托盘、API Key 显示/复制、一键打开面板 |
| `0007` 优雅停止 | 桌面端新增 | `-managed` 托管模式：外壳往子进程 stdin 写 `quit` → 走与 Ctrl+C 同一条「Flush 池 → srv.Shutdown」路径（exit 0，日志有 `bye`）；外壳等 8s 才兜底强杀 |
| `0008` 单实例 | 桌面端新增 | 同一账号池目录只允许一个网关（独占锁 `.wb2api.lock`）；同一时刻只允许一个控制台窗口（命名互斥体 + 唤回已有窗口）；启动前探测端口已有网关则拒绝 |
| `0009` 图标 + 托盘 | 桌面端新增 | 内嵌 `icon.ico`（源自 `assets/brand/logo.png`）建立窗口/标题栏/托盘图标；rsrc 生成 exe 文件图标；`-tray`（默认 true）= 启动即收进托盘并弹气泡，`-tray=false` 直接显示窗口 |
| `0010` DSH 指纹改写修复 | 桌面端修复 | 原有四条 DSH 改写**源串==目标串**（空操作），线上照样被 11-128 拦。改为按真实被拦请求体（DSH 0.2.2-rc.5）覆盖 powered by / running on / running within、through / via、which means、in relation to / from 等口径，统一改写；配元测试防「源==目标」与假通过，并用 `WB2API_DUMP` 回放真实被拦请求体验证 |
| `0011` 11-128 触发串实测修复 | 桌面端修复 | 用真实账号逐句探针定位出三类触发（身份句 powered by/on/within/inside、@ 路径段 from、网页端定向段 through + they mean），分别改成一个词后全部 200；预检串补齐；附 `cmd/fingerprint-probe` 单账号探针工具 |
| `0012` 图形界面「导入凭证」| 桌面端增强 | 窗口按钮 + 拖拽 JSON 直接落 `auths\workbuddy-<uid>.json`，**网关没启动也能导入**，因此可以「先备凭证、再启动」；复用面板同一个解析器（嵌套形/扁平形都吃），带路径穿越防护与同 uid 覆盖；另加 `WB2API_UI_IMPORT_ONCE` 调试钩子 |
| `0013` 主界面 API 地址 | 桌面端增强 | API Key 上一行显示 `API 地址：` 只读框 + 「复制」按钮；值由 `listen` 推导成 `http://host:port/v1`（通配地址→127.0.0.1）；窗口 800x600→800x640，下方行顺延；`TestAPIBaseURL` 覆盖 8 种写法 |
| `0014` 导入对话框修复 + CLI | 桌面端修复 | r1 的 `unsafePointer(any)` 传的是接口头地址→`GetOpenFileNameW` 静默 FALSE；改为 `unsafe.Pointer(&ofn)`、`[]uint16` 缓冲 + `KeepAlive`、失败记 `CommDlgExtendedError`、UI 线程同步弹框。另加 `-import <json>` 命令行入口（0/2/1 退出码），既是脚本入口也让导入逻辑脱离 GUI 可测 |

`0003` 只改「不被误拦」，`0004` 只负责「万一又被拦，留下可二分的现场」——两者配套才等于手机端
那套防误报机制（手机端另有离线工具 `cmd/fingerprint-probe -body-file … -bisect`，本目录未包含）。

## 用法

```powershell
# 1) 编出桌面版 exe（默认从 ..\workbuddy2api-panel 取基线，校验必须停在 73a7560）
pwsh .\build-desktop.ps1

# 指定源码/输出目录，跳过测试
pwsh .\build-desktop.ps1 -SourceRoot D:\src\workbuddy2api-panel -OutDir .\dist -SkipTest

# 2) 与仍在跑的手机端做契约比对（拿手机当 oracle）
pwsh .\verify-desktop.ps1 -LocalUrl http://127.0.0.1:7863 -LocalKey <本机api_key> `
                          -PhoneUrl http://192.168.1.4:7863 -PhoneKey <手机api_key>
```

产物是单文件 `wb2api-panel.exe`（Windows；其它平台直接 `go build ./cmd/server`）。
首次运行会在当前目录生成推荐配置，按上游文档改 `listen` / `api_key` / `auth_dir` 即可。

## 图形外壳：`wb2api-ui.exe`

控制台版一关窗口进程就没了，而网关是常驻服务（签到 / 保活 / 余额刷新）。`build-desktop.ps1`
会额外产出 `wb2api-ui.exe`（`-H windowsgui`，双击不出黑窗口），它是同一份代码的 Windows 外壳：

| 能力 | 说明 |
|---|---|
| 启动 / 停止网关 | 网关作为**隐藏子进程**跑（自身 exe + `-config`，`CREATE_NO_WINDOW`），与命令行启动同一份配置、同一个工作目录。停止是**优雅退出**：stdin 写 `quit` → 池落盘 → `srv.Shutdown`（5s），超时才强杀 |
| 状态 | 每 2s 轮询 `/healthz`：运行中 / 已停止、可用账号数、监听地址、运行时长 |
| 日志 | 最近 200 行实时显示，同时写入 `gateway.log` |
| 最小化 / 关窗 | 都只**收进托盘**（关窗不杀网关）；托盘双击唤回窗口，右键：显示 / 启动 / 停止 / 退出 |
| API Key | 界面上直接显示（只读、可选中）+「复制」按钮，不用再去翻 config.json |
| 打开面板 | 浏览器打开 `/panel/#key=<api_key>`，**点一下直接进面板**，不弹密钥框 |

启动方式：双击 `wb2api-ui.exe`；或 `wb2api-ui.exe -ui -config <path>`。
带任何其它参数（如 `-config`）时仍是命令行模式，脚本/服务托管不受影响。

> 实现注记：`runUI` 里必须 `runtime.LockOSThread()` —— Win32 的窗口创建、`SetTimer` 与消息循环
> 要在同一条 OS 线程上，否则症状是「窗口出来了但鼠标键盘全无反应」（调试时实测复现过）。

## 本机免 api_key（可选）

不想用 key 也能在**同一台机器**上访问面板/接口时，把配置打开：

```json
{ "api_key": "你的key", "allow_localhost_no_key": true }
```

两条边界是硬编码的（`httpauth.AllowLoopbackNoAuth`），防止顺手把口子开大：

- **带了 `Authorization` 头就不豁免** —— 否则 key 写错也会被放行，用户永远不知道自己填错了；
- **带 `X-Forwarded-For` / `X-Real-IP` / `Forwarded` / `CF-Connecting-IP` 就不算本机** ——
  同机反代（nginx/caddy 回源 127.0.0.1）会把 RemoteAddr 变成回环，不设这道闸等于全网免鉴权。

不改这个开关也能正常用：图形外壳会显示 key 并支持 `#key=` 一键登录。
面板侧的一次性登录：URL 里带 `#key=<api_key>` 即可，前端存进 localStorage 后立刻
`history.replaceState` 抹掉 hash（明文密钥不留在地址栏 / 历史 / 截图里）。
## 实测对齐（2026-12-08，对 `192.168.1.4:7863` 逐项核对）

| 项 | 手机端 | 本补丁集 |
|---|---|---|
| 批量导出 body | 数组，元素键 `auth{accessToken,refreshToken,expiresAt,domain,realm}` + `account{uid,enterpriseId,nickname}` | 一致 |
| 批量导出文件名 | `workbuddy-accounts-20261208-143430.json` | 一致（同格式） |
| 导出计数头 | `X-Exported-Count` / `X-Skipped-Count` | 一致 |
| 单账号导出 | 对象，`workbuddy-<uid>.json`，无计数头 | 一致 |
| 嵌套形导入 | `imported=1/2, skipped=0` | 一致（补丁前后：400 / 全跳过） |
| `content_block_dump_*` 配置 | 存在于 `/panel/api/config` | 一致（默认值 8 MiB / 20 份） |
| 契约自动比对 | — | `verify-desktop.ps1` 实测 **15/15 一致** |

## 仍然存在的差异（不在本目录范围内）

- **路由面**：手机端没有 `credit_history`、`compensation*`（那是上游 fork 后来加的），桌面版
  （= 73a7560）**有**这些接口与对应 UI。属于"桌面版多出来的功能"，不影响兼容。
- **前端整体**：手机端 `app.js` 比上游少 546 行（无积分历史 / 补偿 UI）。本补丁只搬导出相关
  ~100 行，其余保持上游原样。
- **构建参数**：手机端 cgo + bionic + `timetzdata` + 16 KB 页对齐；桌面版 `CGO_ENABLED=0`，
  走系统 DNS/证书/时区。行为差异只在极端环境（无 `/etc/resolv.conf` 等）出现。
- **上游随时可能再收紧**：手机端补丁是"绕开逐字匹配"，不是协议级兼容。作者后续版本若再加
  指纹改写，本目录需要同步跟进（补丁是线性文本，冲突时手工 rebase 即可）。

## 安全

- 导出响应是**明文 access / refresh token**：只落用户自己选的文件，不要贴日志、不要进共享目录。
- 本补丁不改变鉴权模型：导出与其它 `/panel/api/*` 同用 Bearer `api_key`，未鉴权一律 401。
- `listen` 默认仍是 `:7863`（全网卡）。要暴露到局域网就务必设强 `api_key`，公网必须叠反代 + TLS。

## 许可

基线源码 MIT（`linguo2625469/workbuddy2api-panel`，其上游 `Sliverkiss/workbuddy2api` 已删库）。
本目录的补丁同样以 MIT 提供，见仓库根 `LICENSE`。
