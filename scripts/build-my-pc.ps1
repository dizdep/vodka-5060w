<#
.SYNOPSIS
Builds VODKA 5060W (vodka.exe, vodka-launcher.exe, and VODKA-5060W-Setup.exe)
for Windows 11 + Intel Core Ultra 7 265K (Arrow Lake 8P+12E, no HT) + 32 GB RAM
+ NVIDIA GeForce RTX 5060 (8 GB Blackwell).

.DESCRIPTION
Compiles vodka.exe with `--features my-pc`, Fat LTO, single codegen unit, and
`-C target-cpu=arrowlake` (or `-TargetCpu native`). Supports:
  - Standard build (`.\scripts\build-my-pc.ps1`)
  - Installer build (`.\scripts\build-my-pc.ps1 -Installer` -> dist\VODKA-5060W-Setup.exe)
  - Two-stage LLVM PGO (`-PgoGenerate` -> play 3-5 min -> `-PgoUse -Installer`)

.EXAMPLE
# Build portable folder + Windows installer VODKA-5060W-Setup.exe:
.\scripts\build-my-pc.ps1 -Installer

.EXAMPLE
# PGO Stage 1 (instrumented binary for a 3-5 min gameplay run):
.\scripts\build-my-pc.ps1 -PgoGenerate

.EXAMPLE
# PGO Stage 2 (merge .profraw and package PGO + Fat LTO VODKA-5060W-Setup.exe):
.\scripts\build-my-pc.ps1 -PgoUse -Installer
#>
[CmdletBinding()]
param(
    [string]$TargetCpu = 'arrowlake',
    [string]$TargetDir = $env:CARGO_TARGET_DIR,
    [string]$OutDir = '',
    [string]$PgoDir = '',
    [switch]$PgoGenerate,
    [switch]$PgoUse,
    [switch]$WithLauncher,
    [switch]$Installer,
    [switch]$SkipShaderKeyCheck
)

$ErrorActionPreference = 'Stop'

if ($PgoGenerate -and $PgoUse) {
    throw 'Pass either -PgoGenerate or -PgoUse, not both.'
}
if ($PgoGenerate -and $Installer) {
    throw 'Do not build an installer from a -PgoGenerate training build. Run -PgoUse -Installer after training.'
}
if ($Installer) {
    $WithLauncher = $true
}

$repo = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
if (-not $TargetDir) { $TargetDir = Join-Path $repo 'target-my-pc' }
$TargetDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TargetDir)
$distDir = Join-Path $repo 'dist'
if (-not $OutDir) { $OutDir = Join-Path $distDir 'vodka-5060w' }
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
if (-not $PgoDir) { $PgoDir = Join-Path $repo 'pgo-data' }
$PgoDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PgoDir)

$targetTriple = 'x86_64-pc-windows-msvc'
$launcherDir = Join-Path $repo 'launcher'

function Find-Dxc {
    if ($env:DXC) {
        $cmd = Get-Command -Name $env:DXC -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cmd) { throw "DXC points to '$env:DXC', which could not be found." }
        return $cmd.Source
    }
    $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    foreach ($root in @($kits, 'C:\VulkanSDK')) {
        $rel = if ($root -eq $kits) { 'x64\dxc.exe' } else { 'Bin\dxc.exe' }
        $versions = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
            Where-Object Name -Match '^\d+\.\d+(\.\d+){0,2}$' |
            Sort-Object { [version]$_.Name } -Descending
        foreach ($v in $versions) {
            $cand = Join-Path $v.FullName $rel
            if (Test-Path -LiteralPath $cand -PathType Leaf) { return $cand }
        }
    }
    $cmd = Get-Command -Name dxc.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    throw 'DXC could not be found. Install Windows 10/11 SDK or Vulkan SDK, or set $env:DXC.'
}

function Find-Makensis {
    if ($env:MAKENSIS) {
        $cmd = Get-Command -Name $env:MAKENSIS -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cmd) { throw "MAKENSIS points to '$env:MAKENSIS', which could not be found." }
        return $cmd.Source
    }
    $cmd = Get-Command -Name makensis.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($cand in @(
        (Join-Path ${env:ProgramFiles(x86)} 'NSIS\makensis.exe'),
        (Join-Path ${env:ProgramFiles} 'NSIS\makensis.exe')
    )) {
        if ($cand -and (Test-Path -LiteralPath $cand -PathType Leaf)) { return $cand }
    }
    throw 'NSIS makensis.exe could not be found. Install NSIS (e.g. winget install NSIS.NSIS or choco install nsis) or set $env:MAKENSIS.'
}

function Find-LlvmProfdata {
    Push-Location -LiteralPath $repo
    try {
        $sysroot = (& rustc --print sysroot).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $sysroot) {
            throw 'Failed to determine rustc sysroot.'
        }
        $rustlib = Join-Path $sysroot 'lib\rustlib'
        foreach ($dir in (Get-ChildItem -LiteralPath $rustlib -Directory -ErrorAction SilentlyContinue)) {
            $tool = Join-Path $dir.FullName 'bin\llvm-profdata.exe'
            if (Test-Path -LiteralPath $tool -PathType Leaf) { return $tool }
        }
        throw 'Missing llvm-profdata.exe. Install it with: rustup component add llvm-tools'
    } finally {
        Pop-Location
    }
}

function Get-LauncherVersion([string]$Path) {
    $packages = @((Get-Content -LiteralPath $Path -Raw) -csplit '(?m)^(?=\[)' |
        Where-Object { $_ -cmatch '^(?:\[package\]|\[\[package\]\])\s' -and $_ -cmatch '(?m)^name\s*=\s*"larp-launcher"\s*$' })
    if ($packages.Count -ne 1 -or $packages[0] -cnotmatch '(?m)^version\s*=\s*"([^"]+)"\s*$') {
        throw "Expected one larp-launcher package with a version in '$Path'."
    }
    $Matches[1]
}

function Get-BuildIds([byte[]]$Bytes) {
    $text = [Text.Encoding]::GetEncoding(28591).GetString($Bytes)
    @([regex]::Matches($text, 'VODKA-BUILD-ID:([0-9a-f]{12}-\d{14});') | ForEach-Object { $_.Groups[1].Value } |
        Select-Object -Unique)
}

function Assert-BuildId([string]$Name, [byte[]]$Bytes, [string]$Expected) {
    $ids = @(Get-BuildIds $Bytes)
    if ($ids.Count -ne 1 -or $ids[0] -ne $Expected) {
        $found = if ($ids.Count) { $ids -join ', ' } else { 'none' }
        throw "$Name has build ID $found, expected $Expected."
    }
}

function Set-ProcEnv([string]$Name, $Value) {
    if ($null -eq $Value) {
        Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue
    } else {
        [Environment]::SetEnvironmentVariable($Name, [string]$Value, 'Process')
    }
}

function Invoke-WithEnv([string]$Dir, [hashtable]$Env, [scriptblock]$Cmd) {
    $prev = @{}
    Push-Location -LiteralPath $Dir
    try {
        foreach ($k in $Env.Keys) {
            $prev[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
            Set-ProcEnv $k $Env[$k]
        }
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = $null
        & $Cmd
        if ($LASTEXITCODE -ne 0) {
            throw "Command failed in '$Dir' with exit code $LASTEXITCODE."
        }
    } finally {
        Pop-Location
        foreach ($k in $prev.Keys) {
            Set-ProcEnv $k $prev[$k]
        }
    }
}

function Find-Pnpm {
    $uiEnv = @{ COREPACK_ENABLE_AUTO_PIN = '0'; COREPACK_ENABLE_DOWNLOAD_PROMPT = '0'; CI = 'true' }
    foreach ($name in 'pnpm', 'corepack') {
        $runner = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $runner) { continue }
        $pnpmArgs = @(if ($name -eq 'corepack') { 'pnpm' })
        try {
            Invoke-WithEnv $launcherDir $uiEnv { & $runner.Source @pnpmArgs --version } | Out-Null
            return @{ Source = $runner.Source; Args = $pnpmArgs; Env = $uiEnv }
        } catch {
            Write-Verbose "Failed to probe pnpm via '$($runner.Source)': $_"
        }
    }
    throw 'Cannot run pnpm non-interactively. Install pnpm (npm install -g pnpm) or enable Corepack.'
}

# Validate all required tools upfront before spending time on Fat LTO linking.
$dxc = Find-Dxc
$makensis = if ($Installer) { Find-Makensis } else { $null }
$pnpm = if ($WithLauncher) { Find-Pnpm } else { $null }
$version = Get-LauncherVersion (Join-Path $launcherDir 'src-tauri\Cargo.toml')

Write-Host "VODKA 5060W v$version"
Write-Host "Using DXC: $dxc"
if ($makensis) { Write-Host "Using NSIS: $makensis" }

$commit = (& git -C $repo rev-parse --short=12 HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $commit -notmatch '^[0-9a-f]{12}$') { $commit = '000000000000' }
$buildId = "$commit-" + (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')

# Build launcher frontend first if needed so any UI/pnpm issue fails fast.
if ($WithLauncher) {
    Write-Host 'Building launcher web UI...'
    $pnpmExe = $pnpm.Source
    $pnpmArgs = $pnpm.Args
    Invoke-WithEnv $launcherDir $pnpm.Env { & $pnpmExe @pnpmArgs install --frozen-lockfile }
    Invoke-WithEnv $launcherDir $pnpm.Env { & $pnpmExe @pnpmArgs run build }
}

$rustFlags = @('-C', "target-cpu=$TargetCpu")
$features = @('my-pc')
$lto = 'fat'
$cgu = '1'

if ($PgoGenerate) {
    New-Item -ItemType Directory -Path $PgoDir -Force | Out-Null
    Get-ChildItem -LiteralPath $PgoDir -Filter '*.profraw' -ErrorAction SilentlyContinue | Remove-Item -Force
    $pgoPath = $PgoDir.Replace('\', '/')
    $rustFlags += @('-C', "profile-generate=$pgoPath")
    $features += 'pgo-flush'
    # Training build links much faster with thin LTO; final -PgoUse build uses fat LTO + CGU=1.
    $lto = 'thin'
    $cgu = '16'
    Write-Host "Mode: PGO Generate -> $PgoDir"
} elseif ($PgoUse) {
    $profdataTool = Find-LlvmProfdata
    $rawFiles = @(Get-ChildItem -LiteralPath $PgoDir -Filter '*.profraw' -File -ErrorAction SilentlyContinue)
    if ($rawFiles.Count -eq 0) {
        throw "No .profraw files found in '$PgoDir'. Run with -PgoGenerate and play the game for 3-5 minutes first."
    }
    $merged = Join-Path $PgoDir 'merged.profdata'
    Write-Host "Merging $($rawFiles.Count) PGO profile file(s) -> $merged"
    & $profdataTool merge -o $merged ($rawFiles | ForEach-Object { $_.FullName })
    if ($LASTEXITCODE -ne 0) { throw "llvm-profdata merge failed (exit $LASTEXITCODE)." }
    $mergedPosix = $merged.Replace('\', '/')
    $rustFlags += @('-C', "profile-use=$mergedPosix", '-C', 'llvm-args=-pgo-warn-missing-function=false')
    Write-Host "Mode: PGO Use + Fat LTO + target-cpu=$TargetCpu"
} else {
    Write-Host "Mode: Release + Fat LTO + target-cpu=$TargetCpu + features=my-pc"
}

$featureArg = $features -join ','
$buildEnv = @{
    DXC = $dxc
    RUSTFLAGS = $null
    CARGO_ENCODED_RUSTFLAGS = ($rustFlags -join [char]31)
    CARGO_TARGET_DIR = $TargetDir
    CARGO_PROFILE_RELEASE_LTO = $lto
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS = $cgu
    VODKA_BUILD_ID = $buildId
}

Write-Host "Building vodka.exe (features: $featureArg, LTO: $lto, CGU: $cgu)..."
Invoke-WithEnv $repo $buildEnv {
    cargo build --release --locked -p larp --target $targetTriple --features $featureArg
}

$exe = Join-Path $TargetDir "$targetTriple\release\vodka.exe"
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
    throw "Expected built binary at '$exe'."
}
Assert-BuildId 'vodka.exe' ([IO.File]::ReadAllBytes($exe)) $buildId

if (-not $SkipShaderKeyCheck) {
    Write-Host 'Verifying embedded shader translation manifest (vodka.exe shader-key)...'
    $cleanEnv = @{}
    foreach ($v in (Get-ChildItem Env: | Where-Object Name -Like 'LARP_*')) {
        $cleanEnv[$v.Name] = $null
    }
    Invoke-WithEnv $repo $cleanEnv { & $exe shader-key }
}

$launcherExe = $null
if ($WithLauncher) {
    $launcherTargetDir = Join-Path $TargetDir 'launcher'
    Write-Host 'Building vodka-launcher.exe (features: vodka-5060w)...'
    Invoke-WithEnv (Join-Path $launcherDir 'src-tauri') @{
        RUSTFLAGS = $null
        CARGO_ENCODED_RUSTFLAGS = $null
        CARGO_TARGET_DIR = $launcherTargetDir
        VODKA_BUILD_ID = $buildId
    } { cargo build --release --locked --features vodka-5060w }
    $launcherExe = Join-Path $launcherTargetDir 'release\larp-launcher.exe'
    if (-not (Test-Path -LiteralPath $launcherExe -PathType Leaf)) {
        throw "Expected built launcher at '$launcherExe'."
    }
    Assert-BuildId 'vodka-launcher.exe' ([IO.File]::ReadAllBytes($launcherExe)) $buildId
}

# Collect compiled non-retired replacement shaders (matching build-release.ps1).
$shaderSource = Join-Path $repo 'shaders\replace'
$shaderOutput = Join-Path $repo 'target\shader-replace'
$shaderReplaceRs = Get-Content -Raw -LiteralPath (Join-Path $repo 'crates\larp-gpu\src\retired_shaders.rs')
$retiredBlocks = [regex]::Matches(($shaderReplaceRs -replace '(?m)//.*$', ''),
    '(?ms)^[ \t]*const RETIRED:\s*&\[&str\]\s*=\s*&\[(.*?)\];')
if ($retiredBlocks.Count -ne 1) { throw 'Expected one RETIRED shader list in retired_shaders.rs.' }
$retiredBlock = $retiredBlocks[0].Groups[1].Value.Trim() -replace ',$', ''
$retiredShaders = foreach ($entry in $retiredBlock.Split(',')) {
    if ($entry.Trim() -cnotmatch '^"([0-9a-f]{16}\.(?:compute|pixel|vertex|mesh))"$') {
        throw "Invalid RETIRED shader entry: '$entry'."
    }
    $Matches[1]
}
$sources = @(Get-ChildItem -LiteralPath $shaderSource -File |
    Where-Object Extension -In '.hlsl', '.views', '.interface', '.cbvs', '.srvs', '.tsrvs', '.tuavs' |
    Where-Object {
        $stem = [IO.Path]::GetFileNameWithoutExtension($_.Name).ToLowerInvariant()
        $retiredShaders -notcontains $stem
    })
$shadowName = '191ecaed66eea3b1.compute.dxil'
$shaderFiles = [ordered]@{}
foreach ($source in $sources) {
    $name = if ($source.Extension -eq '.hlsl') { [IO.Path]::ChangeExtension($source.Name, '.dxil') } else { $source.Name }
    $path = Join-Path $shaderOutput $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing shader output '$path'." }
    $shaderFiles[$name] = Get-Item -LiteralPath $path
    if ($name -eq $shadowName) {
        $odName = "nvidia-od/$shadowName"
        $odPath = Join-Path $shaderOutput $odName
        if (-not (Test-Path -LiteralPath $odPath -PathType Leaf)) { throw "Missing Blackwell shader '$odPath'." }
        $shaderFiles[$odName] = Get-Item -LiteralPath $odPath
    }
}

$copies = [ordered]@{
    'LICENSE' = 'LICENSE'
    'README.md' = 'README.md'
    'CHANGELOG.md' = 'CHANGELOG.md'
    'scripts/get-runtimes.ps1' = 'scripts\get-runtimes.ps1'
    'scripts/run-my-pc.ps1' = 'scripts\run-my-pc.ps1'
    'licenses/Archivo-OFL.txt' = 'crates\larp-overlay\assets\OFL.txt'
    'licenses/D3D12MA-LICENSE.txt' = 'crates\larp-gpu\d3d12ma\LICENSE.txt'
    'licenses/D3D12MA-NOTICES.txt' = 'crates\larp-gpu\d3d12ma\NOTICES.txt'
    'licenses/NIS-LICENSE.txt' = 'crates\larp-gpu\src\nis\LICENSE.txt'
    'licenses/VI-Ultrawide-CREDITS.txt' = 'crates\larp-ultrawide\CREDITS.txt'
}

function Populate-Payload([string]$Dest) {
    foreach ($sub in @('scripts', 'licenses', 'shader-replace')) {
        New-Item -ItemType Directory -Path (Join-Path $Dest $sub) -Force | Out-Null
    }
    Copy-Item -LiteralPath $exe -Destination (Join-Path $Dest 'vodka.exe') -Force
    if ($launcherExe) {
        Copy-Item -LiteralPath $launcherExe -Destination (Join-Path $Dest 'vodka-launcher.exe') -Force
    }
    foreach ($name in $copies.Keys) {
        Copy-Item -LiteralPath (Join-Path $repo $copies[$name]) -Destination (Join-Path $Dest $name) -Force
    }
    $notices = Join-Path $Dest 'licenses/D3D12MA-NOTICES.txt'
    $archivo = [IO.File]::ReadAllText((Join-Path $Dest 'licenses/Archivo-OFL.txt'))
    [IO.File]::AppendAllText($notices, "`r`n`r`nArchivo`r`n`r`n$archivo")
    $nis = [IO.File]::ReadAllText((Join-Path $Dest 'licenses/NIS-LICENSE.txt'))
    $nis = $nis -replace '(?m)^// ?', ''
    [IO.File]::AppendAllText($notices, "`r`n`r`nNVIDIA Image Scaling (NIS)`r`n`r`n$nis")
    if ($shaderFiles.Contains("nvidia-od/$shadowName")) {
        New-Item -ItemType Directory -Path (Join-Path $Dest 'shader-replace\nvidia-od') -Force | Out-Null
    }
    foreach ($name in $shaderFiles.Keys) {
        Copy-Item -LiteralPath $shaderFiles[$name].FullName -Destination (Join-Path $Dest "shader-replace/$name") -Force
    }
}

# Stage into $OutDir without touching existing saves, caches, or downloaded runtimes.
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
Populate-Payload $OutDir

if ($Installer) {
    $stage = Join-Path $distDir ('.stage-5060w-' + [guid]::NewGuid().ToString('N'))
    $payload = Join-Path $stage 'payload'
    try {
        New-Item -ItemType Directory -Path $payload -Force | Out-Null
        Populate-Payload $payload

        $entryNames = @('vodka.exe', 'vodka-launcher.exe') + @($copies.Keys) +
            @($shaderFiles.Keys | ForEach-Object { "shader-replace/$_" })

        # Portable ZIP
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zipName = 'vodka-5060w-win64.zip'
        $zipStage = Join-Path $stage $zipName
        $archive = [IO.Compression.ZipFile]::Open($zipStage, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($entryName in $entryNames) {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                    $archive, (Join-Path $payload $entryName), $entryName, [IO.Compression.CompressionLevel]::Optimal)
            }
        } finally {
            $archive.Dispose()
        }

        # NSIS Windows Installer: VODKA-5060W-Setup.exe
        $setupName = 'VODKA-5060W-Setup.exe'
        $setupStage = Join-Path $stage $setupName
        $nsi = Join-Path $PSScriptRoot 'vodka-5060w-setup.nsi'
        $icon = Join-Path $launcherDir 'src-tauri\icons\icon.ico'
        $uninstallFiles = Join-Path $stage 'uninstall-files.nsh'
        $deletes = foreach ($entryName in $entryNames) {
            if ($entryName -notmatch '^[a-zA-Z0-9_./-]+$' -or $entryName.Contains('..')) {
                throw "Unexpected package name: $entryName"
            }
            'Delete "$INSTDIR\' + $entryName.Replace('/', '\') + '"'
        }
        Set-Content -LiteralPath $uninstallFiles -Value $deletes -Encoding ascii

        Write-Host "Packaging Windows installer -> $setupName..."
        Invoke-WithEnv $repo @{} {
            & $makensis /V2 "/DVERSION=$version" "/DPAYLOAD=$payload" "/DICON=$icon" "/DOUTFILE=$setupStage" "/DUNINSTALL_FILES=$uninstallFiles" $nsi
        }
        if (-not (Test-Path -LiteralPath $setupStage -PathType Leaf) -or (Get-Item -LiteralPath $setupStage).Length -lt 1MB) {
            throw "Installer '$setupStage' is missing or unexpectedly small."
        }

        $zipDest = Join-Path $distDir $zipName
        $setupDest = Join-Path $distDir $setupName
        Move-Item -LiteralPath $zipStage -Destination $zipDest -Force
        Move-Item -LiteralPath $setupStage -Destination $setupDest -Force

        $zipHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipDest).Hash.ToLowerInvariant()
        $setupHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $setupDest).Hash.ToLowerInvariant()
        $sumsDest = Join-Path $distDir 'SHA256SUMS-5060W.txt'
        Set-Content -LiteralPath $sumsDest -Value @("$setupHash  $setupName", "$zipHash  $zipName") -Encoding ascii

        Write-Host ''
        Write-Host "Installer ready: $setupDest"
        Write-Host "Portable ZIP:    $zipDest"
        Write-Host "Checksums:       $sumsDest"
    } finally {
        if (Test-Path -LiteralPath $stage -PathType Container) {
            Remove-Item -LiteralPath $stage -Recurse -Force
        }
    }
}

Write-Host ''
Write-Host "Build complete (v$version, build $buildId, $($shaderFiles.Count) shader files) -> $OutDir"
if ($PgoGenerate) {
    Write-Host 'Next step:'
    Write-Host "  1. Play for 3-5 minutes (downtown driving + traffic) using $OutDir\vodka.exe"
    Write-Host '  2. Close the game and run: .\scripts\build-my-pc.ps1 -PgoUse -Installer'
} elseif (-not $Installer) {
    Write-Host "Run via: $OutDir\scripts\run-my-pc.ps1 -GameExe '<path\to\game_scarlett_master.exe>'"
}
