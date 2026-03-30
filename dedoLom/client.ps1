# Interactive client for Remote File Access
# Run this from any machine that can reach the VPS

param(
    [Parameter(Mandatory)]
    [string]$Server,

    [Parameter(Mandatory)]
    [string]$Key,

    [int]$Port = 8443
)

$baseUrl = "http://${Server}:${Port}"
$headers = @{ "Authorization" = "Bearer $Key" }

function Invoke-Api {
    param([string]$Endpoint)
    try {
        $response = Invoke-RestMethod -Uri "$baseUrl$Endpoint" -Headers $headers -TimeoutSec 30
        return $response
    } catch {
        $status = $_.Exception.Response.StatusCode.value__
        Write-Host "Error ($status): $_" -ForegroundColor Red
        return $null
    }
}

function Show-Help {
    Write-Host ""
    Write-Host "Commands:" -ForegroundColor Cyan
    Write-Host "  drives          - List available drives"
    Write-Host "  ls [path]       - List directory contents"
    Write-Host "  cd <path>       - Change current directory"
    Write-Host "  info <path>     - Show file/folder info"
    Write-Host "  get <path> [local] - Download file"
    Write-Host "  search <query>  - Search in current directory"
    Write-Host "  ping            - Check server status"
    Write-Host "  help            - Show this help"
    Write-Host "  exit            - Quit"
    Write-Host ""
}

function Format-Size {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return "{0:N2} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N2} MB" -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return "{0:N2} KB" -f ($Bytes / 1KB) }
    return "$Bytes B"
}

# --- Main ---
Write-Host "Remote File Access Client" -ForegroundColor Cyan
Write-Host "Server: $baseUrl" -ForegroundColor Gray
Write-Host "Type 'help' for commands" -ForegroundColor Gray

# Check connection
$ping = Invoke-Api "/api/ping"
if (-not $ping) {
    Write-Host "Cannot connect to server!" -ForegroundColor Red
    exit 1
}
Write-Host "Connected! Server time: $($ping.time)" -ForegroundColor Green

$currentPath = ""

while ($true) {
    $prompt = if ($currentPath) { $currentPath } else { "/" }
    Write-Host -NoNewline "[$prompt]> " -ForegroundColor Yellow
    $input = Read-Host
    if (-not $input) { continue }

    $parts = $input -split '\s+', 2
    $cmd = $parts[0].ToLower()
    $arg = if ($parts.Count -gt 1) { $parts[1] } else { "" }

    switch ($cmd) {
        "exit" { exit 0 }
        "quit" { exit 0 }
        "help" { Show-Help }

        "ping" {
            $r = Invoke-Api "/api/ping"
            if ($r) { Write-Host "OK - $($r.time)" -ForegroundColor Green }
        }

        "drives" {
            $r = Invoke-Api "/api/drives"
            if ($r) {
                foreach ($d in $r.drives) {
                    $free = Format-Size $d.free
                    $used = Format-Size $d.used
                    Write-Host "  $($d.name):\ - Used: $used, Free: $free" -ForegroundColor White
                }
            }
        }

        "ls" {
            $path = if ($arg) { $arg } else { $currentPath }
            $encoded = [System.Uri]::EscapeDataString($path)
            $r = Invoke-Api "/api/list?path=$encoded"
            if ($r) {
                Write-Host "  $($r.path) ($($r.count) items)" -ForegroundColor Gray
                foreach ($item in $r.items) {
                    if ($item.type -eq "dir") {
                        Write-Host "  [DIR]  $($item.name)" -ForegroundColor Cyan
                    } else {
                        $size = Format-Size $item.size
                        Write-Host "  [FILE] $($item.name)  ($size)" -ForegroundColor White
                    }
                }
            }
        }

        "cd" {
            if (-not $arg) {
                Write-Host "Usage: cd <path>" -ForegroundColor Yellow
            } else {
                # Handle relative paths
                if ($arg -eq "..") {
                    $currentPath = Split-Path $currentPath -Parent
                    if (-not $currentPath) { $currentPath = "" }
                } elseif ($arg -match '^[A-Za-z]:\\') {
                    $currentPath = $arg
                } else {
                    $currentPath = Join-Path $currentPath $arg
                }
                # Verify directory exists
                $encoded = [System.Uri]::EscapeDataString($currentPath)
                $r = Invoke-Api "/api/list?path=$encoded"
                if (-not $r) { Write-Host "Directory not accessible" -ForegroundColor Red }
            }
        }

        "info" {
            $path = if ($arg -match '^[A-Za-z]:\\') { $arg } else { Join-Path $currentPath $arg }
            $encoded = [System.Uri]::EscapeDataString($path)
            $r = Invoke-Api "/api/info?path=$encoded"
            if ($r) {
                Write-Host "  Name:     $($r.name)" -ForegroundColor White
                Write-Host "  Path:     $($r.path)" -ForegroundColor White
                Write-Host "  Type:     $($r.type)" -ForegroundColor White
                Write-Host "  Size:     $(Format-Size $r.size)" -ForegroundColor White
                Write-Host "  Created:  $($r.created)" -ForegroundColor White
                Write-Host "  Modified: $($r.modified)" -ForegroundColor White
            }
        }

        "get" {
            $getParts = $arg -split '\s+', 2
            $remotePath = $getParts[0]
            if ($remotePath -notmatch '^[A-Za-z]:\\') {
                $remotePath = Join-Path $currentPath $remotePath
            }
            $localPath = if ($getParts.Count -gt 1) { $getParts[1] } else { Split-Path $remotePath -Leaf }

            $encoded = [System.Uri]::EscapeDataString($remotePath)
            Write-Host "Downloading $remotePath -> $localPath ..." -ForegroundColor Gray
            try {
                Invoke-WebRequest -Uri "$baseUrl/api/download?path=$encoded" -Headers $headers -OutFile $localPath -TimeoutSec 300
                $size = Format-Size (Get-Item $localPath).Length
                Write-Host "Downloaded: $localPath ($size)" -ForegroundColor Green
            } catch {
                Write-Host "Download failed: $_" -ForegroundColor Red
            }
        }

        "search" {
            if (-not $arg) {
                Write-Host "Usage: search <query>" -ForegroundColor Yellow
            } else {
                $pathEnc = [System.Uri]::EscapeDataString($currentPath)
                $queryEnc = [System.Uri]::EscapeDataString($arg)
                $r = Invoke-Api "/api/search?path=$pathEnc&q=$queryEnc"
                if ($r) {
                    Write-Host "  Found $($r.results.Count) results for '$($r.query)'" -ForegroundColor Gray
                    foreach ($item in $r.results) {
                        if ($item.type -eq "dir") {
                            Write-Host "  [DIR]  $($item.path)" -ForegroundColor Cyan
                        } else {
                            Write-Host "  [FILE] $($item.path)  ($(Format-Size $item.size))" -ForegroundColor White
                        }
                    }
                }
            }
        }

        default {
            Write-Host "Unknown command: $cmd (type 'help')" -ForegroundColor Yellow
        }
    }
}
