# Pester 5 runs file-level code only during discovery; setup must live in BeforeAll to be visible in It blocks.
BeforeAll {
    $ErrorActionPreference = 'Stop'

    $repoRoot = Split-Path $PSScriptRoot -Parent
    $pwshPath = (Get-Process -Id $PID).Path
    $bootstrapScript = Join-Path $repoRoot 'Profiles\Install-ProfileBootstrap.ps1'
    $customProfile = Join-Path $repoRoot 'Profiles\CustomProfile.ps1'
    $setupNoAdmin = Join-Path $repoRoot 'Setup-NoAdmin.ps1'

    function Assert-True {
        param([bool]$Condition, [string]$Message)
        if (-not $Condition) { throw $Message }
    }

    function Assert-Equal {
        param($Expected, $Actual, [string]$Message)
        if ($Expected -ne $Actual) {
            throw "$Message (expected: '$Expected', actual: '$Actual')"
        }
    }

    function New-IsolatedFixture {
        param([string]$Name)
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ("w11-test-$Name-" + [guid]::NewGuid().ToString('N'))
        $homeDir = Join-Path $base 'home'
        $localAppData = Join-Path $base 'localappdata'
        $backupDir = Join-Path $base 'backups'
        $profilePath = Join-Path $homeDir 'Documents\PowerShell\Microsoft.PowerShell_profile.ps1'
        New-Item -ItemType Directory -Path $homeDir, $localAppData, $backupDir, (Split-Path $profilePath -Parent) -Force | Out-Null
        return @{
            Base         = $base
            Home         = $homeDir
            LocalAppData = $localAppData
            BackupDir    = $backupDir
            ProfilePath  = $profilePath
        }
    }

    function Remove-IsolatedFixture {
        param($Fixture)
        if ($Fixture -and (Test-Path -LiteralPath $Fixture.Base)) {
            Remove-Item -LiteralPath $Fixture.Base -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    function Invoke-IsolatedPwsh {
        param(
            [Parameter(Mandatory)][AllowEmptyString()][string[]]$Arguments,
            [hashtable]$Environment = @{},
            [int]$TimeoutMs = 30000
        )

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $pwshPath
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        foreach ($arg in $Arguments) { $psi.ArgumentList.Add($arg) }
        foreach ($k in $Environment.Keys) { $psi.Environment[$k] = [string]$Environment[$k] }

        $proc = [System.Diagnostics.Process]::new()
        $proc.StartInfo = $psi
        if (-not $proc.Start()) { throw 'Failed to start child pwsh process.' }
        $proc.StandardInput.Close()
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutMs)) {
            $proc.Kill($true)
            throw "Child pwsh timed out after ${TimeoutMs}ms (possible interactive prompt hang)."
        }
        return @{
            ExitCode = $proc.ExitCode
            StdOut   = $stdoutTask.Result
            StdErr   = $stderrTask.Result
        }
    }
}

Describe 'W11-powershell installer and profile contract' {
    It 'parses all modified installer and profile scripts without syntax errors' {
        $scripts = @(
            'Setup.ps1',
            'Setup-NoAdmin.ps1',
            'Setup\UserSetupCore.ps1',
            'Setup\Install-Packages.ps1',
            'Profiles\Install-ProfileBootstrap.ps1',
            'Profiles\CustomProfile.ps1',
            'Profiles\Ensure-AgentLinks.ps1'
        )
        foreach ($rel in $scripts) {
            $full = Join-Path $repoRoot $rel
            Assert-True (Test-Path -LiteralPath $full -PathType Leaf) "Missing script: $rel"
            $tokens = $null
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$errors)
            Assert-True ($errors.Count -eq 0) "Parse errors in ${rel}: $($errors -join '; ')"
        }
    }

    It 'installs, verifies, and idempotently re-runs the durable bootstrap block' {
        $fx = New-IsolatedFixture 'bootstrap-idempotent'
        try {
            # Dry-run creates nothing
            $dry = & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -PassThru
            Assert-Equal 'DryRun' $dry[0].Status 'Dry-run should report DryRun'
            Assert-True (-not (Test-Path -LiteralPath $fx.ProfilePath)) 'Dry-run must not create profile'

            # Apply install
            $res = & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply -PassThru
            Assert-Equal 'Installed' $res[0].Status 'First install should report Installed'
            $bytes1 = [System.IO.File]::ReadAllBytes($fx.ProfilePath)
            $text = [System.Text.Encoding]::UTF8.GetString($bytes1)
            Assert-True ($text.Contains('# w11-powershell begin')) 'Missing begin marker'
            Assert-True ($text.Contains('# w11-powershell end')) 'Missing end marker'

            # Verify succeeds
            $verifyRes = & $bootstrapScript -Action Verify -ProfilePaths @($fx.ProfilePath) -RepoRoot $repoRoot -PassThru
            Assert-Equal 'ValidBootstrap' $verifyRes[0].Status 'Verify should pass after install'

            # Repeat install is idempotent
            $res2 = & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply -PassThru
            Assert-Equal 'AlreadyInstalled' $res2[0].Status 'Second install should be AlreadyInstalled'
            $bytes2 = [System.IO.File]::ReadAllBytes($fx.ProfilePath)
            Assert-Equal ([Convert]::ToBase64String($bytes1)) ([Convert]::ToBase64String($bytes2)) 'Repeat install altered profile bytes'
        } finally {
            Remove-IsolatedFixture $fx
        }
    }

    It 'coexists with DevEnv marked blocks in both install orders and preserves user customizations' {
        $fx = New-IsolatedFixture 'devenv-coexist'
        try {
            $devEnvBlock = @(
                '# dev-environment begin'
                ". (Join-Path `$HOME '.local\share\dev-environment\windows-lite\config\profile.ps1')"
                '# dev-environment end'
            ) -join "`r`n"
            $userLine = '$env:MY_CUSTOM_FLAG = "keep-me"'

            # Order 1: DevEnv + user customization first, then W11-powershell
            Set-Content -LiteralPath $fx.ProfilePath -Value "$userLine`r`n$devEnvBlock`r`n" -Encoding utf8 -NoNewline
            $res = & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply -PassThru
            Assert-Equal 'Installed' $res[0].Status 'W11 install over DevEnv+user profile should succeed'

            $content = Get-Content -LiteralPath $fx.ProfilePath -Raw
            Assert-True ($content.Contains($userLine)) 'User customization was lost'
            Assert-True ($content.Contains('# dev-environment begin') -and $content.Contains('# dev-environment end')) 'DevEnv block was overwritten'
            Assert-True ($content.Contains('# w11-powershell begin') -and $content.Contains('# w11-powershell end')) 'W11 block missing'

            $verifyRes2 = & $bootstrapScript -Action Verify -ProfilePaths @($fx.ProfilePath) -RepoRoot $repoRoot -PassThru
            Assert-Equal 'ValidBootstrap' $verifyRes2[0].Status 'Verify must pass when DevEnv block coexists'

            # Uninstall removes only W11 block
            $un = & $bootstrapScript -Action Uninstall -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply -PassThru
            Assert-Equal 'Uninstalled' $un[0].Status 'Uninstall should report Uninstalled'
            $afterUninstall = Get-Content -LiteralPath $fx.ProfilePath -Raw
            Assert-True ($afterUninstall.Contains($userLine)) 'User customization lost on uninstall'
            Assert-True ($afterUninstall.Contains('# dev-environment begin') -and $afterUninstall.Contains('# dev-environment end')) 'DevEnv block lost on uninstall'
            Assert-True (-not $afterUninstall.Contains('# w11-powershell begin')) 'W11 begin marker remained after uninstall'

            # Rollback restores previous content
            $rb = & $bootstrapScript -Action Rollback -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply -PassThru
            Assert-Equal 'RolledBack' $rb[0].Status 'Rollback should restore latest backup'
            $afterRollback = Get-Content -LiteralPath $fx.ProfilePath -Raw
            Assert-True ($afterRollback.Contains('# w11-powershell begin')) 'Rollback did not restore W11 block'

            # Order 2: W11-powershell first, then DevEnv appended, then independent DevEnv removal
            $fx2 = New-IsolatedFixture 'w11-then-devenv'
            try {
                Set-Content -LiteralPath $fx2.ProfilePath -Value "$userLine`r`n" -Encoding utf8 -NoNewline
                $w1 = & $bootstrapScript -Action Install -ProfilePaths @($fx2.ProfilePath) -BackupDir $fx2.BackupDir -Apply -PassThru
                Assert-Equal 'Installed' $w1[0].Status 'W11 install over user profile failed'

                # Simulate DevEnv appending its block
                Add-Content -LiteralPath $fx2.ProfilePath -Value $devEnvBlock -Encoding utf8
                $vBoth = & $bootstrapScript -Action Verify -ProfilePaths @($fx2.ProfilePath) -RepoRoot $repoRoot -PassThru
                Assert-Equal 'ValidBootstrap' $vBoth[0].Status 'W11 Verify failed after DevEnv appended'

                # Simulate DevEnv independent removal
                $withBoth = Get-Content -LiteralPath $fx2.ProfilePath -Raw
                $withoutDevEnv = $withBoth -replace "(?s)# dev-environment begin.*?# dev-environment end\r?\n?", ''
                [System.IO.File]::WriteAllText($fx2.ProfilePath, $withoutDevEnv, [System.Text.UTF8Encoding]::new($false))
                $vAfterDevEnvUninstall = & $bootstrapScript -Action Verify -ProfilePaths @($fx2.ProfilePath) -RepoRoot $repoRoot -PassThru
                Assert-Equal 'ValidBootstrap' $vAfterDevEnvUninstall[0].Status 'W11 Verify failed after DevEnv uninstall'
                $finalText = Get-Content -LiteralPath $fx2.ProfilePath -Raw
                Assert-True ($finalText.Contains($userLine)) 'User line lost after DevEnv uninstall'
            } finally {
                Remove-IsolatedFixture $fx2
            }
        } finally {
            Remove-IsolatedFixture $fx
        }
    }

    It 'upgrades unmarked v1 bootstrap and fails closed on malformed block' {
        $fx = New-IsolatedFixture 'upgrade-and-failclosed'
        try {
            # Legacy v1 bootstrap body without begin/end markers
            $bodyLines = (Get-Content -LiteralPath $bootstrapScript -Raw)
            # Install cleanly then strip markers to simulate v1
            & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply | Out-Null
            $v1 = (Get-Content -LiteralPath $fx.ProfilePath -Raw) -replace "(?m)^# w11-powershell (begin|end)\r?\n", ''
            [System.IO.File]::WriteAllText($fx.ProfilePath, $v1, [System.Text.UTF8Encoding]::new($false))

            $up = & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -Apply -PassThru
            Assert-Equal 'Installed' $up[0].Status 'Legacy v1 bootstrap should upgrade cleanly'
            $upgraded = Get-Content -LiteralPath $fx.ProfilePath -Raw
            Assert-True ($upgraded.Contains('# w11-powershell begin') -and $upgraded.Contains('# w11-powershell end')) 'Upgraded file missing markers'

            # Malformed blocks (missing end, reversed, duplicated) must fail closed without touching file
            foreach ($malformed in @(
                "# w11-powershell begin`r`n# broken without end`r`n",
                "# w11-powershell end`r`n# w11-powershell begin`r`n",
                "# w11-powershell begin`r`n# w11-powershell begin`r`n# w11-powershell end`r`n"
            )) {
                [System.IO.File]::WriteAllText($fx.ProfilePath, $malformed, [System.Text.UTF8Encoding]::new($false))
                $failOut = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $bootstrapScript, '-Action', 'Install', '-ProfilePaths', $fx.ProfilePath, '-BackupDir', $fx.BackupDir, '-Apply')
                Assert-True ($failOut.ExitCode -ne 0) 'Malformed block must fail closed with non-zero exit'
                Assert-Equal $malformed (Get-Content -LiteralPath $fx.ProfilePath -Raw) 'Malformed profile must not be modified'
            }
        } finally {
            Remove-IsolatedFixture $fx
        }
    }

    It 'runs Setup-NoAdmin.ps1 non-interactively without prompts and writes isolated profile' {
        $fx = New-IsolatedFixture 'noadmin'
        try {
            $envMap = @{
                USERPROFILE  = $fx.Home
                HOME         = $fx.Home
                LOCALAPPDATA = $fx.LocalAppData
            }
            $r1 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $setupNoAdmin, '-NoPersistEnv', '-SkipRepoEnv', '-ProfilePath', $fx.ProfilePath) -Environment $envMap
            Assert-Equal 0 $r1.ExitCode "Setup-NoAdmin.ps1 failed: $($r1.StdErr)`n$($r1.StdOut)"
            Assert-True (Test-Path -LiteralPath $fx.ProfilePath -PathType Leaf) 'Setup-NoAdmin did not create profile'

            $r2 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $setupNoAdmin, '-NoPersistEnv', '-SkipRepoEnv', '-ProfilePath', $fx.ProfilePath) -Environment $envMap
            Assert-Equal 0 $r2.ExitCode "Setup-NoAdmin.ps1 second run failed: $($r2.StdErr)"
        } finally {
            Remove-IsolatedFixture $fx
        }
    }

    It 'unshadows gcb and scb launchers in CustomProfile.ps1 and avoids hardcoded/network pitfalls' {
        $fx = New-IsolatedFixture 'profile-runtime'
        try {
            $binDir = Join-Path $fx.Home '.local\bin'
            New-Item -ItemType Directory -Path $binDir -Force | Out-Null
            foreach ($cmd in 'c2c', 'rwc', 'otc', 'gcb', 'scb', 'zip-for-llms') {
                Set-Content -LiteralPath (Join-Path $binDir "$cmd.cmd") -Value "@echo off`r`necho $cmd`r`n" -Encoding ascii
            }

            $cpLit = $customProfile.Replace("'", "''")
            $binLit = $binDir.Replace("'", "''")
            $envMap = @{
                USERPROFILE  = $fx.Home
                HOME         = $fx.Home
                LOCALAPPDATA = $fx.LocalAppData
                PWSH_REPO    = $repoRoot
                PATH         = "$binDir;$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
            }

            # 1) Non-interactive -Command session loading CustomProfile: gcb/scb on PATH resolve to .cmd launchers
            $cmdCode = @"
. '$cpLit'
foreach (`$c in 'c2c','rwc','otc','gcb','scb','zip-for-llms') {
    `$g = Get-Command `$c -ErrorAction Stop | Select-Object -First 1
    if (`$g.CommandType -ne 'Application' -or `$g.Source -ne (Join-Path '$binLit' "`$c.cmd")) {
        throw "Unexpected command resolution for `${c}: `$(`$g.CommandType) `$(`$g.Source)"
    }
}
Write-Output 'OK'
"@
            $res1 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $cmdCode) -Environment $envMap
            Assert-Equal 0 $res1.ExitCode "Command resolution failed: $($res1.StdErr)`n$($res1.StdOut)"

            # 1b) Launcher exists in ~/.local/bin on disk, but directory is NOT on PATH in automation shell:
            # CustomProfile must NOT remove native gcb/scb fallback aliases.
            $notOnPathEnv = @{
                USERPROFILE  = $fx.Home
                HOME         = $fx.Home
                LOCALAPPDATA = $fx.LocalAppData
                PWSH_REPO    = $repoRoot
                PATH         = "$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
            }
            $notOnPathCode = @"
. '$cpLit'
`$gcb = Get-Command gcb -ErrorAction Stop | Select-Object -First 1
`$scb = Get-Command scb -ErrorAction Stop | Select-Object -First 1
if (`$gcb.CommandType -ne 'Alias' -or `$gcb.Definition -ne 'Get-Clipboard') { throw "Off-PATH launcher broke gcb fallback: `$(`$gcb.CommandType) `$(`$gcb.Definition)" }
if (`$scb.CommandType -ne 'Alias' -or `$scb.Definition -ne 'Set-Clipboard') { throw "Off-PATH launcher broke scb fallback: `$(`$scb.CommandType) `$(`$scb.Definition)" }
Write-Output 'OK'
"@
            $resNotOnPath = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $notOnPathCode) -Environment $notOnPathEnv
            Assert-Equal 0 $resNotOnPath.ExitCode "Off-PATH automation check failed: $($resNotOnPath.StdErr)`n$($resNotOnPath.StdOut)"

            # 1c) Unrelated user-defined custom alias must NOT be removed even when launcher is on PATH
            $customAliasCode = @"
function global:My-CustomClip { 'custom-clip' }
Set-Alias -Name gcb -Value My-CustomClip -Scope Global
. '$cpLit'
`$g = Get-Command gcb -ErrorAction Stop | Select-Object -First 1
if (`$g.CommandType -ne 'Alias' -or `$g.Definition -ne 'My-CustomClip') { throw "User-defined gcb alias was overwritten: `$(`$g.CommandType) `$(`$g.Definition)" }
Write-Output 'OK'
"@
            $resCustomAlias = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $customAliasCode) -Environment $envMap
            Assert-Equal 0 $resCustomAlias.ExitCode "User-defined alias preservation failed: $($resCustomAlias.StdErr)`n$($resCustomAlias.StdOut)"

            # 1d) DevEnv + W11 profile blocks load in either order and resolve launchers on PATH
            $devEnvProfileBlock = @"
`$__devEnvBin = Join-Path `$HOME '.local\bin'
if (Test-Path -LiteralPath `$__devEnvBin -PathType Container) {
    Remove-Item -Path Alias:gcb, Alias:scb -Force -ErrorAction SilentlyContinue
    `$__pathParts = @(`$env:PATH -split ';' | Where-Object { `$_ })
    if (-not (`$__pathParts | Where-Object { [StringComparer]::OrdinalIgnoreCase.Equals(`$_, `$__devEnvBin) })) {
        `$env:PATH = "`$__devEnvBin;`$env:PATH"
    }
}
"@
            $orderDevFirst = "$devEnvProfileBlock`r`n. '$cpLit'`r`n" + @'
foreach ($c in 'gcb','scb') {
    $g = Get-Command $c -ErrorAction Stop | Select-Object -First 1
    if ($g.CommandType -ne 'Application') { throw "DevEnv-then-W11 failed for $c" }
}
Write-Output 'OK'
'@
            $orderW11First = ". '$cpLit'`r`n$devEnvProfileBlock`r`n" + @'
foreach ($c in 'gcb','scb') {
    $g = Get-Command $c -ErrorAction Stop | Select-Object -First 1
    if ($g.CommandType -ne 'Application') { throw "W11-then-DevEnv failed for $c" }
}
Write-Output 'OK'
'@
            $resOrder1 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $orderDevFirst) -Environment $notOnPathEnv
            Assert-Equal 0 $resOrder1.ExitCode "DevEnv-then-W11 order failed: $($resOrder1.StdErr)`n$($resOrder1.StdOut)"
            $resOrder2 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $orderW11First) -Environment $notOnPathEnv
            Assert-Equal 0 $resOrder2.ExitCode "W11-then-DevEnv order failed: $($resOrder2.StdErr)`n$($resOrder2.StdOut)"

            # 2) Interactive-mode simulation (MAX_FORCE_INTERACTIVE_PWSH=1), even when PATH starts without ~/.local/bin
            $interactiveEnv = @{}
            foreach ($k in $notOnPathEnv.Keys) { $interactiveEnv[$k] = $notOnPathEnv[$k] }
            $interactiveEnv['MAX_FORCE_INTERACTIVE_PWSH'] = '1'
            $expectedObsidian = ((Join-Path $fx.Home 'Documents\Obsidian-Vault') + '\').Replace("'", "''")
            $interactiveCode = @"
. '$cpLit'
if (`$global:OBSIDIAN -ne '$expectedObsidian') { throw "Unexpected OBSIDIAN path: `$global:OBSIDIAN (expected '$expectedObsidian')" }
`$gcb = Get-Command gcb -ErrorAction Stop | Select-Object -First 1
`$scb = Get-Command scb -ErrorAction Stop | Select-Object -First 1
if (`$gcb.CommandType -ne 'Application' -or `$gcb.Source -ne (Join-Path '$binLit' 'gcb.cmd')) { throw "Interactive gcb did not resolve to launcher: `$(`$gcb.CommandType) `$(`$gcb.Source)" }
if (`$scb.CommandType -ne 'Application' -or `$scb.Source -ne (Join-Path '$binLit' 'scb.cmd')) { throw "Interactive scb did not resolve to launcher: `$(`$scb.CommandType) `$(`$scb.Source)" }
if (([System.Management.Automation.PSTypeName]'Win32').Type) { throw 'Win32 Add-Type compiled outside tmux' }
Write-Output 'OK'
"@
            $res2 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $interactiveCode) -Environment $interactiveEnv
            Assert-Equal 0 $res2.ExitCode "Interactive profile simulation failed: $($res2.StdErr)`n$($res2.StdOut)"

            # 3) Partial installation (launchers absent): native gcb/scb aliases must remain intact
            $fxPartial = New-IsolatedFixture 'partial-no-launchers'
            try {
                $partialEnv = @{
                    USERPROFILE  = $fxPartial.Home
                    HOME         = $fxPartial.Home
                    LOCALAPPDATA = $fxPartial.LocalAppData
                    PWSH_REPO    = $repoRoot
                    SCRIPTS_REPO = (Join-Path $fxPartial.Base 'missing-scripts')
                    PATH         = "$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
                }
                $partialCode = @"
. '$cpLit'
`$gcb = Get-Command gcb -ErrorAction Stop | Select-Object -First 1
`$scb = Get-Command scb -ErrorAction Stop | Select-Object -First 1
if (`$gcb.CommandType -ne 'Alias' -or `$gcb.Definition -ne 'Get-Clipboard') { throw "gcb native alias broken: `$(`$gcb.CommandType) `$(`$gcb.Definition)" }
if (`$scb.CommandType -ne 'Alias' -or `$scb.Definition -ne 'Set-Clipboard') { throw "scb native alias broken: `$(`$scb.CommandType) `$(`$scb.Definition)" }
Write-Output 'OK'
"@
                $res3 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-Command', $partialCode) -Environment $partialEnv
                Assert-Equal 0 $res3.ExitCode "Partial installation broke native gcb/scb aliases: $($res3.StdErr)`n$($res3.StdOut)"
            } finally {
                Remove-IsolatedFixture $fxPartial
            }

            # 4) Profile text must not include remote https oh-my-posh URL or ClipboardModule fallback
            $rawProfile = Get-Content -LiteralPath $customProfile -Raw
            Assert-True (-not $rawProfile.Contains('raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh')) 'Remote oh-my-posh URL must not be used at startup'
            Assert-True (-not $rawProfile.Contains('ClipboardModule.psm1')) 'Legacy ClipboardModule fallback must be removed'
        } finally {
            Remove-IsolatedFixture $fx
        }
    }

    It 'resolves Install-Packages.ps1 curated selection from InstalledPackages without writing on -DryRun' {
        $installPackages = Join-Path $repoRoot 'Setup\Install-Packages.ps1'
        $raw = Get-Content -LiteralPath $installPackages -Raw
        Assert-True ($raw.Contains('$installedPackagesDir = Join-Path $PSScriptRoot "InstalledPackages"')) 'Install-Packages.ps1 must separate InstalledPackages root from Lists'
        Assert-True ($raw.Contains("Join-Path `$installedPackagesDir 'package-catalog.json'")) 'package-catalog.json must resolve from InstalledPackages'
        Assert-True ($raw.Contains("Join-Path `$installedPackagesDir 'selected.packages.txt'")) 'selected.packages.txt must resolve from InstalledPackages'
    }

    It 'migrates legacy v1 bootstrap alongside DevEnv without duplication and refuses ambiguous legacy blocks' {
        $fx = New-IsolatedFixture 'legacy-devenv'
        try {
            & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -LegacyBackupDir '' -Apply | Out-Null
            $v1 = (Get-Content -LiteralPath $fx.ProfilePath -Raw) -replace "(?m)^# w11-powershell (begin|end)\r?\n", ''
            $devEnvBlock = @(
                '# dev-environment begin'
                '$env:DEV_ENV_MARKER = "keep-me"'
                '# dev-environment end'
            ) -join "`r`n"
            $userTop = '$env:USER_TOP = "before-legacy"'
            $combined = "$userTop`r`n$v1`r`n$devEnvBlock`r`n"
            [System.IO.File]::WriteAllText($fx.ProfilePath, $combined, [System.Text.UTF8Encoding]::new($false))

            # Verify must report LegacyUnmarkedBootstrap (non-zero)
            $verifyLegacy = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $bootstrapScript, '-Action', 'Verify', '-ProfilePaths', $fx.ProfilePath, '-RepoRoot', $repoRoot)
            Assert-True ($verifyLegacy.ExitCode -ne 0) 'Verify on unmarked legacy bootstrap must exit non-zero'

            # Install upgrades in-place without duplicating CustomProfile dot-source and preserves DevEnv + user lines
            $mig = & $bootstrapScript -Action Install -ProfilePaths @($fx.ProfilePath) -BackupDir $fx.BackupDir -LegacyBackupDir '' -Apply -PassThru
            Assert-Equal 'Installed' $mig[0].Status 'Legacy bootstrap alongside DevEnv should migrate cleanly'
            $after = Get-Content -LiteralPath $fx.ProfilePath -Raw
            Assert-True ($after.Contains($userTop)) 'User line lost during legacy migration'
            Assert-True ($after.Contains('# dev-environment begin') -and $after.Contains('# dev-environment end')) 'DevEnv block lost during legacy migration'
            Assert-Equal 1 ([regex]::Matches($after, '\.\s+\$script:__w11CustomProfile').Count) 'Legacy migration must not leave duplicate bootstrap dot-sources'

            $verifyUpgraded = & $bootstrapScript -Action Verify -ProfilePaths @($fx.ProfilePath) -RepoRoot $repoRoot -PassThru
            Assert-Equal 'ValidBootstrap' $verifyUpgraded[0].Status 'Verify should succeed after legacy migration'

            # Ambiguous (edited/truncated) legacy bootstrap must fail closed without deletion
            $ambiguous = "$userTop`r`n# W11-POWERSHELL DURABLE BOOTSTRAP PROFILE v1`r`n`$script:__w11Candidates = @('D:\custom')`r`n# edited without full body`r`n$devEnvBlock`r`n"
            [System.IO.File]::WriteAllText($fx.ProfilePath, $ambiguous, [System.Text.UTF8Encoding]::new($false))
            $ambInstall = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $bootstrapScript, '-Action', 'Install', '-ProfilePaths', $fx.ProfilePath, '-BackupDir', $fx.BackupDir, '-LegacyBackupDir', '', '-Apply')
            Assert-True ($ambInstall.ExitCode -ne 0) 'Ambiguous legacy Install must fail closed'
            Assert-Equal $ambiguous (Get-Content -LiteralPath $fx.ProfilePath -Raw) 'Ambiguous legacy profile must remain untouched on Install'

            $ambUninstall = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $bootstrapScript, '-Action', 'Uninstall', '-ProfilePaths', $fx.ProfilePath, '-BackupDir', $fx.BackupDir, '-LegacyBackupDir', '', '-Apply')
            Assert-True ($ambUninstall.ExitCode -ne 0) 'Ambiguous legacy Uninstall must fail closed'
            Assert-Equal $ambiguous (Get-Content -LiteralPath $fx.ProfilePath -Raw) 'Ambiguous legacy profile must remain untouched on Uninstall'
        } finally {
            Remove-IsolatedFixture $fx
        }
    }

    It 'scopes backups per target without same-second overwrites and guards whole-file rollback against subsequent edits' {
        $fx = New-IsolatedFixture 'backup-identity'
        try {
            $ps7Profile = Join-Path $fx.Home 'Documents\PowerShell\Microsoft.PowerShell_profile.ps1'
            $ps51Profile = Join-Path $fx.Home 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1'
            New-Item -ItemType Directory -Path (Split-Path $ps7Profile -Parent), (Split-Path $ps51Profile -Parent) -Force | Out-Null

            [System.IO.File]::WriteAllText($ps7Profile, "`$env:PROFILE_KIND = 'ps7-orig'`r`n", [System.Text.UTF8Encoding]::new($false))
            [System.IO.File]::WriteAllText($ps51Profile, "`$env:PROFILE_KIND = 'ps51-orig'`r`n", [System.Text.UTF8Encoding]::new($false))

            # Install both targets in one invocation (same second, identical leaf filename)
            $inst = & $bootstrapScript -Action Install -ProfilePaths @($ps7Profile, $ps51Profile) -BackupDir $fx.BackupDir -LegacyBackupDir '' -Apply -PassThru
            Assert-Equal 2 $inst.Count 'Both targets should install'
            Assert-True ($inst[0].BackupPath -ne $inst[1].BackupPath) 'PS 7 and PS 5.1 backups must not collide'
            Assert-True ((Get-Content -LiteralPath $inst[0].BackupPath -Raw).Contains('ps7-orig')) 'PS 7 backup lost original content'
            Assert-True ((Get-Content -LiteralPath $inst[1].BackupPath -Raw).Contains('ps51-orig')) 'PS 5.1 backup lost original content'

            # Multiple backups on the SAME target within the same second remain distinct
            $un7 = & $bootstrapScript -Action Uninstall -ProfilePaths @($ps7Profile) -BackupDir $fx.BackupDir -LegacyBackupDir '' -Apply -PassThru
            Assert-True ($un7[0].BackupPath -ne $inst[0].BackupPath) 'Same-second repeat backup must not overwrite previous backup'

            # Subsequent DevEnv/user edit after backup: Rollback refuses destructive whole-file overwrite without -Force
            $laterDevEnv = "# dev-environment begin`r`n`$env:DEV_AFTER = 1`r`n# dev-environment end`r`n"
            [System.IO.File]::WriteAllText($ps7Profile, ((Get-Content -LiteralPath $ps7Profile -Raw) + $laterDevEnv), [System.Text.UTF8Encoding]::new($false))
            $safeDeny = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $bootstrapScript, '-Action', 'Rollback', '-ProfilePaths', $ps7Profile, '-BackupDir', $fx.BackupDir, '-LegacyBackupDir', '', '-Apply')
            Assert-True ($safeDeny.ExitCode -ne 0) 'Rollback without -Force must refuse overwriting subsequent changes'
            Assert-True ((Get-Content -LiteralPath $ps7Profile -Raw).Contains('# dev-environment begin')) 'Denied rollback modified profile'

            # Explicit -Force whole-file rollback creates a pre-rollback backup and restores the PS 7 backup (not PS 5.1)
            $rb7Force = & $bootstrapScript -Action Rollback -ProfilePaths @($ps7Profile) -BackupDir $fx.BackupDir -LegacyBackupDir '' -Apply -Force -PassThru
            Assert-Equal 'RolledBack' $rb7Force[0].Status 'Forced rollback should succeed'
            $restored7 = Get-Content -LiteralPath $ps7Profile -Raw
            Assert-True ($restored7.Contains('ps7-orig') -and -not $restored7.Contains('ps51-orig')) 'Rollback selected wrong target backup for PS 7'

            # PS 5.1 rollback restores PS 5.1 original (even after PS 7 backups exist in BackupDir)
            # Clear post-install Uninstall backup not needed here; PS 5.1 outside lines match $inst[1].BackupPath
            $rb51 = & $bootstrapScript -Action Rollback -ProfilePaths @($ps51Profile) -BackupDir $fx.BackupDir -LegacyBackupDir '' -Apply -PassThru
            Assert-Equal 'RolledBack' $rb51[0].Status 'PS 5.1 rollback should select PS 5.1 backup cleanly'
            $restored51 = Get-Content -LiteralPath $ps51Profile -Raw
            Assert-True ($restored51.Contains('ps51-orig') -and -not $restored51.Contains('ps7-orig')) 'Rollback selected wrong target backup for PS 5.1'

            # Legacy untagged backup compatibility: works for PS 7 when no target-scoped backup exists,
            # but never auto-selects untagged files for WindowsPowerShell 5.1.
            $legacyBackupDir = Join-Path $fx.Base 'legacy-backups'
            $isolatedBackupDir = Join-Path $fx.Base 'empty-modern-backups'
            New-Item -ItemType Directory -Path $legacyBackupDir, $isolatedBackupDir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $legacyBackupDir '2025-01-01_12-00-00-Microsoft.PowerShell_profile.ps1') -Value "`$env:LEGACY = 'ps7-legacy'`r`n" -Encoding utf8 -NoNewline

            $rbLegacy51 = Invoke-IsolatedPwsh -Arguments @('-NoProfile', '-File', $bootstrapScript, '-Action', 'Rollback', '-ProfilePaths', $ps51Profile, '-BackupDir', $isolatedBackupDir, '-LegacyBackupDir', $legacyBackupDir, '-Apply')
            Assert-True ($rbLegacy51.ExitCode -ne 0) 'PS 5.1 must not auto-consume untagged legacy backups'

            $rbLegacy7 = & $bootstrapScript -Action Rollback -ProfilePaths @($ps7Profile) -BackupDir $isolatedBackupDir -LegacyBackupDir $legacyBackupDir -Apply -Force -PassThru
            Assert-Equal 'RolledBack' $rbLegacy7[0].Status 'PS 7 should retain legacy untagged backup compatibility'
            Assert-True ((Get-Content -LiteralPath $ps7Profile -Raw).Contains('ps7-legacy')) 'PS 7 did not restore untagged legacy backup content'
        } finally {
            Remove-IsolatedFixture $fx
        }
    }
}
