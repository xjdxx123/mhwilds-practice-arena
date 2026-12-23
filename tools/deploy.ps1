# Copies this project's reframework/ folder into the Monster Hunter Wilds game directory.
# Usage:  powershell -ExecutionPolicy Bypass -File tools\deploy.ps1
# ASCII only on purpose: Windows PowerShell 5.1 misreads UTF-8 files without a BOM.
param(
    [string]$GameDir = 'D:\SteamLibrary\steamapps\common\MonsterHunterWilds'
)
$ErrorActionPreference = 'Stop'

$src = Join-Path (Split-Path $PSScriptRoot -Parent) 'reframework'
if (-not (Test-Path $src)) { throw "Project reframework folder not found: $src" }
if (-not (Test-Path (Join-Path $GameDir 'MonsterHunterWilds.exe'))) {
    throw "MonsterHunterWilds.exe not found in $GameDir (game still downloading, or wrong path?)"
}

$dst = Join-Path $GameDir 'reframework'
New-Item -ItemType Directory -Force $dst | Out-Null

$copied = 0
Get-ChildItem $src -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($src.Length).TrimStart('\')
    $target = Join-Path $dst $rel
    New-Item -ItemType Directory -Force (Split-Path $target -Parent) | Out-Null
    Copy-Item $_.FullName $target -Force
    Write-Host "  copied  reframework\$rel"
    $copied++
}
Write-Host "Deployed $copied file(s) to $dst"

# Floor assets: tools\blender\build_floor.ps1 exports them, tools\make_pak.py
# packs them. REFramework loads every *.pak under <game>\pak_mods at start-up.
$pak = Join-Path $PSScriptRoot 'blender\out\practice_arena_floor.pak'
if (Test-Path $pak) {
    $pakDir = Join-Path $GameDir 'pak_mods'
    New-Item -ItemType Directory -Force $pakDir | Out-Null
    Copy-Item $pak (Join-Path $pakDir 'practice_arena_floor.pak') -Force
    Write-Host "  copied  pak_mods\practice_arena_floor.pak"
} else {
    Write-Warning "No floor pak at $pak - run tools\blender\build_floor.ps1 and tools\make_pak.py first."
}

if (-not (Test-Path (Join-Path $GameDir 'dinput8.dll'))) {
    Write-Warning "dinput8.dll (REFramework) is NOT in the game folder yet - scripts will not load until it is installed."
}
