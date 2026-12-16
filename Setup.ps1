# File: Setup.ps1
# Main Orchestrator Script
# Ensure this script is run as Administrator for full functionality.

param(
    [string[]]$AgentLinkLocations = @(),
    [string]$ProfilePath,
    [switch]$NonInteractive,
    [switch]$IncludeWslSetup,
    [switch]$NoPersistEnv,
    [switch]$SkipRepoEnv
)

# --- Administrator Check ---
function Assert-Administrator-Main {
    if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
        Write-Warning "This setup script performs operations that require Administrator privileges (e.g., installing software, managing scheduled tasks, configuring firewall/network)."
        if ($NonInteractive) {
            Write-Error "Administrator privileges are required in -NonInteractive mode."
            exit 1
        }
        $choice = Read-Host "Do you want to attempt to re-launch as Administrator? (y/N)"
        if ($choice -eq 'y') {
            Start-Process PowerShell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Definition)`"" -Verb RunAs
            exit # Exit current non-admin session
        } else {
            Write-Error "Administrator privileges are required. Please re-run this script as an Administrator."
            exit 1
        }
    }
}
Assert-Administrator-Main

# --- Script Base Path ---
$ScriptBase = $PSScriptRoot
Write-Host "Setup script running from: $ScriptBase" -ForegroundColor Yellow

# --- Shared user-level setup (idempotent, also used by Setup-NoAdmin.ps1) ---
$sharedUserSetup = Join-Path $ScriptBase "Setup\UserSetupCore.ps1"
if (Test-Path $sharedUserSetup) {
    $coreParams = @{
        ScriptBase         = $ScriptBase
        PersistEnv         = (-not $NoPersistEnv)
        EnsureProfileLink  = $true
        ConfigureRepoEnv   = (-not $SkipRepoEnv)
        AgentLinkLocations = $AgentLinkLocations
    }
    if (-not [string]::IsNullOrWhiteSpace($ProfilePath)) {
        $coreParams.ProfilePath = $ProfilePath
    }
    . $sharedUserSetup @coreParams
} else {
    Write-Warning "Shared user setup not found at $sharedUserSetup"
}

# --- Core prerequisites that need admin ---
Write-Host "--- Ensuring PowerShell + PSReadLine ---" -ForegroundColor Cyan
if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
    try {
        winget install --id Microsoft.PowerShell -e --accept-package-agreements --accept-source-agreements
        Write-Host "PowerShell (pwsh) installation command executed." -ForegroundColor Green
    } catch {
        Write-Warning ("PowerShell installation failed: {0}" -f $_)
    }
} else {
    Write-Host "PowerShell (pwsh) already available." -ForegroundColor DarkGray
}

if ($PSVersionTable.PSVersion.Major -ge 7 -or (Get-Module -ListAvailable -Name PSReadLine)) {
    Write-Host "PSReadLine already installed." -ForegroundColor DarkGray
} else {
    try {
        Install-Module -Name PSReadLine -Force -Scope AllUsers -AllowClobber -ErrorAction Stop
        Write-Host "PSReadLine installed for all users." -ForegroundColor Green
    } catch {
        Write-Warning ("PSReadLine installation failed: {0}" -f $_)
    }
}

# --- Initial Setup Scripts ---
Write-Host "--- Running initial setup scripts... ---" -ForegroundColor Cyan
$initialSetupScripts = @(
    "Scripts\SetupScripts\StartSSHAgent.ps1",
    "Scripts\SetupScripts\ProgramBackup.ps1"
)
foreach ($scriptRelPath in $initialSetupScripts) {
    $scriptFullPath = Join-Path -Path $ScriptBase -ChildPath $scriptRelPath
    if (Test-Path $scriptFullPath) {
        Write-Host "Executing: $scriptFullPath"
        try {
            if ($scriptRelPath -eq "Scripts\SetupScripts\ProgramBackup.ps1") {
                & $scriptFullPath -Setup -BackupFrequency Daily -UpdateFrequency Daily -ErrorAction Stop
            } else {
                & $scriptFullPath -ErrorAction Stop
            }
        } catch {
            Write-Warning ("Error executing {0}: {1}" -f $scriptFullPath, $_)
        }
    } else {
        Write-Warning "Initial setup script not found: $scriptFullPath"
    }
}

# --- Setup Executables in bin/ ---
Write-Host "--- Setting up executables in bin/... ---" -ForegroundColor Cyan
$setupExecutablesScript = Join-Path -Path $ScriptBase -ChildPath "Setup\SetupExecutables.ps1"
if (Test-Path $setupExecutablesScript) {
    Write-Host "Executing: $setupExecutablesScript"
    try {
        & $setupExecutablesScript -ErrorAction Stop
    } catch {
        Write-Warning ("Error executing {0}: {1}" -f $setupExecutablesScript, $_)
    }
} else {
    Write-Warning "SetupExecutables.ps1 not found at: $setupExecutablesScript"
}

# --- Ensure Package Managers and Core Tools ---
$packageManagerSetupScript = Join-Path -Path $ScriptBase -ChildPath "Setup\Ensure-PackageManagers.ps1"
if (Test-Path $packageManagerSetupScript) {
    Write-Host "--- Ensuring package managers are available... ---" -ForegroundColor Cyan
    Write-Host "Executing: $packageManagerSetupScript"
    . $packageManagerSetupScript
} else {
    Write-Warning "Ensure-PackageManagers.ps1 not found at $packageManagerSetupScript"
}

# --- Package-list management & installation ---
$installPackagesScript = Join-Path -Path $ScriptBase -ChildPath "Setup\Install-Packages.ps1"
if (Test-Path $installPackagesScript) {
    Write-Host "--- Installing packages from lists... ---" -ForegroundColor Cyan
    Write-Host "Executing: $installPackagesScript"
    . $installPackagesScript
} else {
    Write-Warning "Install-Packages.ps1 not found at $installPackagesScript"
}

# --- Update Windows PATH for newly installed tools (e.g., Cygwin) ---
$updateEnvPathsScript = Join-Path -Path $ScriptBase -ChildPath "Setup\Update-EnvironmentPaths.ps1"
if (Test-Path $updateEnvPathsScript) {
    Write-Host "--- Updating environment paths... ---" -ForegroundColor Cyan
    Write-Host "Executing: $updateEnvPathsScript"
    . $updateEnvPathsScript
} else {
    Write-Warning "Update-EnvironmentPaths.ps1 not found at $updateEnvPathsScript"
}

# --- WSL Setup (Simplified and Optional by Default) ---
$EnsureWSLBasicsScriptPath = Join-Path -Path $ScriptBase -ChildPath "Setup\Ensure-WSLBasics.ps1"

if (Test-Path $EnsureWSLBasicsScriptPath) {
    Write-Host "--- WSL2 Basic Setup ---" -ForegroundColor Cyan
    $runWslSetup = if ($IncludeWslSetup) {
        'y'
    } elseif ($NonInteractive) {
        'n'
    } else {
        Read-Host "Do you want to run the basic WSL2 setup (ensures WSL/Ubuntu, OpenSSH server, and SSH port forwarding)? (y/N)"
    }
    if ($runWslSetup -eq 'y') {
        $shouldProcess = if ($PSCmdlet) {
            $PSCmdlet.ShouldProcess("WSL Basic Setup", "Execute Ensure-WSLBasics.ps1 from $EnsureWSLBasicsScriptPath")
        } else { $true }
        if ($shouldProcess) {
            Write-Host "Executing: $EnsureWSLBasicsScriptPath"
            try {
                & $EnsureWSLBasicsScriptPath -ErrorAction Stop
                Write-Host "Basic WSL2 setup script finished." -ForegroundColor Green
            } catch {
                Write-Warning ("Error during basic WSL2 setup ({0}): {1}" -f $EnsureWSLBasicsScriptPath, $_)
            }
        }
    } else {
        Write-Host "Skipping basic WSL2 setup." -ForegroundColor DarkGray
        Write-Host "If you need to set up WSL2 SSH forwarding, you can run '$EnsureWSLBasicsScriptPath' manually as Administrator."
    }
} else {
    Write-Warning "WSL Basic Setup script (Ensure-WSLBasics.ps1) not found at: $EnsureWSLBasicsScriptPath"
}

# --- Run OTHER Scheduled Task Setups ---
Write-Host "--- Processing other scheduled task setup scripts... ---" -ForegroundColor Cyan
$setupFiles = Get-ChildItem -Path $ScriptBase -Filter "SetupSchedule.ps1" -Recurse -ErrorAction SilentlyContinue

foreach ($file in $setupFiles) {
    if ($file.FullName -notlike "*Scripts\WSL2IPUpdater\SetupSchedule.ps1*") {
        Write-Host "Executing scheduled task setup: $($file.FullName)"
        try {
            & $file.FullName -ErrorAction Stop
        } catch {
            Write-Warning ("Error executing {0}: {1}" -f $file.FullName, $_)
        }
    } else {
        Write-Host "Skipping $($file.FullName) here (handled by Ensure-WSLBasics.ps1 if user chose to run WSL setup)." -ForegroundColor DarkGray
    }
}

Write-Host "--- Main Setup.ps1 script finished. ---" -ForegroundColor Green
