<#
.SYNOPSIS
Launches VODKA tuned for Windows 11 + Core Ultra 7 265K (8P+12E) + 32 GB RAM
+ RTX 5060 (8 GB Blackwell) at 1080p Series S (Max FPS & stable frametime).

.EXAMPLE
.\scripts\run-my-pc.ps1 -GameExe 'D:\Games\Title\game_scarlett_master.exe'

.EXAMPLE
# First run: prewarm all shaders and driver pipelines offline before playing
.\scripts\run-my-pc.ps1 -GameExe 'D:\Games\Title\game_scarlett_master.exe' -PrepareShaders

.EXAMPLE
# DLAA + 3x Multi-Frame Generation
.\scripts\run-my-pc.ps1 -GameExe 'D:\Games\Title\game_scarlett_master.exe' -DlssMode native -Fg 3x
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$GameExe,

    [ValidateSet('quality', 'balanced', 'native')]
    [string]$DlssMode = 'quality',

    [ValidateSet('off', '2x', '3x', '4x')]
    [string]$Fg = '2x',

    [ValidateSet('series-s', 'series-x')]
    [string]$Console = 'series-s',

    [string]$Resolution = '1920x1080',

    [int]$FrameRate = 0,

    [switch]$LowLatency,

    [switch]$PrepareShaders
)

$ErrorActionPreference = 'Stop'

# Locate vodka.exe beside this script's parent folder (dist\vodka-my-pc) or current directory.
$root = Split-Path -Parent $PSScriptRoot
$vodka = Join-Path $root 'vodka.exe'
if (-not (Test-Path -LiteralPath $vodka -PathType Leaf)) {
    $vodka = Join-Path $PWD.Path 'vodka.exe'
}
if (-not (Test-Path -LiteralPath $vodka -PathType Leaf)) {
    throw "vodka.exe not found in '$root' or '$($PWD.Path)'. Run .\scripts\build-my-pc.ps1 first."
}
$vodkaDir = Split-Path -Parent $vodka

if (-not (Test-Path -LiteralPath $GameExe -PathType Leaf)) {
    throw "Game executable not found at '$GameExe'."
}
$gameDir = Split-Path -Parent $GameExe

# Runtime directories (run scripts\get-runtimes.ps1 -Components D3D12,DLSS,Streamline,SDL3 once).
$dlssDir = Join-Path $vodkaDir 'dlss'
$slDir = Join-Path $vodkaDir 'streamline'
$shaderDir = Join-Path $vodkaDir 'shader-replace'

if (Test-Path -LiteralPath $dlssDir -PathType Container) { $env:LARP_DLSS_PATH = $dlssDir }
if (Test-Path -LiteralPath $slDir -PathType Container) { $env:LARP_STREAMLINE_DIR = $slDir }
if (Test-Path -LiteralPath $shaderDir -PathType Container) { $env:LARP_SHADER_REPLACE = $shaderDir }

# --- CPU Topology: Core Ultra 7 265K (8 Lion Cove P-cores + 12 Skymont E-cores, no HT) ---
$env:LARP_CORES = 'fast'                     # Title + frame threads on 8 P-cores
$env:LARP_BG_ECORES = '1'                    # DStorage (12 workers) + in-world PSOs on 12 E-cores
$env:LARP_AUDIO_CORES = 'ecores'             # Offload Opus/DSP/XMA audio to E-cores (zero P-core preemption)
$env:LARP_AUDIO_MMCSS = '1'                  # Pro Audio QoS for glitch-free audio on E-cores
$env:LARP_SUBRENDER_WORKERS = '8'            # All 8 uncontended physical P-cores
$env:LARP_IN_WORLD_PIPELINE_WORKERS = '6'    # Fast E-core PSO compilation without touching P-cores
$env:LARP_SEND_AS_PREPARED_PARTS = '3'       # Full 3-way CPU/GPU submission overlap
$env:LARP_SEND_AS_PREPARED_MIN_WEIGHT = '256'

# --- RAM: 32 GB ---
$env:LARP_KEEP_GRAPHICS_PIPELINES = 'all'    # Keep all graphics PSOs + quad variants resident in RAM
$env:LARP_DSTORAGE_CACHE_GB = '24'           # Generous disk/BCPack cache

# --- GPU: RTX 5060 8 GB Blackwell @ 1080p Series S (Max FPS & Stable Frametime) ---
$env:LARP_RESOLUTION = $Resolution
$env:LARP_RR = '0'                           # Ray Reconstruction off for max FPS & 8 GB VRAM headroom
$env:LARP_RR_RAW = '0'                       # Raw Reflections off
$env:LARP_FULL_REFLECTIONS = '0'             # Keep fast Series S reflection budget
$env:LARP_FRAME_PACING = if ($LowLatency) { '0' } else { '1' }

if ($FrameRate -gt 0) {
    $env:LARP_FRAME_RATE = [string]$FrameRate
} else {
    Remove-Item Env:LARP_FRAME_RATE -ErrorAction SilentlyContinue
}

if ($PrepareShaders) {
    Write-Host "Prewarming shaders & driver pipelines (Full mode) for '$gameDir'..."
    & $vodka prepare-shaders $gameDir --prepare-mode full
    if ($LASTEXITCODE -ne 0) { throw "prepare-shaders failed with exit code $LASTEXITCODE." }
}

Write-Host "Launching VODKA ($Console, $Resolution, DLSS $DlssMode, FG $Fg)..."
Write-Host "Tip: ensure settings.ini has upscaler = dlss, upscaler_mode = $DlssMode, frame_generator = dlss, frame_generation = $Fg, reflex = on"
& $vodka run $GameExe --execute --console $Console
