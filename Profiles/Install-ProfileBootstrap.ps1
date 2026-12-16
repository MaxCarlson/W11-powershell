<#
.SYNOPSIS
    Installs, verifies, rolls back, or uninstalls a durable PowerShell
    bootstrap block that dot-sources W11-powershell\Profiles\CustomProfile.ps1.

.DESCRIPTION
    Manages a bounded `# w11-powershell begin` / `# w11-powershell end` block
    in the installed PowerShell profile file(s), preserving surrounding user
    customizations and sibling managed blocks (such as `# dev-environment begin/end`).
    Dry-run by default; pass -Apply to perform filesystem changes.

.EXAMPLE
    .\Profiles\Install-ProfileBootstrap.ps1
    # Dry-run preview of installing the bootstrap block.

.EXAMPLE
    .\Profiles\Install-ProfileBootstrap.ps1 -Action Verify
    # Verifies whether the installed profile contains a valid bootstrap block.

.EXAMPLE
    .\Profiles\Install-ProfileBootstrap.ps1 -Action Install -Apply
    # Backs up any modified profile and installs/updates the bootstrap block.

.EXAMPLE
    .\Profiles\Install-ProfileBootstrap.ps1 -Action Uninstall -Apply
    # Removes only the w11-powershell managed block, preserving all other lines.

.EXAMPLE
    .\Profiles\Install-ProfileBootstrap.ps1 -Action Rollback -Apply
    # Restores the most recent timestamped backup.
#>

[CmdletBinding()]
param(
    [ValidateSet('Install', 'Verify', 'Rollback', 'Uninstall')]
    [string]$Action = 'Install',

    [string[]]$ProfilePaths,

    [switch]$IncludeWindowsPowerShell,

    [string]$RepoRoot = (Split-Path $PSScriptRoot -Parent),

    [string]$BackupDir,

    [string]$BackupPath,

    [switch]$Apply,

    [switch]$PassThru
)

Set-StrictMode -Version Latest

$script:BlockBegin = '# w11-powershell begin'
$script:BlockEnd = '# w11-powershell end'
$script:BootstrapMarker = '# W11-POWERSHELL DURABLE BOOTSTRAP PROFILE v1'
$script:LegacyBackupDir = Join-Path $PSScriptRoot 'ProfileBackup'

if ([string]::IsNullOrWhiteSpace($BackupDir)) {
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $BackupDir = Join-Path $env:LOCALAPPDATA 'W11-powershell\ProfileBackup'
    } else {
        $BackupDir = Join-Path $HOME '.local\state\W11-powershell\ProfileBackup'
    }
}

function Resolve-DocumentsDir {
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

function Get-TargetProfilePaths {
    if ($ProfilePaths -and $ProfilePaths.Count -gt 0) {
        return @($ProfilePaths)
    }

    $docsDir = Resolve-DocumentsDir
    $paths = [System.Collections.Generic.List[string]]::new()
    $paths.Add((Join-Path $docsDir 'PowerShell\Microsoft.PowerShell_profile.ps1'))
    if ($IncludeWindowsPowerShell) {
        $paths.Add((Join-Path $docsDir 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1'))
    }
    return $paths.ToArray()
}

function Get-BootstrapBodyLines {
    return @(
        $script:BootstrapMarker
        '# Resolves the active W11-powershell checkout and dot-sources Profiles\CustomProfile.ps1.'
        '$script:__w11Candidates = [System.Collections.Generic.List[string]]::new()'
        'foreach ($__candidate in @('
        '    $env:PWSH_REPO,'
        "    [Environment]::GetEnvironmentVariable('PWSH_REPO', 'User'),"
        "    [Environment]::GetEnvironmentVariable('PWSH_REPO', 'Machine'),"
        "    (Join-Path `$HOME 'src\W11-powershell'),"
        "    (Join-Path `$HOME 'Repos\W11-powershell'),"
        "    'C:\Projects\W11-powershell'"
        ')) {'
        '    if (-not [string]::IsNullOrWhiteSpace($__candidate) -and -not $script:__w11Candidates.Contains($__candidate)) {'
        '        $script:__w11Candidates.Add($__candidate)'
        '    }'
        '}'
        ''
        '$script:__w11CustomProfile = $null'
        'foreach ($__repoRoot in $script:__w11Candidates) {'
        "    `$__probe = Join-Path `$__repoRoot 'Profiles\CustomProfile.ps1'"
        '    if (Test-Path -LiteralPath $__probe -PathType Leaf) {'
        '        $script:__w11CustomProfile = $__probe'
        '        break'
        '    }'
        '}'
        ''
        'if (-not $script:__w11CustomProfile) {'
        '    $__searched = $script:__w11Candidates -join ", "'
        '    Write-Error "W11-powershell CustomProfile.ps1 not found. Checked: $__searched. Set `$env:PWSH_REPO or clone W11-powershell."'
        '    return'
        '}'
        ''
        'if ($PSCommandPath -and ([System.IO.Path]::GetFullPath($script:__w11CustomProfile) -ieq [System.IO.Path]::GetFullPath($PSCommandPath))) {'
        '    Write-Error "Refusing recursive profile load: $script:__w11CustomProfile points to itself."'
        '    return'
        '}'
        ''
        '. $script:__w11CustomProfile'
    )
}

function Get-ManagedBlockText {
    param([string]$Newline = "`r`n")
    $lines = @($script:BlockBegin) + (Get-BootstrapBodyLines) + @($script:BlockEnd)
    return ($lines -join $Newline) + $Newline
}

function Split-ProfileLines {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) {
        return @()
    }
    return @($Text.Replace("`r`n", "`n").TrimEnd("`n") -split "`n")
}

function Inspect-ManagedBlock {
    param([string]$Text)

    $lines = @(Split-ProfileLines -Text $Text)
    $beginIndices = [System.Collections.Generic.List[int]]::new()
    $endIndices = [System.Collections.Generic.List[int]]::new()

    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -eq $script:BlockBegin) {
            $beginIndices.Add($i)
        } elseif ($lines[$i] -eq $script:BlockEnd) {
            $endIndices.Add($i)
        }
    }

    if ($beginIndices.Count -eq 0 -and $endIndices.Count -eq 0) {
        return [pscustomobject]@{
            State      = 'Absent'
            Lines      = $lines
            BeginIndex = -1
            EndIndex   = -1
        }
    }

    if ($beginIndices.Count -ne 1 -or $endIndices.Count -ne 1 -or $endIndices[0] -lt $beginIndices[0]) {
        return [pscustomobject]@{
            State      = 'Malformed'
            Lines      = $lines
            BeginIndex = -1
            EndIndex   = -1
        }
    }

    $start = $beginIndices[0]
    $stop = $endIndices[0]
    $inner = if (($stop - $start) -gt 1) {
        @($lines[($start + 1)..($stop - 1)])
    } else {
        @()
    }
    $expectedInner = Get-BootstrapBodyLines
    $matchesExpected = ($inner.Count -eq $expectedInner.Count) -and (($inner -join "`n") -eq ($expectedInner -join "`n"))

    return [pscustomobject]@{
        State      = if ($matchesExpected) { 'Current' } else { 'Outdated' }
        Lines      = $lines
        BeginIndex = $start
        EndIndex   = $stop
    }
}

function Test-ProfilePathSafe {
    param([string]$TargetPath)

    if (-not (Test-Path -LiteralPath $TargetPath)) {
        return $true
    }
    $item = Get-Item -LiteralPath $TargetPath -Force -ErrorAction Stop
    if ($item.PSIsContainer) {
        return $false
    }
    if ($null -ne $item.LinkType) {
        return $false
    }
    return $true
}

function New-TimestampedBackupPath {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$Directory
    )

    $leaf = Split-Path -Path $TargetPath -Leaf
    $stamp = (Get-Date).ToString('yyyy-MM-dd_HH-mm-ss')
    return (Join-Path $Directory "$stamp-$leaf")
}

function Find-LatestBackup {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string[]]$Directories
    )

    $leaf = Split-Path -Path $TargetPath -Leaf
    $candidates = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    foreach ($dir in $Directories) {
        if (-not [string]::IsNullOrWhiteSpace($dir) -and (Test-Path -LiteralPath $dir -PathType Container)) {
            Get-ChildItem -LiteralPath $dir -Filter "*-$leaf" -File -ErrorAction SilentlyContinue |
                ForEach-Object { $candidates.Add($_) }
        }
    }
    return ($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
}

function Format-JoinedLines {
    param(
        [string[]]$Lines,
        [string]$Newline = "`r`n"
    )
    $cleaned = @($Lines)
    while ($cleaned.Count -gt 0 -and [string]::IsNullOrEmpty($cleaned[0])) {
        $cleaned = if ($cleaned.Count -gt 1) { @($cleaned[1..($cleaned.Count - 1)]) } else { @() }
    }
    while ($cleaned.Count -gt 0 -and [string]::IsNullOrEmpty($cleaned[$cleaned.Count - 1])) {
        $cleaned = if ($cleaned.Count -gt 1) { @($cleaned[0..($cleaned.Count - 2)]) } else { @() }
    }
    if ($cleaned.Count -eq 0) {
        return ''
    }
    return ($cleaned -join $Newline) + $Newline
}

$expectedBody = (Get-BootstrapBodyLines) -join "`n"
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$targets = Get-TargetProfilePaths
$results = [System.Collections.Generic.List[pscustomobject]]::new()
$actionFailed = $false

foreach ($targetPath in $targets) {
    if (-not (Test-ProfilePathSafe -TargetPath $targetPath)) {
        Write-Error "Refusing to inspect or modify linked/directory profile path: $targetPath"
        $actionFailed = $true
        $results.Add([pscustomobject]@{
            Action      = $Action
            ProfilePath = $targetPath
            Status      = 'UnsafeTarget'
            Applied     = $false
            BackupPath  = $null
        })
        continue
    }

    $exists = Test-Path -LiteralPath $targetPath -PathType Leaf
    $rawContent = if ($exists) {
        Get-Content -LiteralPath $targetPath -Raw -Encoding UTF8
    } else {
        ''
    }
    if ($null -eq $rawContent) {
        $rawContent = ''
    }
    $newline = if ($rawContent.Contains("`r`n") -or -not $rawContent.Contains("`n")) { "`r`n" } else { "`n" }
    $inspection = Inspect-ManagedBlock -Text $rawContent

    if ($Action -eq 'Verify') {
        $repoCustom = Join-Path $RepoRoot 'Profiles\CustomProfile.ps1'
        $repoExists = Test-Path -LiteralPath $repoCustom -PathType Leaf
        $status = if (-not $exists) {
            'Missing'
        } elseif ($inspection.State -eq 'Malformed') {
            'MalformedBlock'
        } elseif ($inspection.State -eq 'Current' -and $repoExists) {
            'ValidBootstrap'
        } elseif ($inspection.State -eq 'Current') {
            'BootstrapMissingRepoProfile'
        } else {
            'StaleOrCustom'
        }
        if ($status -ne 'ValidBootstrap') {
            $actionFailed = $true
        }
        Write-Host ("[{0}] {1}" -f $status, $targetPath)
        $results.Add([pscustomobject]@{
            Action      = 'Verify'
            ProfilePath = $targetPath
            Status      = $status
            Applied     = $false
            BackupPath  = $null
        })
        continue
    }

    if ($Action -eq 'Install') {
        if ($inspection.State -eq 'Malformed') {
            Write-Error "Existing w11-powershell managed block in '$targetPath' is malformed; refusing modification."
            $actionFailed = $true
            $results.Add([pscustomobject]@{
                Action      = 'Install'
                ProfilePath = $targetPath
                Status      = 'MalformedBlock'
                Applied     = $false
                BackupPath  = $null
            })
            continue
        }

        if ($inspection.State -eq 'Current') {
            Write-Host "[OK] Already up-to-date bootstrap: $targetPath" -ForegroundColor Green
            $results.Add([pscustomobject]@{
                Action      = 'Install'
                ProfilePath = $targetPath
                Status      = 'AlreadyInstalled'
                Applied     = $false
                BackupPath  = $null
            })
            continue
        }

        $blockLines = @($script:BlockBegin) + (Get-BootstrapBodyLines) + @($script:BlockEnd)
        if ($inspection.State -eq 'Outdated') {
            $before = if ($inspection.BeginIndex -gt 0) { @($inspection.Lines[0..($inspection.BeginIndex - 1)]) } else { @() }
            $after = if ($inspection.EndIndex -lt ($inspection.Lines.Count - 1)) { @($inspection.Lines[($inspection.EndIndex + 1)..($inspection.Lines.Count - 1)]) } else { @() }
            $updatedLines = $before + $blockLines + $after
            $newContent = Format-JoinedLines -Lines $updatedLines -Newline $newline
        } else {
            $norm = $rawContent.Replace("`r`n", "`n").TrimEnd()
            if ($norm -eq $expectedBody) {
                # Cleanly upgrade legacy unmarked v1 bootstrap in place.
                $newContent = Get-ManagedBlockText -Newline $newline
            } elseif ([string]::IsNullOrWhiteSpace($rawContent)) {
                $newContent = Get-ManagedBlockText -Newline $newline
            } else {
                # Preserve existing user lines and any sibling managed blocks (e.g. dev-environment).
                $updatedLines = @($inspection.Lines) + @('') + $blockLines
                $newContent = Format-JoinedLines -Lines $updatedLines -Newline $newline
            }
        }

        $plannedBackup = if ($exists) { New-TimestampedBackupPath -TargetPath $targetPath -Directory $BackupDir } else { $null }
        if (-not $Apply) {
            Write-Host "[DRY-RUN] Would install durable bootstrap block at: $targetPath" -ForegroundColor Yellow
            if ($plannedBackup) {
                Write-Host "[DRY-RUN] Would back up existing profile to: $plannedBackup" -ForegroundColor Yellow
            }
            $results.Add([pscustomobject]@{
                Action      = 'Install'
                ProfilePath = $targetPath
                Status      = 'DryRun'
                Applied     = $false
                BackupPath  = $plannedBackup
            })
            continue
        }

        $parentDir = Split-Path -Path $targetPath -Parent
        if (-not (Test-Path -LiteralPath $parentDir -PathType Container)) {
            $null = New-Item -Path $parentDir -ItemType Directory -Force
        }
        if ($exists) {
            if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) {
                $null = New-Item -Path $BackupDir -ItemType Directory -Force
            }
            Copy-Item -LiteralPath $targetPath -Destination $plannedBackup -Force
            Write-Host "[BACKUP] Saved existing profile to: $plannedBackup" -ForegroundColor Cyan
        }

        [System.IO.File]::WriteAllText($targetPath, $newContent, $utf8NoBom)
        Write-Host "[INSTALLED] Durable bootstrap block written to: $targetPath" -ForegroundColor Green
        $results.Add([pscustomobject]@{
            Action      = 'Install'
            ProfilePath = $targetPath
            Status      = 'Installed'
            Applied     = $true
            BackupPath  = $plannedBackup
        })
        continue
    }

    if ($Action -eq 'Uninstall') {
        if (-not $exists -or $inspection.State -eq 'Absent') {
            Write-Host "[OK] No w11-powershell managed block present: $targetPath" -ForegroundColor DarkGray
            $results.Add([pscustomobject]@{
                Action      = 'Uninstall'
                ProfilePath = $targetPath
                Status      = 'AlreadyAbsent'
                Applied     = $false
                BackupPath  = $null
            })
            continue
        }

        if ($inspection.State -eq 'Malformed') {
            Write-Error "Existing w11-powershell managed block in '$targetPath' is malformed; refusing removal."
            $actionFailed = $true
            $results.Add([pscustomobject]@{
                Action      = 'Uninstall'
                ProfilePath = $targetPath
                Status      = 'MalformedBlock'
                Applied     = $false
                BackupPath  = $null
            })
            continue
        }

        $before = if ($inspection.BeginIndex -gt 0) { @($inspection.Lines[0..($inspection.BeginIndex - 1)]) } else { @() }
        $after = if ($inspection.EndIndex -lt ($inspection.Lines.Count - 1)) { @($inspection.Lines[($inspection.EndIndex + 1)..($inspection.Lines.Count - 1)]) } else { @() }
        $newContent = Format-JoinedLines -Lines ($before + $after) -Newline $newline
        $plannedBackup = New-TimestampedBackupPath -TargetPath $targetPath -Directory $BackupDir

        if (-not $Apply) {
            Write-Host "[DRY-RUN] Would remove w11-powershell managed block from: $targetPath" -ForegroundColor Yellow
            $results.Add([pscustomobject]@{
                Action      = 'Uninstall'
                ProfilePath = $targetPath
                Status      = 'DryRun'
                Applied     = $false
                BackupPath  = $plannedBackup
            })
            continue
        }

        if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) {
            $null = New-Item -Path $BackupDir -ItemType Directory -Force
        }
        Copy-Item -LiteralPath $targetPath -Destination $plannedBackup -Force
        [System.IO.File]::WriteAllText($targetPath, $newContent, $utf8NoBom)
        Write-Host "[UNINSTALLED] Removed w11-powershell managed block from: $targetPath" -ForegroundColor Green
        $results.Add([pscustomobject]@{
            Action      = 'Uninstall'
            ProfilePath = $targetPath
            Status      = 'Uninstalled'
            Applied     = $true
            BackupPath  = $plannedBackup
        })
        continue
    }

    if ($Action -eq 'Rollback') {
        $sourceBackup = if ($BackupPath) {
            if (Test-Path -LiteralPath $BackupPath -PathType Leaf) { Get-Item -LiteralPath $BackupPath } else { $null }
        } else {
            Find-LatestBackup -TargetPath $targetPath -Directories @($BackupDir, $script:LegacyBackupDir)
        }

        if (-not $sourceBackup) {
            Write-Error "No backup found to restore for: $targetPath"
            $actionFailed = $true
            $results.Add([pscustomobject]@{
                Action      = 'Rollback'
                ProfilePath = $targetPath
                Status      = 'NoBackupFound'
                Applied     = $false
                BackupPath  = $null
            })
            continue
        }

        if (-not $Apply) {
            Write-Host "[DRY-RUN] Would restore '$($sourceBackup.FullName)' -> '$targetPath'" -ForegroundColor Yellow
            $results.Add([pscustomobject]@{
                Action      = 'Rollback'
                ProfilePath = $targetPath
                Status      = 'DryRun'
                Applied     = $false
                BackupPath  = $sourceBackup.FullName
            })
            continue
        }

        $parentDir = Split-Path -Path $targetPath -Parent
        if (-not (Test-Path -LiteralPath $parentDir -PathType Container)) {
            $null = New-Item -Path $parentDir -ItemType Directory -Force
        }
        Copy-Item -LiteralPath $sourceBackup.FullName -Destination $targetPath -Force
        Write-Host "[ROLLED BACK] Restored '$($sourceBackup.FullName)' -> '$targetPath'" -ForegroundColor Green
        $results.Add([pscustomobject]@{
            Action      = 'Rollback'
            ProfilePath = $targetPath
            Status      = 'RolledBack'
            Applied     = $true
            BackupPath  = $sourceBackup.FullName
        })
    }
}

if ($PassThru) {
    $results.ToArray()
}

if ($actionFailed) {
    exit 1
}
exit 0
