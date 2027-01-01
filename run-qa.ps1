# PowerShell 7 · run-qa.ps1 · Isolated Metadata Editor quality checks
#Requires -Version 7.2
[CmdletBinding()]
param([ValidateSet('Everything')][string]$Mode = 'Everything',
      [string]$Evidence, [string]$Revision, [string]$RunId, [switch]$Resume,
      [switch]$PlanOnly, [switch]$Offline)
$ErrorActionPreference = 'Stop'
$PSBoundParameters['Mode'] = $Mode
& (Join-Path $PSScriptRoot 'scripts/qa/prepare.ps1') -Target everything @PSBoundParameters
exit $LASTEXITCODE
