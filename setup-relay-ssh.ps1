# =============================================================================
#  One-time SSH setup for the RELAY machine.
#
#  Reads the jump-host details straight out of your config, so there is nothing
#  to edit in this file:
#     routes.direct.jump       -> the ssh alias to create
#     routes.direct.probeHost  -> HostName
#     routes.direct.probePort  -> Port
#     sshUser                  -> User
#
#  It generates an ed25519 key if you do not have one, writes the alias into
#  ~/.ssh/config, repairs the Windows ACLs that OpenSSH insists on, and prints
#  the public key for you to hand to whoever administers the cluster.
#
#  Usage:  powershell -ExecutionPolicy Bypass -File setup-relay-ssh.ps1 [config-file]
# =============================================================================
param([string]$ConfigFile = 'config.relay.json')

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

# ---- load config ------------------------------------------------------------
$cfgPath = Join-Path $here $ConfigFile
if (-not (Test-Path $cfgPath)) { $cfgPath = Join-Path $here 'config.json' }
if (-not (Test-Path $cfgPath)) {
  Write-Host "[ERROR] Neither $ConfigFile nor config.json found in $here" -ForegroundColor Red
  Write-Host "        Copy config.relay.example.json to config.relay.json first." -ForegroundColor Red
  Read-Host 'Press Enter to exit'; exit 1
}
$cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json

$alias = $cfg.routes.direct.jump
$hostName = $cfg.routes.direct.probeHost
$hostPort = if ($cfg.routes.direct.probePort) { $cfg.routes.direct.probePort } else { 22 }
$user = $cfg.sshUser

if (-not $alias -or -not $hostName -or -not $user) {
  Write-Host "[ERROR] $cfgPath is missing routes.direct.jump / routes.direct.probeHost / sshUser" -ForegroundColor Red
  Read-Host 'Press Enter to exit'; exit 1
}
Write-Host "Using $cfgPath" -ForegroundColor DarkGray
Write-Host "  alias : $alias" -ForegroundColor DarkGray
Write-Host "  target: $user@$hostName`:$hostPort" -ForegroundColor DarkGray
Write-Host ''

# ---- key --------------------------------------------------------------------
$ssh = Join-Path $env:USERPROFILE '.ssh'
if (-not (Test-Path $ssh)) { New-Item -ItemType Directory -Path $ssh -Force | Out-Null }
$key = Join-Path $ssh 'id_ed25519'

if (-not (Test-Path $key)) {
  Write-Host 'Generating an ed25519 key (no passphrase, required for unattended use)...' -ForegroundColor Cyan
  # Run through cmd: -N "" is the only reliable way to express an empty
  # passphrase, and PowerShell mangles the empty-string argument.
  & cmd.exe /c "ssh-keygen -t ed25519 -f `"$key`" -N `"`" -q"
} else {
  Write-Host 'An ed25519 key already exists, reusing it.' -ForegroundColor Cyan
}

# ---- ssh config alias -------------------------------------------------------
$sshCfg = Join-Path $ssh 'config'
$block = @"

Host $alias
    HostName $hostName
    Port $hostPort
    User $user
    IdentityFile ~/.ssh/id_ed25519
    ServerAliveInterval 60
    StrictHostKeyChecking accept-new
"@
$existing = if (Test-Path $sshCfg) { Get-Content $sshCfg -Raw } else { '' }
if ($existing -notmatch "(?m)^\s*Host\s+$([regex]::Escape($alias))\s*$") {
  Add-Content -Path $sshCfg -Value $block -Encoding utf8
  Write-Host "Added the '$alias' alias to $sshCfg" -ForegroundColor Green
} else {
  Write-Host "'$alias' already present in ssh config, skipping." -ForegroundColor Cyan
}

# ---- permissions ------------------------------------------------------------
# Windows OpenSSH refuses to use a key whose file is readable by other accounts
# ("Bad owner or permissions"), so strip inheritance and grant only this user.
icacls $ssh /inheritance:r /grant:r "$($env:USERNAME):(OI)(CI)F" | Out-Null
if (Test-Path $sshCfg) { icacls $sshCfg /inheritance:r /grant:r "$($env:USERNAME):F" | Out-Null }
icacls $key /inheritance:r /grant:r "$($env:USERNAME):F" | Out-Null
Write-Host 'Fixed ~/.ssh permissions.' -ForegroundColor Green

# ---- hand off the public key ------------------------------------------------
Write-Host ''
Write-Host '===== Send the line below (your PUBLIC key) to your cluster admin =====' -ForegroundColor Yellow
Get-Content "$key.pub"
Write-Host '======================================================================' -ForegroundColor Yellow
Write-Host ''
Write-Host "Ask them to append it to ~/.ssh/authorized_keys for $user on $hostName." -ForegroundColor Cyan
Write-Host "Once that is done, verify with:   ssh $alias hostname" -ForegroundColor Cyan
Write-Host 'When that prints the jump host name, you can run start-relay.bat.' -ForegroundColor Cyan
Read-Host 'Press Enter to exit'
