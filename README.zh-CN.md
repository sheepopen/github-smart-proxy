# GitHub Smart Proxy（GitHub 智能分流器）

[English](README.md) | [简体中文](README.zh-CN.md)

一个**按当前用户运行**的 Windows 小工具：当 GitHub 的部分线路变慢、被限速或暂时不可达时，让普通浏览器访问 GitHub 更稳定。

它由两部分组成：**只监听本机的 PAC 代理** + **实时 HTTPS 线路探测**。你照常使用 Edge 或 Chrome；只有 GitHub 相关域名会交给本机助手挑选当前可用的 IP，连接失败时自动换线路，其它网站全部直连。

![通过本地代理加载的 GitHub 登录页](docs/assets/login-page.png)

## 特点

- **普通浏览器直接生效**：不需要专用窗口，不改系统 DNS，不改 hosts。
- **按域名分流**：PAC 只把 GitHub 相关域名交给 `127.0.0.1`，其它流量为 `DIRECT`。
- **先验证再使用**：候选 IP 要通过 HTTPS、证书校验、状态码和小块正文/大小检查才会被选中。
- **自动故障切换**：TCP 连接失败时立刻作废该线路并重新探测其它 IP。
- **并发合并**：浏览器同时打开很多连接时，同一域名只测一次，避免重复请求。
- **按用户、可回退**：不需要管理员权限，不装根证书，不做 TLS 中间人；卸载脚本会恢复原代理配置。
- **零第三方依赖**：运行时只需 Node.js 内置模块；PowerShell 脚本短小可审计。
- **可选备用模式**：不想常驻后台时，可创建一个独立的 Edge 快捷方式窗口。

## 工作原理

```text
普通 Edge / Chrome
       │ 读取当前用户的 Internet Settings -> AutoConfigURL
       ▼
http://127.0.0.1:17890/proxy.pac
       │ GitHub 域名  -> PROXY 127.0.0.1:17890; DIRECT
       │ 其它域名     -> DIRECT（完全不进入本机代理）
       ▼
GitHub Smart Proxy（Node.js，仅监听本机回环地址）
       │ 收集候选 IP，HTTPS 实测，缓存可用线路 90 秒
       │ TCP 失败自动切换；全部不可用时回退系统 DNS 直连
       ▼
浏览器 ⇄ GitHub：TLS 端到端加密隧道
```

代理只接受发往白名单内 GitHub 相关域名、443 端口的 `CONNECT` 请求；它只转发密文，不解密、不查看、不修改 HTTPS 内容。详见 [docs/architecture.md](docs/architecture.md)。

## 环境要求

- Windows 10 或 Windows 11
- Microsoft Edge 或 Google Chrome（遵循 Windows 当前用户 PAC 设置的浏览器）
- Node.js 18 或更新版本（已在 Node.js 26 上测试）
- 系统自带的 `curl.exe`（安装脚本用它检查本地状态）
- Windows PowerShell 5.1 或 PowerShell 7

v0.1.0 的安装脚本只支持 Windows。代理核心逻辑是普通 Node.js，但按用户集成 PAC 的部分是 Windows 专用。

## 安装

先阅读脚本，再用**普通用户**的 PowerShell 运行，不要用管理员身份：

```powershell
git clone https://github.com/sheepopen/github-smart-proxy.git
cd github-smart-proxy
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-smart-proxy.ps1
```

安装脚本只改当前用户的以下内容：

| 项目 | 值 |
| --- | --- |
| Internet Settings | `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\AutoConfigURL` → `http://127.0.0.1:17890/proxy.pac` |
| 登录后自启 | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\GitHubSmartProxy` → 隐藏的 `wscript.exe` 启动器 |
| 运行文件 | `%LOCALAPPDATA%\GitHubSmartProxy\`（`smart-proxy.js`、`lib.js`、隐藏启动器、备份、日志） |

安装前会把原来的 `AutoConfigURL`、`ProxyEnable`、`ProxyServer`、`ProxyOverride` 以及可能存在的同名 Run 值备份到 `%LOCALAPPDATA%\GitHubSmartProxy\registry-backup.json`。

### 验证

```powershell
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
```

正常时会看到 `"ok": true`、`pid`、`"port": 17890`，并且 `routes` 里有 `github.com`、`"healthy": true`。然后直接用普通 Edge/Chrome 打开或刷新 <https://github.com/>。如果旧标签页仍卡住，关闭该标签页重新打开，或重启浏览器。

查看注册表值：

```powershell
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings').AutoConfigURL
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').GitHubSmartProxy
```

### 卸载 / 回退

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall-smart-proxy.ps1
```

卸载脚本会停止本项目的代理进程、删除自启项、恢复原来保存的代理设置并通知 WinINET 刷新。日志和备份仍留在 `%LOCALAPPDATA%\GitHubSmartProxy\`，确认不需要后可手动删除该目录。

### 更新

拉取新代码后重新运行安装脚本即可。脚本会停止旧进程、替换运行副本，并保留最初的设置备份。

## 可选：独立 Edge 快捷方式（后台零进程）

如果不想常驻后台、想用独立浏览器配置，或只需要快速打开登录页：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\New-GitHubFastLogin.ps1
```

它会创建桌面快捷方式 **GitHub 快速登录**，特点：

- 使用独立 Edge 配置 `%LOCALAPPDATA%\GitHubFastLogin\edge-profile`，不影响日常 Edge 和标签页；
- 用 Chromium 的 `--host-resolver-rules` 固定 `github.com`、`github.githubassets.com`、`avatars.githubusercontent.com` 的线路；
- 创建前现场测速，并复测确认线路稳定。

如果这个专用窗口已经打开，关闭它再重新双击快捷方式，新线路才会生效。

## 测试与检查

```powershell
npm test
npm run check
```

测试覆盖域名白名单、各域名探测策略、候选 IP 排序与去重、`CONNECT` 解析、PAC 路由函数。CI 会在 Node.js 18 和 22 上运行测试，并在 Windows 上检查 PowerShell 脚本语法。

## 已知限制与排障

- **它不是 VPN，也不绕过认证、加密或访问控制**，只是从直连线路中挑选当前可用的 IP。
- **有些网络按域名/SNI 干扰。** 实测中 `raw.githubusercontent.com` 和 `gist.github.com` 会被重置，即使同一 CDN 地址上的其它域名能通；换 IP 也无效。GitHub 主站页面、API、头像、静态资源、`codeload.github.com` 代码包下载可以正常工作，但 Raw 直链和 Gist 页面在该类网络下可能仍然打不开。
- 如果 `github.com` 的所有候选线路都暂时不可用，代理会回退到系统 DNS 直连。建议等 1–3 分钟再试，不要短时间疯狂刷新，以免触发 GitHub 的临时限流。
- 如果本地代理没有运行，PAC 仍会尝试本地代理，失败后按 `DIRECT` 直连，不会把网络完全断掉。
- 不遵循 Windows 当前用户 PAC 的程序不会自动经过代理，例如默认情况下的命令行 `curl`、或使用独立代理设置的 Firefox。
- 默认线路缓存 90 秒；手动运行代理时可通过环境变量 `GITHUB_SMART_PROXY_TTL_MS` 调整。并发探测会合并，不会为每个连接重复测速。

更多见 [docs/troubleshooting.md](docs/troubleshooting.md)。

## 安全与隐私

- 只监听 `127.0.0.1:17890`。
- 只允许 `CONNECT` 到白名单内 GitHub 相关域名的 443 端口，不是开放代理。
- HTTPS 始终是浏览器到 GitHub 的端到端加密；不安装证书、不做 TLS 中间人、不读取页面内容或凭据。
- 日志只包含时间、域名、选中的 IP、探测状态/耗时和错误原因；不记录 URL 路径、查询参数、Cookie 或请求正文。`proxy.log` 单文件 512KB 自动轮转，只保存在本机。
- 出站连接只用于探测 GitHub 相关域名和候选 IP；没有遥测、账号系统或远程配置。
- 详细威胁模型见 [SECURITY.md](SECURITY.md)。

发现安全问题请按 [SECURITY.md](SECURITY.md) 私下报告，不要公开发布利用细节。

## 合法合规使用

本项目是本地连接与路由辅助工具，面向在部分 GitHub 边缘地址质量不佳的网络中需要稳定访问 GitHub 的用户。它不是用于绕过身份认证、付费、访问控制或法律法规的工具。使用者应自行确保使用行为符合所在地法律法规、所在单位和网络服务商的规章制度，以及 GitHub 的服务条款。软件不保证可用性、速度或特定用途适用性，按 MIT 许可证以“现状”提供，不附带担保。

## 仓库结构

| 路径 | 用途 |
| --- | --- |
| `src/lib.js` | 纯路由策略、候选地址池、PAC 生成与辅助函数 |
| `src/smart-proxy.js` | 本机代理与 PAC/状态服务 |
| `scripts/install-smart-proxy.ps1` | 当前用户安装脚本（自动备份原设置） |
| `scripts/uninstall-smart-proxy.ps1` | 卸载并恢复原设置 |
| `scripts/New-GitHubFastLogin.ps1` | 可选的独立 Edge 快捷方式创建脚本 |
| `tests/lib.test.js` | 基于 Node 内置测试运行器的单元测试 |
| `docs/architecture.md` | 架构与数据流 |
| `docs/troubleshooting.md` | 排障与网络限制说明 |
| `docs/ai-skill/SKILL.md` | 给 AI 编程助手的可移植操作手册 |
| `.github/workflows/ci.yml` | 多版本 Node 测试与 PowerShell 语法检查 |

## 参与贡献

欢迎提交 Issue 和 Pull Request。参与前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。请不要在 Issue 中附带 Cookie、浏览器配置、令牌或未脱敏的状态日志。

## 许可证

[MIT](LICENSE) © 2026 github-smart-proxy contributors
