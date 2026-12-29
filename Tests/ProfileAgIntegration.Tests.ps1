Describe 'Profile ag integration loading' {
    BeforeAll {
        $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    }

    It 'loads dynamic\ag_integration.ps1 from the dotfiles repo' {
        $dotfiles = Join-Path $TestDrive 'dotfiles'
        $null = New-Item -ItemType Directory -Path (Join-Path $dotfiles 'dynamic') -Force
        Set-Content -LiteralPath (Join-Path $dotfiles 'dynamic\ag_integration.ps1') -Value @'
Remove-Item Alias:ag -ErrorAction SilentlyContinue
function global:ag { 'from-integration' }
'@
        $profilePath = Join-Path $script:RepoRoot 'Profiles\CustomProfile.ps1'
        $child = @"
`$env:MAX_FORCE_INTERACTIVE_PWSH = '1'
`$env:PWSH_REPO = '$($script:RepoRoot)'
`$env:DOTFILES_REPO = '$dotfiles'
. '$profilePath' *> `$null
"AG_TYPE=`$((Get-Command ag).CommandType)"
"AG_OUTPUT=`$(ag)"
"@
        $output = (pwsh -NoProfile -NonInteractive -Command $child) -join "`n"

        # The adapter must win over the "ag" alias that MiscFunctions defines.
        $output | Should -Match 'AG_TYPE=Function'
        $output | Should -Match 'AG_OUTPUT=from-integration'
    }
}
