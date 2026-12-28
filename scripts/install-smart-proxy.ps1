$ErrorActionPreference = 'Stop'

# Installs the per-user GitHub Smart Proxy used by normal Edge browsing.
# No administrator rights are needed. It changes only:
#   HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\AutoConfigURL
#   HKCU\Software\Microsoft\Windows\CurrentVersion\Run\GitHubSmartProxy
# The original values are backed up before the first install.

$projectRoot = Split-Path -Parent $PSScriptRoot
$sourceDir = Join-Path $projectRoot 'src'
$source = Join-Path $sourceDir 'smart-proxy.js'
$sourceLib = Join-Path $sourceDir 'lib.js'
$state = Join-Path $env:LOCALAPPDATA 'GitHubSmartProxy'
$installed = Join-Path $state 'smart-proxy.js'
$installedLib = Join-Path $state 'lib.js'
$launcher = Join-Path $state 'start-hidden.vbs'
$backupPath = Join-Path $state 'registry-backup.json'
$inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runName = 'GitHubSmartProxy'
$pacUrl = 'http://127.0.0.1:17890/proxy.pac'

function Get-ProxyStatus {
    try {
        $raw = & curl.exe --noproxy '*' -sS --max-time 2 'http://127.0.0.1:17890/status' 2>$null
        if ($LASTEXITCODE -eq 0 -and $raw) {
            return (($raw -join "`n") | ConvertFrom-Json)
        }
    }
    catch { }
    return $null
}

try {
    if (-not (Test-Path -LiteralPath $source) -or -not (Test-Path -LiteralPath $sourceLib)) {
        throw "Source files were not found under $sourceDir"
    }

    $nodeCommand = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $nodeCommand) {
        $fallbacks = @(
            (Join-Path $env:ProgramFiles 'nodejs\node.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\nodejs\node.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\devtools\nodejs\node.exe')
        )
        $nodeExe = $fallbacks | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $nodeExe) {
            throw 'Node.js was not found. Install Node.js 18+ or update the node path in the launcher.'
        }
    }
    else {
        $nodeExe = $nodeCommand.Source
    }

    New-Item -ItemType Directory -Path $state -Force | Out-Null

    # Stop only our own previously running proxy (verified by command line).
    $oldStatus = Get-ProxyStatus
    if ($oldStatus -and $oldStatus.ok -and $oldStatus.pid) {
        $oldProc = Get-CimInstance Win32_Process -Filter ("ProcessId=" + [int]$oldStatus.pid) -ErrorAction SilentlyContinue
        if ($oldProc -and $oldProc.CommandLine -match 'smart-proxy\.js') {
            Stop-Process -Id ([int]$oldStatus.pid) -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 700
        }
    }

    $listener = Get-NetTCPConnection -LocalPort 17890 -State Listen -ErrorAction SilentlyContinue
    if ($listener) {
        throw ('Port 17890 is already in use by PID ' + (($listener | Select-Object -First 1).OwningProcess) + '. Refusing to kill an unknown process.')
    }

    Copy-Item -LiteralPath $source -Destination $installed -Force
    Copy-Item -LiteralPath $sourceLib -Destination $installedLib -Force

    # Preserve the user's original Internet Settings and Run value once.
    if (-not (Test-Path -LiteralPath $backupPath)) {
        $current = Get-ItemProperty -LiteralPath $inet
        $oldRun = $null
        try { $oldRun = (Get-ItemProperty -Path $runKey -Name $runName -ErrorAction Stop).$runName } catch { }
        $backup = [ordered]@{
            createdAt   = (Get-Date).ToString('o')
            AutoConfigURL = $current.AutoConfigURL
            ProxyEnable = $current.ProxyEnable
            ProxyServer = $current.ProxyServer
            ProxyOverride = $current.ProxyOverride
            RunValue = $oldRun
        }
        ($backup | ConvertTo-Json) | Set-Content -LiteralPath $backupPath -Encoding UTF8
        Write-Host ('[install] backed up original proxy settings to ' + $backupPath)
    }

    # Hidden launcher. UTF-16LE with BOM lets Windows Script Host handle
    # non-ASCII user-profile paths correctly.
    $vbs = @(
        'Set sh = CreateObject("WScript.Shell")',
        ('sh.Run """' + $nodeExe + '"" ""' + $installed + '""", 0, False')
    ) -join "`r`n"
    Set-Content -LiteralPath $launcher -Value $vbs -Encoding Unicode

    # Start automatically at user logon.
    if (-not (Test-Path $runKey)) { New-Item -Path $runKey -Force | Out-Null }
    $runCommand = '"' + (Join-Path $env:SystemRoot 'System32\wscript.exe') + '" "' + $launcher + '"'
    Set-ItemProperty -Path $runKey -Name $runName -Value $runCommand

    # Start now, hidden.
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') -ArgumentList ('"' + $launcher + '"') -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds(12)
    $status = $null
    do {
        Start-Sleep -Milliseconds 500
        $status = Get-ProxyStatus
    } while ((-not $status -or -not $status.ok) -and (Get-Date) -lt $deadline)
    if (-not $status -or -not $status.ok) {
        throw 'The proxy did not respond on http://127.0.0.1:17890/status. Check ' + (Join-Path $state 'proxy.log')
    }

    # Point WinINET / Edge / Chrome at the loopback PAC.
    Set-ItemProperty -LiteralPath $inet -Name 'AutoConfigURL' -Value $pacUrl

    # Tell WinINET that settings changed so running browsers pick it up.
    $refreshCode = @'
using System;
using System.Runtime.InteropServices;
public static class GitHubSmartProxyWinInetRefresh {
    [DllImport("wininet.dll", SetLastError = true)]
    private static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);
    public static void Run() {
        InternetSetOption(IntPtr.Zero, 39, IntPtr.Zero, 0);
        InternetSetOption(IntPtr.Zero, 37, IntPtr.Zero, 0);
    }
}
'@
    if (-not ('GitHubSmartProxyWinInetRefresh' -as [type])) {
        Add-Type -TypeDefinition $refreshCode
    }
    [GitHubSmartProxyWinInetRefresh]::Run()

    Write-Host ('[install] proxy running: PID ' + $status.pid + ' on 127.0.0.1:17890')
    Write-Host ('[install] PAC URL set: ' + $pacUrl)
    Write-Host ('[install] installed runtime: ' + $installed)
    Write-Host '[install] done. Open or refresh GitHub in normal Edge; other websites bypass the proxy.'
}
catch {
    Write-Error ('Install failed: ' + $_.Exception.Message)
    exit 1
}
