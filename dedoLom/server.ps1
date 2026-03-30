# Remote File Access Server
# Runs HTTP file server on localhost + SSH reverse tunnel to VPS
# Designed to run hidden via Scheduled Task

param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "config.json")
)

# --- Load config ---
$script:Config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$script:BaseDir = $PSScriptRoot
$script:LogFile = if ($Config.service.log_file) { $Config.service.log_file } else { Join-Path $BaseDir "service.log" }

function Write-Log {
    param([string]$Message)
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $Message"
    Add-Content -Path $script:LogFile -Value $line -ErrorAction SilentlyContinue
    # Keep log under 1MB
    if ((Test-Path $script:LogFile) -and (Get-Item $script:LogFile).Length -gt 1MB) {
        $tail = Get-Content $script:LogFile -Tail 200
        Set-Content $script:LogFile -Value $tail
    }
}

# --- Auth ---
function Test-AuthKey {
    param([string]$Header)
    if (-not $script:Config.server.auth_key) { return $false }
    return $Header -eq "Bearer $($script:Config.server.auth_key)"
}

# --- Path security ---
function Test-PathAllowed {
    param([string]$RequestedPath)
    $resolved = [System.IO.Path]::GetFullPath($RequestedPath)
    # Check allowed roots
    $inRoot = $false
    foreach ($root in $script:Config.server.allowed_roots) {
        if ($resolved.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
            $inRoot = $true
            break
        }
    }
    if (-not $inRoot) { return $false }
    # Check denied patterns
    foreach ($pattern in $script:Config.server.denied_patterns) {
        if ($resolved -like "*$pattern*") { return $false }
    }
    return $true
}

# --- HTTP Response helpers ---
function Send-JsonResponse {
    param($Response, $Data, [int]$StatusCode = 200)
    $json = $Data | ConvertTo-Json -Depth 10 -Compress
    $buffer = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Response.StatusCode = $StatusCode
    $Response.ContentType = "application/json; charset=utf-8"
    $Response.ContentLength64 = $buffer.Length
    $Response.OutputStream.Write($buffer, 0, $buffer.Length)
    $Response.OutputStream.Close()
}

function Send-ErrorResponse {
    param($Response, [string]$Message, [int]$StatusCode = 400)
    Send-JsonResponse -Response $Response -Data @{ error = $Message } -StatusCode $StatusCode
}

function Send-FileResponse {
    param($Response, [string]$FilePath)
    $maxBytes = $script:Config.server.max_file_size_mb * 1MB
    $fileInfo = Get-Item $FilePath
    if ($fileInfo.Length -gt $maxBytes) {
        Send-ErrorResponse -Response $Response -Message "File too large (max $($script:Config.server.max_file_size_mb)MB)" -StatusCode 413
        return
    }
    $Response.StatusCode = 200
    $Response.ContentType = "application/octet-stream"
    $Response.ContentLength64 = $fileInfo.Length
    $Response.AddHeader("Content-Disposition", "attachment; filename=`"$($fileInfo.Name)`"")
    $stream = [System.IO.File]::OpenRead($FilePath)
    try {
        $stream.CopyTo($Response.OutputStream)
    } finally {
        $stream.Close()
    }
    $Response.OutputStream.Close()
}

# --- Route: list directory ---
function Handle-List {
    param($Response, [string]$Path)
    if (-not $Path) { $Path = $script:Config.server.allowed_roots[0] }
    if (-not (Test-PathAllowed $Path)) {
        Send-ErrorResponse -Response $Response -Message "Access denied" -StatusCode 403
        return
    }
    if (-not (Test-Path $Path -PathType Container)) {
        Send-ErrorResponse -Response $Response -Message "Directory not found" -StatusCode 404
        return
    }
    $items = Get-ChildItem -Path $Path -Force -ErrorAction SilentlyContinue | ForEach-Object {
        @{
            name       = $_.Name
            path       = $_.FullName
            type       = if ($_.PSIsContainer) { "dir" } else { "file" }
            size       = if ($_.PSIsContainer) { 0 } else { $_.Length }
            modified   = $_.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
        }
    }
    if ($null -eq $items) { $items = @() }
    if ($items -isnot [array]) { $items = @($items) }
    Send-JsonResponse -Response $Response -Data @{
        path  = $Path
        count = $items.Count
        items = $items
    }
}

# --- Route: download file ---
function Handle-Download {
    param($Response, [string]$Path)
    if (-not $Path) {
        Send-ErrorResponse -Response $Response -Message "Path required" -StatusCode 400
        return
    }
    if (-not (Test-PathAllowed $Path)) {
        Send-ErrorResponse -Response $Response -Message "Access denied" -StatusCode 403
        return
    }
    if (-not (Test-Path $Path -PathType Leaf)) {
        Send-ErrorResponse -Response $Response -Message "File not found" -StatusCode 404
        return
    }
    Send-FileResponse -Response $Response -FilePath $Path
}

# --- Route: file info ---
function Handle-Info {
    param($Response, [string]$Path)
    if (-not $Path -or -not (Test-PathAllowed $Path)) {
        Send-ErrorResponse -Response $Response -Message "Access denied" -StatusCode 403
        return
    }
    if (-not (Test-Path $Path)) {
        Send-ErrorResponse -Response $Response -Message "Not found" -StatusCode 404
        return
    }
    $item = Get-Item $Path -Force
    $data = @{
        name     = $item.Name
        path     = $item.FullName
        type     = if ($item.PSIsContainer) { "dir" } else { "file" }
        size     = if ($item.PSIsContainer) { 0 } else { $item.Length }
        created  = $item.CreationTime.ToString("yyyy-MM-dd HH:mm:ss")
        modified = $item.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
    }
    Send-JsonResponse -Response $Response -Data $data
}

# --- Route: search ---
function Handle-Search {
    param($Response, [string]$Path, [string]$Query)
    if (-not $Path) { $Path = $script:Config.server.allowed_roots[0] }
    if (-not (Test-PathAllowed $Path) -or -not $Query) {
        Send-ErrorResponse -Response $Response -Message "Invalid request" -StatusCode 400
        return
    }
    $results = Get-ChildItem -Path $Path -Recurse -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "*$Query*" } |
        Select-Object -First 100 |
        ForEach-Object {
            @{
                name = $_.Name
                path = $_.FullName
                type = if ($_.PSIsContainer) { "dir" } else { "file" }
                size = if ($_.PSIsContainer) { 0 } else { $_.Length }
            }
        }
    if ($null -eq $results) { $results = @() }
    if ($results -isnot [array]) { $results = @($results) }
    Send-JsonResponse -Response $Response -Data @{ query = $Query; results = $results }
}

# --- Route: drives ---
function Handle-Drives {
    param($Response)
    $drives = Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        @{
            name = $_.Name
            root = $_.Root
            free = $_.Free
            used = $_.Used
        }
    }
    Send-JsonResponse -Response $Response -Data @{ drives = $drives }
}

# --- HTTP Server ---
function Start-FileServer {
    $port = $script:Config.server.local_port
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$port/")
    try {
        $listener.Start()
    } catch {
        Write-Log "ERROR: Cannot start HTTP listener on port $port - $_"
        throw
    }
    Write-Log "HTTP server started on 127.0.0.1:$port"
    while ($listener.IsListening) {
        try {
            $context = $listener.GetContext()
        } catch {
            if ($listener.IsListening) { Write-Log "Listener error: $_" }
            break
        }
        $req = $context.Request
        $res = $context.Response
        try {
            # Auth check
            $authHeader = $req.Headers["Authorization"]
            if (-not (Test-AuthKey $authHeader)) {
                Send-ErrorResponse -Response $res -Message "Unauthorized" -StatusCode 401
                continue
            }
            $url = $req.Url.AbsolutePath.TrimEnd('/')
            # Parse query params
            $queryParams = @{}
            if ($req.Url.Query) {
                $req.Url.Query.TrimStart('?').Split('&') | ForEach-Object {
                    $kv = $_.Split('=', 2)
                    if ($kv.Count -eq 2) {
                        $queryParams[$kv[0]] = [System.Uri]::UnescapeDataString($kv[1])
                    }
                }
            }
            $path = $queryParams["path"]
            switch ($url) {
                "/api/drives"   { Handle-Drives -Response $res }
                "/api/list"     { Handle-List -Response $res -Path $path }
                "/api/download" { Handle-Download -Response $res -Path $path }
                "/api/info"     { Handle-Info -Response $res -Path $path }
                "/api/search"   { Handle-Search -Response $res -Path $path -Query $queryParams["q"] }
                "/api/ping"     { Send-JsonResponse -Response $res -Data @{ status = "ok"; time = (Get-Date).ToString("o") } }
                default         {
                    Send-JsonResponse -Response $res -Data @{
                        endpoints = @("/api/ping", "/api/drives", "/api/list?path=", "/api/download?path=", "/api/info?path=", "/api/search?path=&q=")
                    }
                }
            }
        } catch {
            Write-Log "Request error: $_"
            try { Send-ErrorResponse -Response $res -Message "Internal error" -StatusCode 500 } catch {}
        }
    }
    $listener.Close()
}

# --- SSH Tunnel ---
function Start-SshTunnel {
    $vps = $script:Config.vps
    if (-not $vps.host -or $vps.host -eq "YOUR_VPS_IP_OR_DOMAIN") {
        Write-Log "VPS not configured, skipping tunnel"
        return $null
    }
    $sshArgs = @(
        "-N",                                          # no command
        "-o", "StrictHostKeyChecking=no",
        "-o", "ServerAliveInterval=30",
        "-o", "ServerAliveCountMax=3",
        "-o", "ExitOnForwardFailure=yes",
        "-o", "BatchMode=yes",
        "-R", "$($vps.remote_port):127.0.0.1:$($script:Config.server.local_port)",
        "-p", "$($vps.port)"
    )
    if ($vps.ssh_key_path -and (Test-Path $vps.ssh_key_path)) {
        $sshArgs += @("-i", $vps.ssh_key_path)
    }
    $sshArgs += "$($vps.user)@$($vps.host)"
    $sshExe = "ssh"
    # Try Windows built-in OpenSSH
    $winSsh = "$env:SystemRoot\System32\OpenSSH\ssh.exe"
    if (Test-Path $winSsh) { $sshExe = $winSsh }
    Write-Log "Starting SSH tunnel: $sshExe $($sshArgs -join ' ')"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $sshExe
    $psi.Arguments = $sshArgs -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $proc = [System.Diagnostics.Process]::Start($psi)
    Write-Log "SSH tunnel PID: $($proc.Id)"
    return $proc
}

# --- Main loop ---
function Start-Service {
    Write-Log "=== Service starting ==="
    $reconnectSec = $script:Config.service.reconnect_interval_sec
    # Start HTTP server in a background job
    $serverJob = Start-Job -ScriptBlock {
        param($scriptPath, $configPath)
        . $scriptPath
        $script:Config = Get-Content $configPath -Raw | ConvertFrom-Json
        $script:LogFile = if ($script:Config.service.log_file) { $script:Config.service.log_file } else { Join-Path (Split-Path $configPath) "service.log" }
        Start-FileServer
    } -ArgumentList (Join-Path $PSScriptRoot "server.ps1"), $ConfigPath
    Write-Log "HTTP server job started (ID: $($serverJob.Id))"
    Start-Sleep -Seconds 2
    # Tunnel loop with reconnect
    while ($true) {
        $tunnelProc = Start-SshTunnel
        if ($tunnelProc) {
            $tunnelProc.WaitForExit()
            $stderr = $tunnelProc.StandardError.ReadToEnd()
            Write-Log "SSH tunnel exited (code $($tunnelProc.ExitCode)): $stderr"
        }
        # Check if server job is still running
        if ($serverJob.State -ne "Running") {
            Write-Log "HTTP server job died, restarting..."
            $serverJob = Start-Job -ScriptBlock {
                param($scriptPath, $configPath)
                . $scriptPath
                $script:Config = Get-Content $configPath -Raw | ConvertFrom-Json
                $script:LogFile = if ($script:Config.service.log_file) { $script:Config.service.log_file } else { Join-Path (Split-Path $configPath) "service.log" }
                Start-FileServer
            } -ArgumentList (Join-Path $PSScriptRoot "server.ps1"), $ConfigPath
        }
        Write-Log "Reconnecting in $reconnectSec seconds..."
        Start-Sleep -Seconds $reconnectSec
    }
}

# Entry point
Start-Service
