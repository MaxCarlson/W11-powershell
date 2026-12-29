Import-Module Pester -ErrorAction Stop

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$nativeGlobPath = Join-Path $repoRoot 'Config\Modules\NativeGlob.psm1'
$listAliasesPath = Join-Path $repoRoot 'Config\Modules\ListAliases.psm1'
$cdModulePath = Join-Path $repoRoot 'Config\Modules\CDModule.psm1'
$psReadLineModulePath = Join-Path $repoRoot 'Config\Modules\PSReadLine.psm1'

Describe 'ListAliases and NativeGlob Directory Argument Handling' {
    BeforeAll {
        Import-Module $nativeGlobPath -Force
        Import-Module $listAliasesPath -Force

        $script:TestRoot = Join-Path $env:TEMP ("w11pwsh_eza_test_" + [guid]::NewGuid().ToString('N'))
        $null = New-Item -Path $script:TestRoot -ItemType Directory -Force
        $null = New-Item -Path (Join-Path $script:TestRoot 'dir1') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path $script:TestRoot 'dir1\nested') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path $script:TestRoot 'dir2') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path $script:TestRoot 'directory with spaces') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path $script:TestRoot 'dir with [brackets]') -ItemType Directory -Force

        Set-Content -LiteralPath (Join-Path $script:TestRoot 'alpha.py') -Value '# py'
        Set-Content -LiteralPath (Join-Path $script:TestRoot 'dir1\inside1.txt') -Value 'one'
        Set-Content -LiteralPath (Join-Path $script:TestRoot 'dir1\nested\deep.txt') -Value 'deep'
        Set-Content -LiteralPath (Join-Path $script:TestRoot 'dir2\inside2.txt') -Value 'two'
        Set-Content -LiteralPath (Join-Path $script:TestRoot 'directory with spaces\spaced.txt') -Value 'sp'
        Set-Content -LiteralPath (Join-Path $script:TestRoot 'dir with [brackets]\bracketed.txt') -Value 'br'

        Push-Location $script:TestRoot
    }

    AfterAll {
        Pop-Location -ErrorAction SilentlyContinue
        if ($script:TestRoot -and (Test-Path -LiteralPath $script:TestRoot)) {
            Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'lists current directory with ll and ll .' {
        $out1 = (ll) | Out-String
        $LASTEXITCODE | Should Be 0
        $out1 | Should Match 'alpha\.py'

        $out2 = (ll .) | Out-String
        $LASTEXITCODE | Should Be 0
        $out2 | Should Match 'alpha\.py'
    }

    It 'lists dir1/ and .\dir1 without blank output' {
        $outSlash = (ll dir1/) | Out-String
        $LASTEXITCODE | Should Be 0
        $outSlash | Should Match 'inside1\.txt'

        $outBackslash = (ll .\dir1) | Out-String
        $LASTEXITCODE | Should Be 0
        $outBackslash | Should Match 'inside1\.txt'
    }

    It 'lists absolute paths, spaces, and bracketed directory names' {
        $absDir = Join-Path $script:TestRoot 'dir2'
        $outAbs = (ll $absDir) | Out-String
        $LASTEXITCODE | Should Be 0
        $outAbs | Should Match 'inside2\.txt'

        $outSpace = (ll 'directory with spaces') | Out-String
        $LASTEXITCODE | Should Be 0
        $outSpace | Should Match 'spaced\.txt'

        $outBracket = (ll 'dir with [brackets]') | Out-String
        $LASTEXITCODE | Should Be 0
        $outBracket | Should Match 'bracketed\.txt'
    }

    It 'expands globs, supports flags with paths, multiple directories, and --help' {
        $outGlob = (ll *.py) | Out-String
        $LASTEXITCODE | Should Be 0
        $outGlob | Should Match 'alpha\.py'

        $outMulti = (ll --reverse dir1/ dir2/) | Out-String
        $LASTEXITCODE | Should Be 0
        $outMulti | Should Match 'inside1\.txt'
        $outMulti | Should Match 'inside2\.txt'

        $outHelp = (ll --help) | Out-String
        $LASTEXITCODE | Should Be 0
        $outHelp | Should Match 'Usage:'
    }

    It 'works for l1, l2, l3, and lt2 with directory arguments' {
        foreach ($fn in @('l1', 'l2', 'l3', 'lt2')) {
            $out = (& $fn 'dir1/') | Out-String
            $LASTEXITCODE | Should Be 0
            $out | Should Match 'inside1\.txt'
        }
    }

    It 'fails visibly and does not list CWD for nonexistent paths or unmatched globs' {
        $all1 = @(ll nonexistent-directory 2>&1)
        $LASTEXITCODE | Should Not Be 0
        $err1 = @($all1 | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
        $out1 = ($all1 | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) | Out-String
        $err1.Count | Should BeGreaterThan 0
        $out1 | Should Not Match 'alpha\.py'

        $all2 = @(ll *.no_such_ext_xyz 2>&1)
        $LASTEXITCODE | Should Not Be 0
        $err2 = @($all2 | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
        $out2 = ($all2 | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) | Out-String
        $err2.Count | Should BeGreaterThan 0
        $out2 | Should Not Match 'alpha\.py'
    }

    It 'uses WinGet fallback eza executable for both no-arg and arg paths when eza is absent from PATH' {
        $origPath = $env:PATH
        try {
            $env:PATH = "$env:SystemRoot\System32"
            Import-Module $listAliasesPath -Force
            $out = (ll dir1/) | Out-String
            $LASTEXITCODE | Should Be 0
            $out | Should Match 'inside1\.txt'
        } finally {
            $env:PATH = $origPath
            Import-Module $listAliasesPath -Force
        }
    }
}

Describe 'CDModule Location Macros and Tab Expansion' {
    BeforeAll {
        $global:ModuleImportedCDModule = $false
        $global:PWSH_REPO = $repoRoot
        $global:SCRIPTS_REPO = Join-Path $HOME 'src\scripts'
        $global:DOTFILES_REPO = Join-Path $HOME 'src\dotfiles'
        $global:REPOS_DIR = Join-Path $HOME 'src'
        Import-Module $cdModulePath -Force
    }

    It 'resolves repository shortcuts to existing repositories under ~/src' {
        $spm = Resolve-CdMacroPath -Name 'cdspm'
        $spm | Should Be (Join-Path $HOME 'src\shared-python-modules')
        (Test-Path -LiteralPath $spm -PathType Container) | Should Be $true

        $llm = Resolve-CdMacroPath -Name 'cdllm'
        $llm | Should Be (Join-Path $HOME 'src\llm-agent-toolkit')
        (Test-Path -LiteralPath $llm -PathType Container) | Should Be $true

        Resolve-CdMacroPath -Name 'cdsh' | Should BeNullOrEmpty
        Resolve-CdMacroPath -Name 'cdlmt' | Should BeNullOrEmpty
        Get-Command cdsh -ErrorAction SilentlyContinue | Should BeNullOrEmpty
        Get-Command cdlmt -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    }

    It 'resolves all expected cd* location macros' {
        $expected = @{
            cdd    = Join-Path $HOME 'src\dotfiles'
            cdb    = 'B:\'
            cdbh   = 'B:\Hent'
            cddl   = Join-Path $HOME 'Downloads'
            cdobs  = Join-Path $HOME 'Documents\Obsidian-Vault'
            cdsrc  = Join-Path $HOME 'src'
            cdre   = Join-Path $HOME 'src'
            cds    = Join-Path $HOME 'src\scripts'
            cdsm   = Join-Path $HOME 'src\scripts\modules'
            cdspy  = Join-Path $HOME 'src\scripts\pyscripts'
            cdsps  = Join-Path $HOME 'src\scripts\pscripts'
            cdpwsh = $repoRoot
            cdps   = $repoRoot
            cdmo   = Join-Path $repoRoot 'Config\Modules'
            cddot  = Join-Path $HOME 'src\dotfiles'
            cdspm  = Join-Path $HOME 'src\shared-python-modules'
            cdllm  = Join-Path $HOME 'src\llm-agent-toolkit'
            cdsw   = Join-Path $HOME 'src\stonewake'
            cdpl   = Join-Path $HOME 'src\plans'
            cddb   = 'B:\'
            cddc   = 'C:\'
            cddd   = 'D:\'
            cdde   = 'E:\'
            cddoc  = Join-Path $HOME 'Documents'
            cdstar = 'B:\stars'
            cdyt   = 'B:\vids\ytaedl'
            cdytc  = 'B:\vids\ytaedl\ytaedl_confinement'
            cdtor  = 'C:\Torrents'
            cdtord = 'D:\Torrents'
            cdpo   = 'D:\Pictures\Saved'
            cdpon  = 'D:\Pictures\Saved\tmpvids'
            cdpony = 'D:\Pictures\Saved\tmpvids\ytaedl_confinement'
            cdpoi  = 'D:\Pictures\Saved\Pics'
            cdpoh  = 'D:\Pictures\Saved\Pics\hentaiImages'
        }

        foreach ($name in $expected.Keys) {
            Resolve-CdMacroPath -Name $name | Should Be $expected[$name]
        }
    }

    It 'expands recognized macros in command and argument positions to portable paths without cd prefix' {
        $exp1 = Get-CdMacroExpansion -Line 'cds' -Cursor 3
        $exp1 | Should Not BeNullOrEmpty
        $exp1.StartOffset | Should Be 0
        $exp1.Length | Should Be 3
        $exp1.Replacement | Should Be '~/src/scripts/'

        $exp2 = Get-CdMacroExpansion -Line '  cdspm' -Cursor 7
        $exp2 | Should Not BeNullOrEmpty
        $exp2.StartOffset | Should Be 2
        $exp2.Length | Should Be 5
        $exp2.Replacement | Should Be '~/src/shared-python-modules/'

        $exp3 = Get-CdMacroExpansion -Line 'cdllm' -Cursor 5
        $exp3 | Should Not BeNullOrEmpty
        $exp3.Replacement | Should Be '~/src/llm-agent-toolkit/'

        $exp4 = Get-CdMacroExpansion -Line 'cd cds' -Cursor 6
        $exp4 | Should Not BeNullOrEmpty
        $exp4.StartOffset | Should Be 3
        $exp4.Length | Should Be 3
        $exp4.Replacement | Should Be '~/src/scripts/'

        $exp5 = Get-CdMacroExpansion -Line 'll cds' -Cursor 6
        $exp5 | Should Not BeNullOrEmpty
        $exp5.StartOffset | Should Be 3
        $exp5.Length | Should Be 3
        $exp5.Replacement | Should Be '~/src/scripts/'

        $exp6 = Get-CdMacroExpansion -Line 'git status; cdllm' -Cursor 17
        $exp6 | Should Not BeNullOrEmpty
        $exp6.StartOffset | Should Be 12
        $exp6.Length | Should Be 5
        $exp6.Replacement | Should Be '~/src/llm-agent-toolkit/'

        $exp7 = Get-CdMacroExpansion -Line 'cdtor' -Cursor 5
        $exp7 | Should Not BeNullOrEmpty
        $exp7.Replacement | Should Be 'C:\Torrents\'

        $exp8 = Get-CdMacroExpansion -Line 'cdsw' -Cursor 4
        $exp8 | Should Not BeNullOrEmpty
        $exp8.Replacement | Should Be '~/src/stonewake/'

        $exp9 = Get-CdMacroExpansion -Line 'll cdpl' -Cursor 7
        $exp9 | Should Not BeNullOrEmpty
        $exp9.StartOffset | Should Be 3
        $exp9.Replacement | Should Be '~/src/plans/'

        $exp10 = Get-CdMacroExpansion -Line 'cddd' -Cursor 4
        $exp10 | Should Not BeNullOrEmpty
        $exp10.Length | Should Be 4
        $exp10.Replacement | Should Be 'D:\'

        $exp11 = Get-CdMacroExpansion -Line 'll cdde' -Cursor 7
        $exp11 | Should Not BeNullOrEmpty
        $exp11.StartOffset | Should Be 3
        $exp11.Replacement | Should Be 'E:\'

        (Get-CdMacroExpansion -Line 'cddoc' -Cursor 5).Replacement | Should Be '~/Documents/'
        (Get-CdMacroExpansion -Line 'cdytc' -Cursor 5).Replacement | Should Be 'B:\vids\ytaedl\ytaedl_confinement\'

        (Get-CdMacroExpansion -Line 'cdsh' -Cursor 4) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line 'cdlmt' -Cursor 5) | Should BeNullOrEmpty

        (Get-CdMacroExpansion -Line 'echo "cds' -Cursor 9) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line "echo 'cds" -Cursor 9) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line 'echo $cds' -Cursor 9) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line '$a.cds' -Cursor 6) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line 'echo -cds' -Cursor 9) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line 'cds ' -Cursor 4) | Should BeNullOrEmpty
        (Get-CdMacroExpansion -Line 'unknown' -Cursor 7) | Should BeNullOrEmpty
    }

    It 'escapes single quotes and spaces in expanded paths' {
        $origScripts = $global:SCRIPTS_REPO
        $tempQuoteDir = Join-Path $env:TEMP "O'Brien's dir"
        $null = New-Item -Path $tempQuoteDir -ItemType Directory -Force
        try {
            $global:SCRIPTS_REPO = $tempQuoteDir
            $exp = Get-CdMacroExpansion -Line 'll cds' -Cursor 6
            $exp | Should Not BeNullOrEmpty
            $exp.Replacement | Should Be "'~/AppData/Local/Temp/O''Brien''s dir/'"
        } finally {
            $global:SCRIPTS_REPO = $origScripts
            Remove-Item -LiteralPath $tempQuoteDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'navigates directly when repo shortcuts are invoked' {
        Push-Location $repoRoot
        try {
            cdspm
            (Get-Location).Path | Should Be (Join-Path $HOME 'src\shared-python-modules')

            cdllm
            (Get-Location).Path | Should Be (Join-Path $HOME 'src\llm-agent-toolkit')

            cdsw
            (Get-Location).Path | Should Be (Join-Path $HOME 'src\stonewake')

            cdpl
            (Get-Location).Path | Should Be (Join-Path $HOME 'src\plans')

            foreach ($name in 'cddb', 'cddc', 'cddd', 'cdde', 'cddoc', 'cdstar', 'cdyt', 'cdytc') {
                Set-Location $repoRoot
                & $name
                (Get-Location).Path | Should Be (Resolve-CdMacroPath -Name $name)
            }
        } finally {
            Pop-Location
        }
    }
}

Describe 'PSReadLine Tab Keybinding Integration' {
    It 'registers Tab handler without breaking repeated imports' {
        if (-not (Get-Module -ListAvailable PSReadLine)) {
            Set-ItResult -Skipped -Because 'PSReadLine module is not installed'
            return
        }

        Import-Module PSReadLine -ErrorAction SilentlyContinue
        Import-Module $psReadLineModulePath -Force
        Import-Module $psReadLineModulePath

        $tabHandler = Get-PSReadLineKeyHandler -Key Tab -ErrorAction SilentlyContinue | Select-Object -First 1
        $tabHandler | Should Not BeNullOrEmpty
        $tabHandler.Description | Should Match 'Expand cd\* location macros'
    }
}

Describe 'Durable Bootstrap Profile Installation and Rollback' {
    BeforeAll {
        $script:BootstrapScript = Join-Path $repoRoot 'Profiles\Install-ProfileBootstrap.ps1'
        $script:TempProfileRoot = Join-Path $env:TEMP ("w11pwsh_bootstrap_test_" + [guid]::NewGuid().ToString('N'))
        $script:TempBackupDir = Join-Path $script:TempProfileRoot 'Backups'
        $script:DisposableProfile = Join-Path $script:TempProfileRoot 'Microsoft.PowerShell_profile.ps1'
        $null = New-Item -Path $script:TempProfileRoot -ItemType Directory -Force
        Set-Content -LiteralPath $script:DisposableProfile -Value '# legacy custom profile content'
    }

    AfterAll {
        if ($script:TempProfileRoot -and (Test-Path -LiteralPath $script:TempProfileRoot)) {
            Remove-Item -LiteralPath $script:TempProfileRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'defaults to dry-run without modifying existing profile or creating backups' {
        $res = & $script:BootstrapScript -Action Install -ProfilePaths @($script:DisposableProfile) -BackupDir $script:TempBackupDir -PassThru
        $res.Status | Should Be 'DryRun'
        $res.Applied | Should Be $false
        (Get-Content -LiteralPath $script:DisposableProfile -Raw).Trim() | Should Be '# legacy custom profile content'
        (Test-Path -LiteralPath $script:TempBackupDir) | Should Be $false
    }

    It 'installs bootstrap with timestamped backup, is idempotent, verifies, and rolls back' {
        $installRes = & $script:BootstrapScript -Action Install -ProfilePaths @($script:DisposableProfile) -BackupDir $script:TempBackupDir -Apply -PassThru
        $installRes.Status | Should Be 'Installed'
        $installRes.Applied | Should Be $true
        (Test-Path -LiteralPath $installRes.BackupPath -PathType Leaf) | Should Be $true
        (Get-Content -LiteralPath $installRes.BackupPath -Raw).Trim() | Should Be '# legacy custom profile content'

        $verifyRes = & $script:BootstrapScript -Action Verify -ProfilePaths @($script:DisposableProfile) -RepoRoot $repoRoot -PassThru
        $verifyRes.Status | Should Be 'ValidBootstrap'

        $secondInstall = & $script:BootstrapScript -Action Install -ProfilePaths @($script:DisposableProfile) -BackupDir $script:TempBackupDir -Apply -PassThru
        $secondInstall.Status | Should Be 'AlreadyInstalled'
        $secondInstall.Applied | Should Be $false

        $rollbackDry = & $script:BootstrapScript -Action Rollback -ProfilePaths @($script:DisposableProfile) -BackupDir $script:TempBackupDir -PassThru
        $rollbackDry.Status | Should Be 'DryRun'

        $rollbackRes = & $script:BootstrapScript -Action Rollback -ProfilePaths @($script:DisposableProfile) -BackupDir $script:TempBackupDir -Apply -PassThru
        $rollbackRes.Status | Should Be 'RolledBack'
        $rollbackRes.Applied | Should Be $true
        (Get-Content -LiteralPath $script:DisposableProfile -Raw).Trim() | Should Be '# legacy custom profile content'

        # Re-install for downstream isolated session tests
        $null = & $script:BootstrapScript -Action Install -ProfilePaths @($script:DisposableProfile) -BackupDir $script:TempBackupDir -Apply
    }

    It 'loads CustomProfile.ps1 via disposable bootstrap in simulated SSH session with User PATH and tools' {
        $out = pwsh -NoProfile -Command @"
`$env:SSH_CONNECTION = '127.0.0.1 12345 127.0.0.1 22'
`$env:MAX_FORCE_INTERACTIVE_PWSH = '1'
`$env:PWSH_REPO = '$repoRoot'
`$env:PATH = [Environment]::GetEnvironmentVariable('Path', 'Machine')
. '$script:DisposableProfile'
foreach (`$cmd in @('eza', 'which', 'fd', 'git', 'ag', 'c2c', 'rwc', 'pclip')) {
    `$c = Get-Command `$cmd -ErrorAction SilentlyContinue | Select-Object -First 1
    "`$cmd=`$(`$null -ne `$c)"
}
"EXPAND_CDS=`$((Get-CdMacroExpansion -Line 'cds' -Cursor 3).Replacement)"
"EXPAND_LL_CDS=`$((Get-CdMacroExpansion -Line 'll cds' -Cursor 6).Replacement)"
ll Config/ | Select-Object -First 2 | Out-Null
"LL_EXIT=`$LASTEXITCODE"
l2 Config/ | Select-Object -First 2 | Out-Null
"L2_EXIT=`$LASTEXITCODE"
"@
        $joined = $out -join "`n"
        $joined | Should Match 'eza=True'
        $joined | Should Match 'which=True'
        $joined | Should Match 'fd=True'
        $joined | Should Match 'git=True'
        $joined | Should Match 'ag=True'
        $joined | Should Match 'c2c=True'
        $joined | Should Match 'rwc=True'
        $joined | Should Match 'pclip=True'
        $joined | Should Match 'EXPAND_CDS=~/src/scripts/'
        $joined | Should Match 'EXPAND_LL_CDS=~/src/scripts/'
        $joined | Should Match 'LL_EXIT=0'
        $joined | Should Match 'L2_EXIT=0'
    }

    It 'preserves automation profile guard when invoked through disposable bootstrap' {
        $out = pwsh -NoProfile -Command @"
`$env:MAX_FORCE_AUTOMATION_PWSH = '1'
`$env:PWSH_REPO = '$repoRoot'
. '$script:DisposableProfile'
"ProfileLoaded=`$global:ProfileLoaded"
"@
        ($out -join "`n") | Should Match 'ProfileLoaded=$'
    }
}
