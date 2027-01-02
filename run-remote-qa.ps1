# PowerShell 7 · run-remote-qa.ps1 · Isolated Metadata Editor quality checks
#Requires -Version 7.2
[CmdletBinding()]
param([ValidateSet('Quick','Full','Coverage','Native','Core','Controls','Diagnostics','Modern','ModernMedia','Series','Exchange','AdmissionReplay','RecoveryReplay','Reopen','Relaunch','Upgrade','Simulator','Documents','Reconnect','Workspace','Startup','Compare','Presentation','Portrait','Places','Recovery','Driven','Visual','Video','Media','Keychain','Performance','Release','Regression','All')][string]$Mode = 'Quick',
      [string]$Evidence, [string]$Revision, [string]$RunId, [switch]$Resume,
      [switch]$PlanOnly, [switch]$Offline)
$ErrorActionPreference = 'Stop'
$PSBoundParameters['Mode'] = $Mode
& (Join-Path $PSScriptRoot 'scripts/qa/prepare.ps1') -Target remote @PSBoundParameters
exit $LASTEXITCODE
