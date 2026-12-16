#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Runs all W11-powershell Pester tests with a single command.
.EXAMPLE
    pwsh -NoProfile -File Tests/Run-Tests.ps1
#>
$ErrorActionPreference = 'Stop'

$testsDir = $PSScriptRoot
$testFiles = Get-ChildItem -LiteralPath $testsDir -Filter '*.Tests.ps1' -File | Sort-Object Name
if ($testFiles.Count -eq 0) {
    throw "No *.Tests.ps1 files found in $testsDir"
}

$pesterModule = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pesterModule) {
    throw 'Pester module is required to run Tests/Run-Tests.ps1'
}

Import-Module $pesterModule.Path -Force
$paths = @($testFiles | ForEach-Object { $_.FullName })
$result = Invoke-Pester -Path $paths -PassThru

if ($result.FailedCount -gt 0) {
    Write-Error "Pester reported $($result.FailedCount) failed test(s)."
    exit 1
}

Write-Host "All W11-powershell tests passed ($($result.PassedCount) passed, $($result.FailedCount) failed)." -ForegroundColor Green
exit 0
