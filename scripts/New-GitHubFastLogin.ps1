[CmdletBinding()]
param(
    [string]$ShortcutPath,
    [string]$ProfileDir,
    [int]$TimeoutSeconds = 6,
    [switch]$NoLaunch
)

# Creates (and normally opens) a dedicated Edge shortcut for GitHub login.
# The script only needs user-level permissions. It does NOT change DNS, hosts,
# system proxy, Edge global settings, or the user's normal Edge profile.
# It probes candidate IPs live, then pins the fastest working routes with
# Chromium's --host-resolver-rules for the dedicated browser process only.

$ErrorActionPreference = 'Stop'

function Write-Step([string]$Message) {
    Write-Host ("[github-fast-login] " + $Message)
}

function Get-DiscoveredIPv4 {
    param([string]$HostName)
    $found = New-Object System.Collections.Generic.List[string]
    # $null = current system resolver; public resolvers add candidates that
    # the local resolver may not currently return.
    foreach ($server in @($null, '223.5.5.5', '8.8.8.8')) {
        try {
            if ($null -eq $server) {
                $records = Resolve-DnsName -Name $HostName -Type A -QuickTimeout -ErrorAction Stop
            } else {
                $records = Resolve-DnsName -Name $HostName -Type A -Server $server -DnsOnly -QuickTimeout -ErrorAction Stop
            }
            foreach ($record in @($records)) {
                if ($record.Type -eq 'A' -and $record.IPAddress -and ([string]$record.IPAddress) -match '^\d{1,3}(\.\d{1,3}){3}$') {
                    if (-not $found.Contains([string]$record.IPAddress)) {
                        $found.Add([string]$record.IPAddress)
                    }
                }
            }
        }
        catch {
            # One resolver being unreachable must not stop candidate discovery.
        }
    }
    return $found.ToArray()
}

function Test-Candidate {
    param(
        [string]$HostName,
        [string]$IP,
        [string]$Url,
        [int]$TimeoutSeconds,
        [int64]$MinBytes,
        [string]$MustContain
    )

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ghprobe-" + [guid]::NewGuid().ToString('N') + '.tmp')
    $connectTimeout = [Math]::Min(3, $TimeoutSeconds)
    try {
        $curlArgs = @(
            '-sS', '-L', '-o', $tmp,
            "--connect-timeout=$connectTimeout",
            "--max-time=$TimeoutSeconds",
            "--resolve=${HostName}:443:${IP}",
            '-w', '%{http_code} %{time_total} %{size_download}',
            $Url
        )
        $output = & $CurlExe @curlArgs 2>$null
        $curlExit = $LASTEXITCODE
        if ($curlExit -ne 0) { return $null }
        $parts = ((@($output) -join ' ').Trim()) -split '\s+'
        if ($parts.Count -lt 3) { return $null }

        $code = 0
        [void][int]::TryParse($parts[0], [ref]$code)
        $seconds = 0.0
        [void][double]::TryParse($parts[1], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$seconds)
        $bytes = [int64]0
        [void][int64]::TryParse($parts[2], [ref]$bytes)

        if ($code -ne 200 -or $bytes -lt $MinBytes) { return $null }
        if ($MustContain) {
            $body = [IO.File]::ReadAllText($tmp)
            if ($body -notmatch [regex]::Escape($MustContain)) { return $null }
        }
        return [pscustomobject]@{
            Host        = $HostName
            IP          = $IP
            TimeSeconds = [Math]::Round($seconds, 3)
            Bytes       = $bytes
            Url         = $Url
        }
    }
    catch {
        return $null
    }
    finally {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}

function Find-BestRoute {
    param(
        [string]$Label,
        [string[]]$IPs,
        [string]$HostName,
        [string]$Url,
        [int]$TimeoutSeconds,
        [int64]$MinBytes,
        [string]$MustContain
    )
    $successful = New-Object System.Collections.Generic.List[object]
    foreach ($ip in @($IPs)) {
        $result = Test-Candidate -HostName $HostName -IP $ip -Url $Url -TimeoutSeconds $TimeoutSeconds -MinBytes $MinBytes -MustContain $MustContain
        if ($null -ne $result) {
            Write-Host ("  [ok]   {0,-16} {1,6:N3}s  {2,7} bytes  {3}" -f $ip, $result.TimeSeconds, $result.Bytes, $Label)
            $successful.Add($result)
        }
        else {
            Write-Host ("  [skip] {0,-16} unreachable / slow / invalid response  {1}" -f $ip, $Label)
        }
    }
    if ($successful.Count -eq 0) { return $null }

    # A single success can be a lucky transient route. Retest successful
    # candidates from fastest to slowest; accept the first one that succeeds
    # twice in a row. Fall back gracefully if the network becomes unstable.
    $ordered = @($successful | Sort-Object -Property TimeSeconds)
    $fallback = $ordered[0]
    $partial = $null
    foreach ($candidate in $ordered) {
        $retests = @()
        foreach ($attempt in 1..2) {
            $again = Test-Candidate -HostName $HostName -IP $candidate.IP -Url $Url -TimeoutSeconds $TimeoutSeconds -MinBytes $MinBytes -MustContain $MustContain
            if ($null -ne $again) { $retests += $again }
        }
        if ($retests.Count -eq 2) {
            $average = ($candidate.TimeSeconds + $retests[0].TimeSeconds + $retests[1].TimeSeconds) / 3.0
            $confirmed = [pscustomobject]@{
                Host        = $candidate.Host
                IP          = $candidate.IP
                TimeSeconds = [Math]::Round($average, 3)
                Bytes       = $candidate.Bytes
                Url         = $candidate.Url
            }
            Write-Host ("  [best] {0,-16} confirmed 2/2 retests, avg {1,6:N3}s  {2}" -f $candidate.IP, $confirmed.TimeSeconds, $Label)
            return $confirmed
        }
        if ($retests.Count -eq 1 -and $null -eq $partial) { $partial = $candidate }
        Write-Host ("  [warn] {0,-16} only {1}/2 retests succeeded  {2}" -f $candidate.IP, $retests.Count, $Label)
    }
    if ($null -ne $partial) {
        Write-Host ("  [fallback] {0,-16} passed 1/2 retests; using it  {1}" -f $partial.IP, $Label)
        return $partial
    }
    Write-Host ("  [fallback] {0,-16} retests unstable; using initial best  {1}" -f $fallback.IP, $Label)
    return $fallback
}

try {
    if ($TimeoutSeconds -lt 2 -or $TimeoutSeconds -gt 20) {
        throw 'TimeoutSeconds must be between 2 and 20.'
    }

    # The default shortcut name is the Chinese "GitHub + fast login + .lnk"
    # phrase, built from Unicode code points so this script stays pure ASCII
    # and is safe for Windows PowerShell 5.1 under any code page.
    $shortcutName = 'GitHub ' + (-join @([char]0x5FEB, [char]0x901F, [char]0x767B, [char]0x5F55)) + '.lnk'
    if (-not $ShortcutPath) {
        $ShortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) $shortcutName
    }
    $ShortcutPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ShortcutPath)

    # Locate Edge.
    $edgeCandidates = @()
    if (${env:ProgramFiles(x86)}) { $edgeCandidates += (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe') }
    if ($env:ProgramFiles) { $edgeCandidates += (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe') }
    if ($env:LOCALAPPDATA) { $edgeCandidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe') }
    $EdgeExe = $edgeCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $EdgeExe) {
        throw 'Microsoft Edge was not found. Install Edge or adapt the shortcut to another Chromium browser.'
    }

    $CurlExe = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (-not (Test-Path -LiteralPath $CurlExe)) {
        $curlCommand = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
        if (-not $curlCommand) { throw 'curl.exe was not found; it is required for latency probing.' }
        $CurlExe = $curlCommand.Source
    }

    # Reuse the profile referenced by an existing shortcut so re-probing does
    # not throw away an existing dedicated login session.
    if (-not $ProfileDir -and (Test-Path -LiteralPath $ShortcutPath)) {
        try {
            $shellForRead = New-Object -ComObject WScript.Shell
            $existing = $shellForRead.CreateShortcut($ShortcutPath)
            if ($existing.Arguments -match '--user-data-dir="([^"]+)"') {
                $ProfileDir = $Matches[1]
            }
            elseif ($existing.Arguments -match '--user-data-dir=([^\s"]+)') {
                $ProfileDir = $Matches[1]
            }
        }
        catch {
            # Fall back to the default profile below.
        }
    }
    if (-not $ProfileDir) {
        $ProfileDir = Join-Path $env:LOCALAPPDATA 'GitHubFastLogin\edge-profile'
    }
    $ProfileDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ProfileDir)

    Write-Step ("Edge: {0}" -f $EdgeExe)
    Write-Step ("Shortcut: {0}" -f $ShortcutPath)
    Write-Step ("Dedicated profile: {0}" -f $ProfileDir)
    Write-Step 'Probing GitHub routes (this can take about 1-2 minutes when several candidate IPs are blocked)...'

    $githubStatic = @(
        '57.155.223.240', '20.205.243.166', '20.6.7.17', '20.29.134.23',
        '140.82.112.3', '140.82.114.3',
        '20.247.166.64', '20.200.245.247', '20.201.28.151', '20.27.177.113', '20.87.245.0',
        '140.82.113.3', '140.82.116.3'
    )
    $cdnStatic = @('185.199.108.215', '185.199.109.215', '185.199.110.215', '185.199.111.215')
    $avatarStatic = @('185.199.109.133', '185.199.108.133', '185.199.110.133', '185.199.111.133')

    $githubCandidates = @($githubStatic + @(Get-DiscoveredIPv4 'github.com')) |
        Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -Unique
    $cdnCandidates = @($cdnStatic + @(Get-DiscoveredIPv4 'github.githubassets.com')) |
        Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -Unique
    $avatarCandidates = @($avatarStatic + @(Get-DiscoveredIPv4 'avatars.githubusercontent.com')) |
        Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -Unique

    # Every probe validates the real TLS certificate because curl uses the
    # hostname for SNI/certificate checks even though --resolve pins the IP.
    $githubRoute = Find-BestRoute -Label 'github.com login' -IPs @($githubCandidates) `
        -HostName 'github.com' -Url 'https://github.com/login' `
        -TimeoutSeconds $TimeoutSeconds -MinBytes 30000 -MustContain '<title>Sign in to GitHub'
    if ($null -eq $githubRoute) {
        throw 'No working github.com IP was found. Check basic internet connectivity, then add fresh GitHub IPs to the candidate list and rerun.'
    }

    $cdnRoute = Find-BestRoute -Label 'githubassets favicon' -IPs @($cdnCandidates) `
        -HostName 'github.githubassets.com' -Url 'https://github.githubassets.com/favicons/favicon.svg' `
        -TimeoutSeconds $TimeoutSeconds -MinBytes 100 -MustContain ''

    $avatarRoute = Find-BestRoute -Label 'avatars user 9919' -IPs @($avatarCandidates) `
        -HostName 'avatars.githubusercontent.com' -Url 'https://avatars.githubusercontent.com/u/9919?v=4' `
        -TimeoutSeconds $TimeoutSeconds -MinBytes 1000 -MustContain ''

    $rules = @("MAP github.com $($githubRoute.IP)")
    if ($null -ne $cdnRoute) { $rules += "MAP github.githubassets.com $($cdnRoute.IP)" }
    else { Write-Warning 'No reachable githubassets IP was found; CDN is not pinned and will use normal DNS.' }
    if ($null -ne $avatarRoute) { $rules += "MAP avatars.githubusercontent.com $($avatarRoute.IP)" }
    else { Write-Warning 'No reachable avatars IP was found; avatars are not pinned and will use normal DNS.' }
    $ruleText = $rules -join ', '

    New-Item -ItemType Directory -Path $ProfileDir -Force | Out-Null
    $shortcutParent = Split-Path -Parent $ShortcutPath
    if ($shortcutParent -and -not (Test-Path -LiteralPath $shortcutParent)) {
        New-Item -ItemType Directory -Path $shortcutParent -Force | Out-Null
    }

    $edgeArgsString = '--user-data-dir="' + $ProfileDir + '" --host-resolver-rules="' + $ruleText +
        '" --no-first-run --no-default-browser-check --disable-sync --new-window "https://github.com/login"'

    $wsh = New-Object -ComObject WScript.Shell
    $shortcut = $wsh.CreateShortcut($ShortcutPath)
    $shortcut.TargetPath = $EdgeExe
    $shortcut.Arguments = $edgeArgsString
    $shortcut.WorkingDirectory = Split-Path -Parent $ProfileDir
    $shortcut.IconLocation = "$EdgeExe,0"
    $shortcut.Description = 'Open GitHub login through the fastest measured pinned route (dedicated Edge profile)'
    $shortcut.Save()

    Write-Host ''
    Write-Step 'Selected fast routes:'
    Write-Host ("  github.com                    -> {0}  ({1:N3}s)" -f $githubRoute.IP, $githubRoute.TimeSeconds)
    if ($null -ne $cdnRoute) { Write-Host ("  github.githubassets.com       -> {0}  ({1:N3}s)" -f $cdnRoute.IP, $cdnRoute.TimeSeconds) }
    if ($null -ne $avatarRoute) { Write-Host ("  avatars.githubusercontent.com -> {0}  ({1:N3}s)" -f $avatarRoute.IP, $avatarRoute.TimeSeconds) }
    Write-Host ("  host-resolver-rules: {0}" -f $ruleText)
    Write-Step ("Shortcut saved: {0}" -f $ShortcutPath)

    if ($NoLaunch) {
        Write-Step 'NoLaunch was specified; shortcut created but not opened.'
        exit 0
    }

    # A running Edge instance ignores new launch flags for the same profile.
    # Do not kill the user's browser; ask for the dedicated window to be closed.
    $profileRegex = [regex]::Escape($ProfileDir.TrimEnd('\'))
    $dedicatedBrowser = Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match $profileRegex -and $_.CommandLine -notmatch '--type=' } |
        Select-Object -First 1
    if ($dedicatedBrowser) {
        Write-Warning 'A dedicated fast-login Edge window is already running. Close that window, then open the shortcut again so the newly selected routes take effect. It was not killed automatically.'
        exit 0
    }

    Start-Process -FilePath $ShortcutPath
    $deadline = (Get-Date).AddSeconds(15)
    $title = ''
    do {
        Start-Sleep -Milliseconds 700
        $opened = Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine -match $profileRegex -and $_.CommandLine -notmatch '--type=' } |
            Select-Object -First 1
        if ($opened) {
            $openedProcess = Get-Process -Id $opened.ProcessId -ErrorAction SilentlyContinue
            if ($openedProcess -and $openedProcess.MainWindowTitle) { $title = $openedProcess.MainWindowTitle }
        }
    } while (-not $title -and (Get-Date) -lt $deadline)

    if ($title) {
        Write-Step ("Dedicated Edge window opened. Title: {0}" -f $title)
        if ($title -match 'Forbidden|Access denied|Access Denied|Just a moment|Attention Required|Problem loading|Page not found|ERR_|\b403\b') {
            Write-Warning 'The dedicated window opened but its title looks like an error / rate-limit page. Do NOT treat login as confirmed. Wait 1-3 minutes, close the dedicated window and reopen the shortcut; if it persists, rerun this script later to choose another route. Do not hammer refresh.'
            exit 2
        }
        Write-Step 'Login page title observed. Ask the user to type credentials / verification codes themselves.'
    }
    else {
        Write-Warning 'Shortcut launch was dispatched, but a titled dedicated Edge window was not observed within 15 seconds. Check the desktop; the login page may still be loading and login is NOT confirmed.'
        exit 2
    }
    exit 0
}
catch {
    Write-Error ("github-fast-login failed: " + $_.Exception.Message)
    exit 1
}
