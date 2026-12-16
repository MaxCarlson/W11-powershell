# File: Setup-NoAdmin.ps1
# Non-Administrator Setup Script
# Performs idempotent user-level configuration without prompts or network installs by default.

[CmdletBinding()]
param(
    [string[]]$AgentLinkLocations = @(),
    [string]$ProfilePath,
    [switch]$NoPersistEnv,
    [switch]$SkipRepoEnv,
    [switch]$InstallTools,
    [switch]$TestProfile
)

$ErrorActionPreference = 'Stop'

$ScriptBase = $PSScriptRoot
Write-Host "Setup script running from: $ScriptBase" -ForegroundColor Cyan

# --- Shared user-level setup (same core as admin script) ---
$sharedUserSetup = Join-Path $ScriptBase "Setup\UserSetupCore.ps1"
if (Test-Path -LiteralPath $sharedUserSetup -PathType Leaf) {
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

# --- PowerShell + PSReadLine (current user scope) ---
# PowerShell 7+ bundles PSReadLine; only check/install on legacy Windows PowerShell when -InstallTools is requested.
Write-Host ""
Write-Host "--- Checking PowerShell + PSReadLine (user) ---" -ForegroundColor Cyan
if ($PSVersionTable.PSVersion.Major -ge 7 -or (Get-Module -ListAvailable -Name PSReadLine)) {
    Write-Host "PSReadLine already available." -ForegroundColor DarkGray
} elseif ($InstallTools) {
    try {
        Install-Module -Name PSReadLine -Force -Scope CurrentUser -AllowClobber -ErrorAction Stop
        Write-Host "PSReadLine installed for current user." -ForegroundColor Green
    } catch {
        Write-Warning "PSReadLine installation (user) failed: $_"
    }
} else {
    Write-Host "PSReadLine not found; re-run with -InstallTools to install for CurrentUser." -ForegroundColor DarkYellow
}

# --- Integration with scripts repo ---
Write-Host ""
Write-Host "--- Checking integration with scripts repo... ---" -ForegroundColor Cyan
$scriptsDir = Join-Path (Split-Path $ScriptBase -Parent) "scripts"
if (Test-Path -LiteralPath $scriptsDir -PathType Container) {
    Write-Host "OK: Found scripts repo at: $scriptsDir" -ForegroundColor Green
} else {
    Write-Host "Scripts repo not found at expected location: $scriptsDir" -ForegroundColor DarkGray
}

# --- Environment Check ---
Write-Host ""
Write-Host "--- Environment Check ---" -ForegroundColor Cyan
$tools = @{
    "oh-my-posh" = "Oh My Posh (prompt theme)"
    "eza"        = "Modern replacement for ls"
    "zoxide"     = "Smarter cd command"
    "fnm"        = "Fast Node Manager"
    "git"        = "Git"
    "python"     = "Python"
}

$missingTools = @()
foreach ($tool in $tools.Keys) {
    if (Get-Command $tool -ErrorAction SilentlyContinue) {
        Write-Host "  OK: $tool - $($tools[$tool])" -ForegroundColor Green
    } else {
        Write-Host "  MISSING: $tool - $($tools[$tool])" -ForegroundColor DarkGray
        $missingTools += $tool
    }
}

# --- Optional Tool Installation (opt-in only, never prompts interactively) ---
if ($InstallTools -and $missingTools.Count -gt 0) {
    Write-Host ""
    Write-Host "--- Optional Tool Installation ---" -ForegroundColor Cyan
    $wingetPackages = @{
        "oh-my-posh" = "JanDeDobbeleer.OhMyPosh"
        "eza"        = "eza-community.eza"
        "zoxide"     = "ajeetdsouza.zoxide"
        "fnm"        = "Schniz.fnm"
        "git"        = "Git.Git"
    }

    foreach ($tool in $missingTools) {
        if ($wingetPackages.ContainsKey($tool)) {
            Write-Host "Installing $tool..." -ForegroundColor Cyan
            try {
                winget install --id $wingetPackages[$tool] -e --silent --accept-package-agreements --accept-source-agreements
                Write-Host "  OK: $tool installed" -ForegroundColor Green
            } catch {
                Write-Warning "Failed to install $tool : $_"
            }
        }
    }

    if ($missingTools -contains "oh-my-posh" -and (Get-Command oh-my-posh -ErrorAction SilentlyContinue)) {
        $themesPath = Join-Path $env:LOCALAPPDATA "Programs\oh-my-posh\themes"
        if (Test-Path -LiteralPath $themesPath -PathType Container) {
            if (-not $NoPersistEnv) {
                [System.Environment]::SetEnvironmentVariable('POSH_THEMES_PATH', $themesPath, [System.EnvironmentVariableTarget]::User)
            }
            Write-Host "  OK: POSH_THEMES_PATH set to $themesPath" -ForegroundColor Green
        }
    }
}

Write-Host ""
Write-Host "--- Setup Complete (Non-Admin Mode) ---" -ForegroundColor Green
Write-Host "  PWSH_REPO = $ScriptBase" -ForegroundColor Yellow

if ($TestProfile) {
    $resolvedProfile = if (-not [string]::IsNullOrWhiteSpace($ProfilePath)) {
        $ProfilePath
    } else {
        $docs = [Environment]::GetFolderPath('MyDocuments')
        if ([string]::IsNullOrWhiteSpace($docs)) { $docs = Join-Path $HOME 'Documents' }
        Join-Path $docs "PowerShell\Microsoft.PowerShell_profile.ps1"
    }
    Write-Host "Testing profile load ($resolvedProfile)..." -ForegroundColor Cyan
    . $resolvedProfile
    Write-Host "OK: Profile loaded successfully!" -ForegroundColor Green
}

Write-Host ""
Write-Host "--- Done ---" -ForegroundColor Green
