$ErrorActionPreference = 'Stop'

# Stops the per-user GitHub Smart Proxy and restores the Internet Settings /
# Run values saved by install-smart-proxy.ps1. No administrator rights needed.

$state = Join-Path $env:LOCALAPPDATA 'GitHubSmartProxy'
$backupPath = Join-Path $state 'registry-backup.json'
$launcher = Join-Path $state 'start-hidden.vbs'
$inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runName = 'GitHubSmartProxy'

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
    $status = Get-ProxyStatus
    if ($status -and $status.ok -and $status.pid) {
        $proc = Get-CimInstance Win32_Process -Filter ("ProcessId=" + [int]$status.pid) -ErrorAction SilentlyContinue
        if ($proc -and $proc.CommandLine -match 'smart-proxy\.js') {
            Stop-Process -Id ([int]$status.pid) -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 500
            Write-Host ('[uninstall] stopped proxy PID ' + $status.pid)
        }
    }
    else {
        Write-Host '[uninstall] proxy was not running'
    }

    if (Test-Path -LiteralPath $runKey) {
        Remove-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue
        Write-Host '[uninstall] removed logon auto-start entry'
    }

    if (Test-Path -LiteralPath $backupPath) {
        $backup = Get-Content -LiteralPath $backupPath -Raw | ConvertFrom-Json
        foreach ($name in @('AutoConfigURL', 'ProxyServer', 'ProxyOverride')) {
            $value = $backup.$name
            if ($null -eq $value -or [string]::IsNullOrEmpty([string]$value)) {
                Remove-ItemProperty -LiteralPath $inet -Name $name -ErrorAction SilentlyContinue
            }
            else {
                Set-ItemProperty -LiteralPath $inet -Name $name -Value ([string]$value)
            }
        }
        if ($null -ne $backup.ProxyEnable) {
            Set-ItemProperty -LiteralPath $inet -Name 'ProxyEnable' -Value ([int]$backup.ProxyEnable)
        }
        if ($backup.RunValue) {
            if (-not (Test-Path -LiteralPath $runKey)) { New-Item -Path $runKey -Force | Out-Null }
            Set-ItemProperty -Path $runKey -Name $runName -Value ([string]$backup.RunValue)
        }
        Write-Host ('[uninstall] restored original proxy settings from ' + $backupPath)
    }
    else {
        Remove-ItemProperty -LiteralPath $inet -Name 'AutoConfigURL' -ErrorAction SilentlyContinue
        Write-Host '[uninstall] no backup found; removed AutoConfigURL only'
    }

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

    Write-Host '[uninstall] done. Normal Edge can use GitHub directly again.'
    Write-Host ('[uninstall] logs and backup remain in ' + $state + '; delete that folder if you want to remove them too.')
}
catch {
    Write-Error ('Uninstall failed: ' + $_.Exception.Message)
    exit 1
}
