# PowerShell 7 · run-local-qa.ps1 · Isolated Metadata Editor quality checks
#Requires -Version 7.2
[CmdletBinding()]
param([ValidateSet('Quick','Full','Visual','Media','Stress','Regression','All')][string]$Mode = 'Quick',
      [string]$Evidence, [string]$Revision, [switch]$PlanOnly, [switch]$Offline)
$ErrorActionPreference = 'Stop'
$PSBoundParameters['Mode'] = $Mode
& (Join-Path $PSScriptRoot 'scripts/qa/prepare.ps1') -Target local @PSBoundParameters
exit $LASTEXITCODE
