# Shared user-level setup tasks used by both admin and non-admin installers.
param(
    [string]$ScriptBase = $PSScriptRoot,
    [switch]$PersistEnv = $true,
    [switch]$EnsureProfileLink = $true,
    [switch]$ConfigureRepoEnv = $true,
    [string[]]$AgentLinkLocations = @(),
    [string]$ProfilePath,
    [switch]$SkipProfileBackup
)

function Resolve-UserDocumentsDirectory {
    $realUserProfile = [Environment]::GetFolderPath('UserProfile')
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE) -and
        -not [string]::IsNullOrWhiteSpace($realUserProfile) -and
        -not [StringComparer]::OrdinalIgnoreCase.Equals($env:USERPROFILE.TrimEnd('\'), $realUserProfile.TrimEnd('\'))) {
        return (Join-Path $env:USERPROFILE 'Documents')
    }
    $docs = [Environment]::GetFolderPath('MyDocuments')
    if (-not [string]::IsNullOrWhiteSpace($docs)) {
        return $docs
    }
    return (Join-Path $HOME 'Documents')
}

function Invoke-UserSetupCore {
    param(
        [string]$ScriptBase,
        [switch]$PersistEnv,
        [switch]$EnsureProfileLink,
        [switch]$ConfigureRepoEnv,
        [string[]]$AgentLinkLocations,
        [string]$ProfilePath
    )

    Write-Host "--- User setup (shared) ---" -ForegroundColor Cyan

    # Session + user environment variable
    $env:PWSH_REPO = $ScriptBase
    Write-Host "PWSH_REPO (session) => $ScriptBase" -ForegroundColor DarkGray
    if ($PersistEnv) {
        try {
            [System.Environment]::SetEnvironmentVariable('PWSH_REPO', $ScriptBase, [System.EnvironmentVariableTarget]::User)
            Write-Host "PWSH_REPO (user) persisted." -ForegroundColor Green
        } catch {
            Write-Warning ("Could not persist PWSH_REPO: {0}" -f $_)
        }
    }

    # Optional repo env resolution (uses scripts/pwsh/ResolveRepoPaths.ps1 if present)
    if ($ConfigureRepoEnv) {
        $scriptsRepo = Join-Path (Split-Path $ScriptBase -Parent) "scripts"
        $resolver = Join-Path $scriptsRepo "pwsh\ResolveRepoPaths.ps1"
        if (Test-Path $resolver) {
            try {
                . $resolver
                $persistScopes = if ($PersistEnv) { @('User') } else { @() }
                Initialize-RepoEnvironment -AnchorPath $ScriptBase -AnchorRepoName 'W11-powershell' -PersistScopes $persistScopes | Out-Null
                Write-Host "Repo environment variables synchronized." -ForegroundColor Green
            } catch {
                Write-Warning ("Repo environment sync failed: {0}" -f $_)
            }
        }
    }

    # Ensure durable bootstrap profile block (never overwrite user lines or DevEnv block)
    if ($EnsureProfileLink) {
        $profileTarget = Join-Path $ScriptBase "Profiles\CustomProfile.ps1"
        $bootstrapScript = Join-Path $ScriptBase "Profiles\Install-ProfileBootstrap.ps1"
        $resolvedProfilePath = if (-not [string]::IsNullOrWhiteSpace($ProfilePath)) {
            $ProfilePath
        } else {
            Join-Path (Resolve-UserDocumentsDirectory) "PowerShell\Microsoft.PowerShell_profile.ps1"
        }
        $profileParent = Split-Path $resolvedProfilePath -Parent
        if (-not (Test-Path -LiteralPath $profileParent -PathType Container)) {
            New-Item -ItemType Directory -Path $profileParent -Force | Out-Null
        }
        if (-not (Test-Path -LiteralPath $profileTarget -PathType Leaf)) {
            Write-Warning "CustomProfile.ps1 not found at $profileTarget"
        } elseif (-not (Test-Path -LiteralPath $bootstrapScript -PathType Leaf)) {
            Write-Warning "Install-ProfileBootstrap.ps1 not found at $bootstrapScript"
        } else {
            & $bootstrapScript -Action Install -ProfilePaths @($resolvedProfilePath) -RepoRoot $ScriptBase -Apply
            if ($LASTEXITCODE -ne 0) {
                throw "Install-ProfileBootstrap.ps1 failed with exit code $LASTEXITCODE"
            }
        }
    }

    # Agent instructions are owned by dotfiles / local-agent unless explicitly requested.
    if ($AgentLinkLocations -and $AgentLinkLocations.Count -gt 0) {
        $agentLinkScript = Join-Path $ScriptBase "Profiles\Ensure-AgentLinks.ps1"
        if (Test-Path -LiteralPath $agentLinkScript -PathType Leaf) {
            try {
                & $agentLinkScript -Locations $AgentLinkLocations -NonInteractive
            } catch {
                Write-Warning ("Failed to link AGENTS.md into requested locations: {0}" -f $_)
            }
        } else {
            Write-Warning "Agent linking script not found at $agentLinkScript"
        }
    }

    Write-Host "--- User setup complete ---" -ForegroundColor Cyan
}

Invoke-UserSetupCore -ScriptBase $ScriptBase -PersistEnv:$PersistEnv -EnsureProfileLink:$EnsureProfileLink -ConfigureRepoEnv:$ConfigureRepoEnv -AgentLinkLocations $AgentLinkLocations -ProfilePath $ProfilePath
