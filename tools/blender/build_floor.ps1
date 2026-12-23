# Builds the floor assets with Blender in background mode.
# Blender is pointed at this folder's own scripts/config directories, so the
# user's Blender preferences and add-ons are neither read nor changed.
# ASCII only on purpose (Windows PowerShell 5.1 and UTF-8 without BOM).
param(
    [string]$Blender = 'C:\Program Files (x86)\Steam\steamapps\common\Blender\blender.exe',
    [string]$OutDir = (Join-Path $PSScriptRoot 'out')
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Blender)) { throw "blender.exe not found: $Blender" }

$env:BLENDER_USER_SCRIPTS = Join-Path $PSScriptRoot 'user_scripts'
$env:BLENDER_USER_CONFIG = Join-Path $PSScriptRoot 'config'
if (-not (Test-Path (Join-Path $env:BLENDER_USER_SCRIPTS 'addons\RE-Mesh-Editor-main\__init__.py'))) {
    throw "RE Mesh Editor is missing from $env:BLENDER_USER_SCRIPTS\addons"
}
New-Item -ItemType Directory -Force $env:BLENDER_USER_CONFIG, $OutDir | Out-Null

& $Blender --background --factory-startup --python (Join-Path $PSScriptRoot 'make_floor.py') -- $OutDir
if ($LASTEXITCODE -ne 0) { throw "Blender exited with code $LASTEXITCODE" }
Get-ChildItem $OutDir | Select-Object Name, Length | Format-Table -AutoSize
