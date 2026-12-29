Describe 'Profile FNM initialization' {
    BeforeAll {
        $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    }

    It 'initializes fnm when a PATH entry contains a stray double quote' -Skip:(-not (Get-Command fnm -ErrorAction SilentlyContinue)) {
        # "fnm env" writes PATH into a double-quoted string, so an unhandled quote is a parse error.
        $profilePath = Join-Path $script:RepoRoot 'Profiles\CustomProfile.ps1'
        $child = @"
`$env:MAX_FORCE_INTERACTIVE_PWSH = '1'
`$env:PWSH_REPO = '$($script:RepoRoot)'
`$env:PATH = `$env:PATH.TrimEnd(';') + ';C:\stray-quote-entry"'
. '$profilePath' *>&1 | Out-String -Stream | Where-Object { `$_ -match 'Failed FNM init' }
"MULTISHELL_ON_PATH=`$([bool]`$env:FNM_MULTISHELL_PATH -and (`$env:PATH -split ';') -contains `$env:FNM_MULTISHELL_PATH)"
"ENTRY_KEPT=`$((`$env:PATH -split ';') -contains 'C:\stray-quote-entry')"
"@
        $output = (pwsh -NoProfile -NonInteractive -Command $child) -join "`n"

        $output | Should -Not -Match 'Failed FNM init'
        $output | Should -Match 'MULTISHELL_ON_PATH=True'
        $output | Should -Match 'ENTRY_KEPT=True'
    }
}
