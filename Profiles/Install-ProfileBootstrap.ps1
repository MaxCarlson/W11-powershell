<#
.SYNOPSIS
    Installs, verifies, rolls back, or uninstalls a durable PowerShell
    bootstrap block that dot-sources W11-powershell\Profiles\CustomProfile.ps1.

.DESCRIPTION
    Manages a bounded `# w11-powershell begin` / `# w11-powershell end` block
    in the installed PowerShell profile file(s), preserving surrounding user
    customizations and sibling managed blocks (such as `# dev-environment begin/end`).
    Dry-run by default; pass -Apply to perform filesystem changes.
    Prefer -Action Uninstall -Apply to remove only the w11-powershell block;
    -Action Rollback -Apply performs whole-file restoration from a target-specific
    backup and refuses to overwrite subsequent non-W11/DevEnv changes unless -Force is passed.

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

    [string]$LegacyBackupDir = (Join-Path $PSScriptRoot 'ProfileBackup'),

    [string]$BackupPath,

    [switch]$Apply,

    [switch]$Force,

    [switch]$PassThru
)

Set-StrictMode -Version Latest

$script:BlockBegin = '# w11-powershell begin'
$script:BlockEnd = '# w11-powershell end'
$script:BootstrapMarker = '# W11-POWERSHELL DURABLE BOOTSTRAP PROFILE v1'
$script:LegacyBackupDir = $LegacyBackupDir
$script:ReservedBackupPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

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

function Find-ExactSubsequenceIndices {
    param(
        [string[]]$Lines,
        [string[]]$Pattern
    )
    $matchesList = [System.Collections.Generic.List[int]]::new()
    if (-not $Lines -or -not $Pattern -or $Pattern.Count -eq 0 -or $Lines.Count -lt $Pattern.Count) {
        return @()
    }
    $maxStart = $Lines.Count - $Pattern.Count
    for ($i = 0; $i -le $maxStart; $i++) {
        $allMatch = $true
        for ($j = 0; $j -lt $Pattern.Count; $j++) {
            if ($Lines[$i + $j] -ne $Pattern[$j]) {
                $allMatch = $false
                break
            }
        }
        if ($allMatch) {
            [void]$matchesList.Add($i)
        }
    }
    return $matchesList.ToArray()
}

function Test-HasLegacyBootstrapIndicators {
    param([string[]]$Lines)
    foreach ($line in @($Lines)) {
        if ($line -match '^\s*#\s*W11-POWERSHELL DURABLE BOOTSTRAP PROFILE\b' -or
            $line -match '\$script:__w11(?:Candidates|CustomProfile)\b') {
            return $true
        }
    }
    return $false
}

function Inspect-ManagedBlock {
    param([string]$Text)

    $lines = @(Split-ProfileLines -Text $Text)
    $beginIndices = [System.Collections.Generic.List[int]]::new()
    $endIndices = [System.Collections.Generic.List[int]]::new()
    $expectedInner = Get-BootstrapBodyLines

    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -eq $script:BlockBegin) {
            $beginIndices.Add($i)
        } elseif ($lines[$i] -eq $script:BlockEnd) {
            $endIndices.Add($i)
        }
    }

    if ($beginIndices.Count -eq 0 -and $endIndices.Count -eq 0) {
        $legacyStarts = @(Find-ExactSubsequenceIndices -Lines $lines -Pattern $expectedInner)
        if ($legacyStarts.Count -eq 1) {
            $start = $legacyStarts[0]
            $stop = $start + $expectedInner.Count - 1
            $outsideLines = @()
            if ($start -gt 0) {
                $outsideLines += @($lines[0..($start - 1)])
            }
            if ($stop -lt ($lines.Count - 1)) {
                $outsideLines += @($lines[($stop + 1)..($lines.Count - 1)])
            }
            if (Test-HasLegacyBootstrapIndicators -Lines $outsideLines) {
                return [pscustomobject]@{
                    State      = 'AmbiguousLegacy'
                    Lines      = $lines
                    BeginIndex = -1
                    EndIndex   = -1
                }
            }
            return [pscustomobject]@{
                State      = 'LegacyUnmarked'
                Lines      = $lines
                BeginIndex = $start
                EndIndex   = $stop
            }
        }
        if ($legacyStarts.Count -gt 1 -or (Test-HasLegacyBootstrapIndicators -Lines $lines)) {
            return [pscustomobject]@{
                State      = 'AmbiguousLegacy'
                Lines      = $lines
                BeginIndex = -1
                EndIndex   = -1
            }
        }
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
    $outsideLines = @()
    if ($start -gt 0) {
        $outsideLines += @($lines[0..($start - 1)])
    }
    if ($stop -lt ($lines.Count - 1)) {
        $outsideLines += @($lines[($stop + 1)..($lines.Count - 1)])
    }
    if (Test-HasLegacyBootstrapIndicators -Lines $outsideLines) {
        return [pscustomobject]@{
            State      = 'AmbiguousLegacy'
            Lines      = $lines
            BeginIndex = -1
            EndIndex   = -1
        }
    }

    $inner = if (($stop - $start) -gt 1) {
        @($lines[($start + 1)..($stop - 1)])
    } else {
        @()
    }
    $matchesExpected = ($inner.Count -eq $expectedInner.Count) -and (($inner -join "`n") -eq ($expectedInner -join "`n"))

    return [pscustomobject]@{
        State      = if ($matchesExpected) { 'Current' } else { 'Outdated' }
        Lines      = $lines
        BeginIndex = $start
        EndIndex   = $stop
    }
}

function Get-SurroundingLineSlices {
    param(
        [AllowEmptyCollection()][string[]]$Lines,
        [int]$StartIndex,
        [int]$EndIndex
    )
    $before = [System.Collections.Generic.List[string]]::new()
    $after = [System.Collections.Generic.List[string]]::new()
    if ($Lines -and $StartIndex -gt 0) {
        for ($i = 0; $i -lt $StartIndex; $i++) {
            [void]$before.Add([string]$Lines[$i])
        }
    }
    if ($Lines -and $EndIndex -ge 0 -and $EndIndex -lt ($Lines.Count - 1)) {
        for ($i = $EndIndex + 1; $i -lt $Lines.Count; $i++) {
            [void]$after.Add([string]$Lines[$i])
        }
    }
    return @{
        Before = $before
        After  = $after
    }
}

function Get-NonW11ProfileSignature {
    param([string]$Text)
    $insp = Inspect-ManagedBlock -Text $Text
    $outside = [System.Collections.Generic.List[string]]::new()
    if ($insp.State -in @('Current', 'Outdated', 'LegacyUnmarked')) {
        $slices = Get-SurroundingLineSlices -Lines $insp.Lines -StartIndex $insp.BeginIndex -EndIndex $insp.EndIndex
        $outside.AddRange($slices.Before)
        $outside.AddRange($slices.After)
    } else {
        foreach ($line in @($insp.Lines)) {
            [void]$outside.Add([string]$line)
        }
    }
    return ((@($outside | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) -join "`n")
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

function Get-ProfileTargetId {
    param([Parameter(Mandatory)][string]$TargetPath)
    $full = [System.IO.Path]::GetFullPath($TargetPath).ToLowerInvariant()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($full)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    return (([System.BitConverter]::ToString($hashBytes)).Replace('-', '').ToLowerInvariant().Substring(0, 12))
}

function New-TimestampedBackupPath {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$Directory
    )

    $leaf = Split-Path -Path $TargetPath -Leaf
    $targetId = Get-ProfileTargetId -TargetPath $TargetPath
    $stamp = (Get-Date).ToString('yyyy-MM-dd_HH-mm-ss-fff')
    $seq = 1
    while ($true) {
        $seqStr = '{0:D2}' -f $seq
        $candidate = Join-Path $Directory "$stamp-$targetId-$seqStr-$leaf"
        if (-not (Test-Path -LiteralPath $candidate) -and -not $script:ReservedBackupPaths.Contains($candidate)) {
            [void]$script:ReservedBackupPaths.Add($candidate)
            return $candidate
        }
        $seq++
    }
}

function Find-LatestBackup {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$PrimaryDir,
        [string]$LegacyDir
    )

    $leaf = Split-Path -Path $TargetPath -Leaf
    $targetId = Get-ProfileTargetId -TargetPath $TargetPath

    $scopedCandidates = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    foreach ($dir in @($PrimaryDir, $LegacyDir)) {
        if (-not [string]::IsNullOrWhiteSpace($dir) -and (Test-Path -LiteralPath $dir -PathType Container)) {
            Get-ChildItem -LiteralPath $dir -Filter "*-$targetId-*-$leaf" -File -ErrorAction SilentlyContinue |
                ForEach-Object { $scopedCandidates.Add($_) }
        }
    }
    if ($scopedCandidates.Count -gt 0) {
        return ($scopedCandidates | Sort-Object Name, LastWriteTimeUtc -Descending | Select-Object -First 1)
    }

    # Legacy untagged backups (yyyy-MM-dd_HH-mm-ss-<leaf>) have no target path hash.
    # Never auto-match them for WindowsPowerShell 5.1 profiles, and only search
    # LegacyDir for standard PowerShell 7 profile paths unless explicit -BackupPath is passed.
    $fullTarget = [System.IO.Path]::GetFullPath($TargetPath)
    if ($fullTarget -match '(?i)[\\/]WindowsPowerShell[\\/]') {
        return $null
    }

    $legacyRegex = '^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}-' + [regex]::Escape($leaf) + '$'
    $legacyDirs = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($PrimaryDir)) {
        [void]$legacyDirs.Add($PrimaryDir)
    }
    if (-not [string]::IsNullOrWhiteSpace($LegacyDir) -and ($fullTarget -match '(?i)[\\/]PowerShell[\\/]Microsoft\.PowerShell_profile\.ps1$')) {
        [void]$legacyDirs.Add($LegacyDir)
    }

    $legacyCandidates = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    foreach ($dir in $legacyDirs) {
        if (Test-Path -LiteralPath $dir -PathType Container) {
            Get-ChildItem -LiteralPath $dir -Filter "*-$leaf" -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match $legacyRegex } |
                ForEach-Object { $legacyCandidates.Add($_) }
        }
    }
    if ($legacyCandidates.Count -gt 0) {
        $chosen = $legacyCandidates | Sort-Object Name, LastWriteTimeUtc -Descending | Select-Object -First 1
        Write-Warning "Selecting untagged legacy backup '$($chosen.FullName)' without target path metadata."
        return $chosen
    }
    return $null
}

function Format-JoinedLines {
    param(
        [AllowEmptyCollection()][string[]]$Lines,
        [string]$Newline = "`r`n"
    )
    $cleaned = [System.Collections.Generic.List[string]]::new()
    foreach ($line in @($Lines)) {
        if ($null -ne $line) {
            [void]$cleaned.Add([string]$line)
        }
    }
    while ($cleaned.Count -gt 0 -and [string]::IsNullOrEmpty($cleaned[0])) {
        $cleaned.RemoveAt(0)
    }
    while ($cleaned.Count -gt 0 -and [string]::IsNullOrEmpty($cleaned[$cleaned.Count - 1])) {
        $cleaned.RemoveAt($cleaned.Count - 1)
    }
    if ($cleaned.Count -eq 0) {
        return ''
    }
    return ($cleaned.ToArray() -join $Newline) + $Newline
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
        } elseif ($inspection.State -eq 'AmbiguousLegacy') {
            'AmbiguousLegacyBootstrap'
        } elseif ($inspection.State -eq 'LegacyUnmarked') {
            'LegacyUnmarkedBootstrap'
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

        if ($inspection.State -eq 'AmbiguousLegacy') {
            Write-Error "Existing legacy W11-powershell bootstrap in '$targetPath' is partial, modified, or duplicated; refusing migration to prevent duplication or data loss."
            $actionFailed = $true
            $results.Add([pscustomobject]@{
                Action      = 'Install'
                ProfilePath = $targetPath
                Status      = 'AmbiguousLegacyBootstrap'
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
        if ($inspection.State -in @('Outdated', 'LegacyUnmarked')) {
            $slices = Get-SurroundingLineSlices -Lines $inspection.Lines -StartIndex $inspection.BeginIndex -EndIndex $inspection.EndIndex
            $updatedList = [System.Collections.Generic.List[string]]::new()
            $updatedList.AddRange($slices.Before)
            $updatedList.AddRange([string[]]$blockLines)
            $updatedList.AddRange($slices.After)
            $newContent = Format-JoinedLines -Lines $updatedList.ToArray() -Newline $newline
        } else {
            if ([string]::IsNullOrWhiteSpace($rawContent)) {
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

        if ($inspection.State -eq 'AmbiguousLegacy') {
            Write-Error "Existing legacy W11-powershell bootstrap in '$targetPath' is ambiguous; refusing automatic removal."
            $actionFailed = $true
            $results.Add([pscustomobject]@{
                Action      = 'Uninstall'
                ProfilePath = $targetPath
                Status      = 'AmbiguousLegacyBootstrap'
                Applied     = $false
                BackupPath  = $null
            })
            continue
        }

        $slices = Get-SurroundingLineSlices -Lines $inspection.Lines -StartIndex $inspection.BeginIndex -EndIndex $inspection.EndIndex
        $remainingList = [System.Collections.Generic.List[string]]::new()
        $remainingList.AddRange($slices.Before)
        $remainingList.AddRange($slices.After)
        $newContent = Format-JoinedLines -Lines $remainingList.ToArray() -Newline $newline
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
            Find-LatestBackup -TargetPath $targetPath -PrimaryDir $BackupDir -LegacyDir $script:LegacyBackupDir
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

        if ($exists) {
            $backupRaw = Get-Content -LiteralPath $sourceBackup.FullName -Raw -Encoding UTF8
            if ($null -eq $backupRaw) { $backupRaw = '' }
            $currentOutside = Get-NonW11ProfileSignature -Text $rawContent
            $backupOutside = Get-NonW11ProfileSignature -Text $backupRaw
            if ($currentOutside -ne $backupOutside -and -not $Force) {
                Write-Error ("Refusing whole-file rollback of '{0}' because content outside the w11-powershell block changed after backup '{1}'. Use '-Action Uninstall -Apply' to remove only the w11-powershell block, or pass '-Force' to restore the entire backup file." -f $targetPath, $sourceBackup.FullName)
                $actionFailed = $true
                $results.Add([pscustomobject]@{
                    Action      = 'Rollback'
                    ProfilePath = $targetPath
                    Status      = 'SubsequentChangesDetected'
                    Applied     = $false
                    BackupPath  = $sourceBackup.FullName
                })
                continue
            }
        }

        if (-not $Apply) {
            Write-Host "[DRY-RUN] Would restore entire profile from '$($sourceBackup.FullName)' -> '$targetPath'" -ForegroundColor Yellow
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
        if ($exists) {
            if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) {
                $null = New-Item -Path $BackupDir -ItemType Directory -Force
            }
            $preRollbackBackup = New-TimestampedBackupPath -TargetPath $targetPath -Directory $BackupDir
            Copy-Item -LiteralPath $targetPath -Destination $preRollbackBackup -Force
            Write-Host "[BACKUP] Saved pre-rollback profile to: $preRollbackBackup" -ForegroundColor Cyan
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
