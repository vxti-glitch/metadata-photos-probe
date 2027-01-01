# PowerShell 7 · prepare.ps1 · Private tooling for Windows QA.
#Requires -Version 7.2
[CmdletBinding()]
param([ValidateSet('local','remote','everything')][string]$Target,
      [string]$Mode, [string]$Evidence, [string]$Revision, [string]$RunId,
      [switch]$PlanOnly, [switch]$Offline, [switch]$Resume)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$requirements = (Join-Path $PSScriptRoot 'windows.txt')
$stamp = (Get-FileHash -Algorithm SHA256 -LiteralPath $requirements).Hash.Substring(0,12)
$envDir = Join-Path $root ".tools/qa-$stamp"
$py = Join-Path $envDir 'Scripts/python.exe'
$bundle = Join-Path $root '.tools/qa-win-wheels'
if (-not $IsWindows) { throw 'The local controller requires 64-bit Windows and Python 3.12.' }
if (-not (Test-Path -LiteralPath $py -PathType Leaf)) {
    $base = if ($env:EDITOR_QA_PYTHON) {$env:EDITOR_QA_PYTHON} else {(Get-Command python -CommandType Application | Select-Object -First 1).Source}
    & $base -I -c 'import sys,struct;sys.exit(0 if sys.version_info[:2]==(3,12) and struct.calcsize("P")==8 else 1)'
    if ($LASTEXITCODE) {throw 'Set EDITOR_QA_PYTHON to 64-bit CPython 3.12.'}
    & $base -I -m venv $envDir
    if ($LASTEXITCODE) {throw 'Unable to prepare the isolated Windows Python environment.'}
}
$install = @('--disable-pip-version-check','--no-deps','--require-hashes','--only-binary=:all:','-q','-r',$requirements)
if (Test-Path -LiteralPath $bundle) { $install += @('--find-links',$bundle) }
if ($Offline) { $install += '--no-index' }
& $py -I -m pip install @install
if ($LASTEXITCODE) { throw 'Unable to install the pinned QA readers.' }
$parameters = @($Target,$Mode)
if ($Evidence) { $parameters += @('--evidence',[IO.Path]::GetFullPath($Evidence, (Get-Location).Path)) }
if ($Revision) { $parameters += @('--revision',$Revision) }
if ($RunId) { $parameters += @('--run',$RunId) }
if ($PlanOnly) { $parameters += '--plan' }
if ($Resume) { $parameters += '--resume' }
if ($Offline) { $parameters += '--offline' }
& $py -I -X utf8 (Join-Path $PSScriptRoot 'controller.py') @parameters
exit $LASTEXITCODE
