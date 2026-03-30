# Installer - sets up auto-start, generates keys, validates config
# Run as Administrator!

param(
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$BaseDir = $PSScriptRoot
$ConfigPath = Join-Path $BaseDir "config.json"
$Config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

$taskName = $Config.service.task_name
if (-not $taskName) { $taskName = "RemoteFileAccess" }

# --- Uninstall ---
if ($Uninstall) {
    Write-Host "Uninstalling..." -ForegroundColor Yellow
    # Stop running processes
    Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue | Stop-ScheduledTask -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    # Kill any lingering ssh tunnels started by us
    Write-Host "[OK] Scheduled task removed" -ForegroundColor Green
    Write-Host "[OK] Uninstall complete. SSH keys in .ssh/ were NOT removed." -ForegroundColor Green
    exit 0
}

# --- Check admin ---
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "ERROR: Run this script as Administrator!" -ForegroundColor Red
    exit 1
}

Write-Host "=== Remote File Access - Install ===" -ForegroundColor Cyan

# --- Generate auth key if empty ---
if (-not $Config.server.auth_key) {
    $bytes = New-Object byte[] 32
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $authKey = [Convert]::ToBase64String($bytes) -replace '[+/=]', ''
    $authKey = $authKey.Substring(0, [Math]::Min(40, $authKey.Length))
    # Update config
    $Config.server.auth_key = $authKey
    $Config | ConvertTo-Json -Depth 10 | Set-Content $ConfigPath -Encoding UTF8
    Write-Host "[OK] Generated auth key: $authKey" -ForegroundColor Green
    Write-Host "     Save this key! You'll need it to connect." -ForegroundColor Yellow
} else {
    Write-Host "[OK] Auth key already set" -ForegroundColor Green
}

# --- Generate SSH key for VPS if needed ---
$sshDir = Join-Path $BaseDir ".ssh"
$sshKeyPath = Join-Path $sshDir "id_rsa_tunnel"
if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Path $sshDir -Force | Out-Null }

if (-not $Config.vps.ssh_key_path -or -not (Test-Path $Config.vps.ssh_key_path)) {
    if (-not (Test-Path $sshKeyPath)) {
        Write-Host "Generating SSH key pair for VPS tunnel..."
        ssh-keygen -t rsa -b 4096 -f $sshKeyPath -N '""' -q
        Write-Host "[OK] SSH key generated: $sshKeyPath" -ForegroundColor Green
    }
    # Update config with key path
    $Config.vps.ssh_key_path = $sshKeyPath
    $Config | ConvertTo-Json -Depth 10 | Set-Content $ConfigPath -Encoding UTF8
    Write-Host ""
    Write-Host "=== IMPORTANT: Add this public key to your VPS ===" -ForegroundColor Yellow
    Write-Host "Run on VPS:" -ForegroundColor Yellow
    Write-Host ""
    $pubKey = Get-Content "$sshKeyPath.pub" -Raw
    Write-Host "  echo '$($pubKey.Trim())' >> ~/.ssh/authorized_keys" -ForegroundColor White
    Write-Host ""
} else {
    Write-Host "[OK] SSH key already configured: $($Config.vps.ssh_key_path)" -ForegroundColor Green
}

# --- Check VPS config ---
if ($Config.vps.host -eq "YOUR_VPS_IP_OR_DOMAIN") {
    Write-Host ""
    Write-Host "[!] VPS not configured yet!" -ForegroundColor Yellow
    Write-Host "    Edit config.json and set vps.host, vps.user, vps.port" -ForegroundColor Yellow
    Write-Host "    Then re-run install.ps1" -ForegroundColor Yellow
}

# --- Ensure OpenSSH client is available ---
$sshPath = "$env:SystemRoot\System32\OpenSSH\ssh.exe"
if (-not (Test-Path $sshPath)) {
    Write-Host "Installing OpenSSH Client..."
    Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0
    Write-Host "[OK] OpenSSH Client installed" -ForegroundColor Green
} else {
    Write-Host "[OK] OpenSSH Client available" -ForegroundColor Green
}

# --- Create Scheduled Task (hidden, auto-start, runs as SYSTEM) ---
Write-Host "Creating scheduled task '$taskName'..."

# Remove existing
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue

$pwshExe = "powershell.exe"
# Prefer pwsh if available
if (Get-Command pwsh -ErrorAction SilentlyContinue) {
    $pwshExe = (Get-Command pwsh).Source
}

$serverScript = Join-Path $BaseDir "server.ps1"
$action = New-ScheduledTaskAction `
    -Execute $pwshExe `
    -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$serverScript`" -ConfigPath `"$ConfigPath`"" `
    -WorkingDirectory $BaseDir

$triggerBoot = New-ScheduledTaskTrigger -AtStartup
$triggerLogon = New-ScheduledTaskTrigger -AtLogOn

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit (New-TimeSpan -Days 365) `
    -Hidden

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -RunLevel Highest -LogonType ServiceAccount

Register-ScheduledTask `
    -TaskName $taskName `
    -Action $action `
    -Trigger @($triggerBoot, $triggerLogon) `
    -Settings $settings `
    -Principal $principal `
    -Force | Out-Null

Write-Host "[OK] Scheduled task created (runs as SYSTEM, hidden)" -ForegroundColor Green

# --- Start the task now ---
Start-ScheduledTask -TaskName $taskName
Write-Host "[OK] Service started!" -ForegroundColor Green

# --- Summary ---
Write-Host ""
Write-Host "=== Setup Complete ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Local server:  http://127.0.0.1:$($Config.server.local_port)" -ForegroundColor White
Write-Host "Auth key:      $($Config.server.auth_key)" -ForegroundColor White
Write-Host ""
if ($Config.vps.host -ne "YOUR_VPS_IP_OR_DOMAIN") {
    Write-Host "Remote access:  From any machine, connect to VPS:$($Config.vps.remote_port)" -ForegroundColor White
    Write-Host ""
    Write-Host "Example (from your other machine):" -ForegroundColor Yellow
    Write-Host "  curl -H 'Authorization: Bearer $($Config.server.auth_key)' http://$($Config.vps.host):$($Config.vps.remote_port)/api/drives" -ForegroundColor White
    Write-Host "  curl -H 'Authorization: Bearer $($Config.server.auth_key)' 'http://$($Config.vps.host):$($Config.vps.remote_port)/api/list?path=C:\'" -ForegroundColor White
    Write-Host "  curl -H 'Authorization: Bearer $($Config.server.auth_key)' 'http://$($Config.vps.host):$($Config.vps.remote_port)/api/download?path=C:\file.txt' -o file.txt" -ForegroundColor White
}
Write-Host ""
Write-Host "Management:" -ForegroundColor Yellow
Write-Host "  Stop:      Stop-ScheduledTask -TaskName '$taskName'" -ForegroundColor White
Write-Host "  Start:     Start-ScheduledTask -TaskName '$taskName'" -ForegroundColor White
Write-Host "  Uninstall: .\install.ps1 -Uninstall" -ForegroundColor White
Write-Host "  Logs:      Get-Content (Join-Path '$BaseDir' 'service.log') -Tail 50" -ForegroundColor White
