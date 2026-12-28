---
name: github-smart-proxy
description: 在 Windows 电脑上解决 GitHub 卡顿、打不开、加载超时或登录慢。使用用户级 PAC + 本机 Node.js 智能分流器，只对 GitHub 相关域名实时选线并自动切换；也包含无需后台进程的独立 Edge 快捷方式备用模式。不需要管理员权限，不改系统 DNS 或 hosts。
---

# GitHub Smart Proxy — AI 操作手册

## 适用场景

- 用户抱怨普通浏览器访问 GitHub 很慢、卡住、时好时坏，或登录页加载超时。
- 目标系统：Windows 10/11，已安装 Microsoft Edge 或 Google Chrome、Node.js 18+、系统自带 `curl.exe`。
- 仓库根目录记为 `<repo-root>`；运行状态目录为 `%LOCALAPPDATA%\GitHubSmartProxy`。不要把文档中的占位路径当成固定路径。

## 安全与合规边界

- **不要**索取、代输或读取用户的 GitHub 密码、验证码、两步验证码、passkey、Cookie 或浏览器配置。
- 本工具只做本地线路分流，不安装根证书，不做 TLS 中间人，不读取 HTTPS 内容；不要为了“绕过”而修改成抓取或解密用户流量。
- 只为 GitHub 相关白名单域名走本地代理，不要把它改成开放代理，不要把监听地址从 `127.0.0.1` 改成公网地址。
- 不自动点击 UAC；本方案不需要管理员权限。不要改系统 DNS、hosts、路由器、防火墙。
- 不把日志、浏览器配置目录、`registry-backup.json`、Cookie 或令牌发到公开 Issue；用户应自行确认使用行为符合当地法律、单位网络制度和 GitHub 条款。
- `raw.githubusercontent.com`、`gist.github.com` 等域名在部分网络会被单独重置；不要用未知根证书、TLS 中间人或不可信第三方镜像来“修复”它们。

## 日常模式：普通 Edge / Chrome 自动生效

### 1. 先检查是否已安装且正常

```powershell
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue).AutoConfigURL
```

正常状态：

- 返回 JSON 含 `"ok": true`、`pid`、`port: 17890`；
- `routes` 中有 `github.com` 且 `"healthy": true`；
- `AutoConfigURL` 为 `http://127.0.0.1:17890/proxy.pac`。

如果已安装且状态正常，让用户**直接刷新或重开 GitHub 标签页**，不要重新安装或叠加 hosts/DNS 修改。旧标签页可能保留旧连接，关闭后重开即可。

### 2. 状态不正常时启动

```powershell
Start-Process -FilePath "$env:LOCALAPPDATA\GitHubSmartProxy\start-hidden.vbs" -WindowStyle Hidden
Start-Sleep -Seconds 2
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
```

启动器不存在或不响应时，重新安装/更新（普通用户 PowerShell，不要管理员）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repo-root>\scripts\install-smart-proxy.ps1"
```

安装脚本会备份原 `AutoConfigURL`、`ProxyEnable`、`ProxyServer`、`ProxyOverride`，复制运行代码到 `%LOCALAPPDATA%\GitHubSmartProxy`，登记隐藏登录自启，并设置当前用户 PAC。若端口 `17890` 被未知进程占用，脚本会拒绝继续；不要杀未知进程，先让用户确认占用者。

### 3. 验证是否真的生效

```powershell
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
Start-Process 'https://github.com/'
```

观察：

- 浏览器窗口标题出现 GitHub 页面标题；
- `/status` 的 `tunnels` 或 `byHost.github.com` 因这次访问增加；
- 访问非 GitHub 网站（如 `https://example.com/`）时，`byHost` 不应出现 `example.com`。

注意：用 `curl.exe` 默认直接测 GitHub 不会经过系统 PAC；要测本地代理可显式加 `--proxy http://127.0.0.1:17890 --noproxy ''`。

## 卸载与回退

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repo-root>\scripts\uninstall-smart-proxy.ps1"
```

脚本只停止命令行含 `smart-proxy.js` 的本项目进程，删除本项目自启项，从 `%LOCALAPPDATA%\GitHubSmartProxy\registry-backup.json` 恢复原代理设置。日志和备份留在该目录，确认不再需要后可手动删除。

## 备用模式：独立 Edge 快捷方式（零后台进程）

当用户不想常驻后台、日常模式不可用或需要独立窗口时：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repo-root>\scripts\New-GitHubFastLogin.ps1"
```

- 使用独立配置 `%LOCALAPPDATA%\GitHubFastLogin\edge-profile`，不碰用户日常 Edge；
- 现场测速后用 `--host-resolver-rules` 固定登录相关域名；
- 如果专用窗口已开着，新线路不会生效；让用户先关闭该专用窗口再打开快捷方式，不要杀用户日常浏览器；
- 看到 `Forbidden · GitHub`、`Access denied`、错误页或长时间空白时不要谎报成功；等 1–3 分钟再试或重跑脚本换线路。

## 排障顺序

1. 看 `/status` 是否 `ok: true`；看 `AutoConfigURL` 是否存在；看 `%LOCALAPPDATA%\GitHubSmartProxy\proxy.log` 最近的 `route`/`no healthy`/`tcp connect failed`。
2. 状态正常但页面仍卡：关闭旧标签页重开或重启 Edge；确认代理计数增加；不要把 DNS/hosts 改动叠加回来。
3. 某域名 `ip: null`：当前没有通过 HTTPS 验证的候选 IP，代理已回退直连。等 1–3 分钟再试，不要高频刷新；`raw.githubusercontent.com` 与 `gist.github.com` 是已知域名级限制。
4. 端口冲突：用 `Get-NetTCPConnection -LocalPort 17890 -State Listen` 查占用者；不要自动杀未知进程。
5. 跑仓库检查：`npm test`、`npm run check`；修改过 PowerShell 时用 Windows PowerShell 解析器检查语法。

## 关键文件

| 路径 | 作用 |
| --- | --- |
| `src/lib.js` | 域名白名单、探测策略、候选地址池、PAC 生成 |
| `src/smart-proxy.js` | 本机代理与状态服务（只监听 `127.0.0.1`） |
| `scripts/install-smart-proxy.ps1` | 安装/更新日常模式并备份设置 |
| `scripts/uninstall-smart-proxy.ps1` | 卸载并恢复原设置 |
| `scripts/New-GitHubFastLogin.ps1` | 备用独立 Edge 快捷方式 |
| `README.md` / `README.zh-CN.md` | 面向用户的完整说明 |
| `SECURITY.md` | 安全模型与私下报告方式 |

更多用户文档见仓库根目录 `README.md`、`docs/architecture.md`、`docs/troubleshooting.md`。
