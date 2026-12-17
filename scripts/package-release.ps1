[CmdletBinding()]
param(
    [string]$BuildDir = "build",

    [ValidateSet("Debug", "Release", "RelWithDebInfo", "MinSizeRel")]
    [string]$Config = "MinSizeRel",

    [string]$OutputDir = "dist"
)

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

# Resolve relative paths against the repository, independent of the caller's cwd.
if (-not [IO.Path]::IsPathRooted($BuildDir)) {
    $BuildDir = Join-Path $repoRoot $BuildDir
}
if (-not [IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $repoRoot $OutputDir
}

$dllSource = Join-Path $BuildDir "$Config/ApiumSlicerExplorerPreview.dll"
$supportFiles = @(
    (Join-Path $repoRoot "resources/ApiumSlicer.propschema.propdesc")
    (Join-Path $repoRoot "LICENSE")
    (Join-Path $repoRoot "NOTICES.md")
)
foreach ($path in (@($dllSource) + $supportFiles)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Release input not found: $path"
    }
}

# The DOS header points to the PE signature followed by the COFF machine field.
$reader = [IO.BinaryReader]::new([IO.File]::OpenRead($dllSource))
try {
    $reader.BaseStream.Position = 0x3c
    $reader.BaseStream.Position = $reader.ReadUInt32()
    if ($reader.ReadUInt32() -ne 0x00004550) {
        throw "Invalid PE signature in $dllSource"
    }

    $machine = $reader.ReadUInt16()
    $arch = switch ($machine) {
        0x8664 { "amd64" }
        0xaa64 { "arm64" }
        default { throw ("Unsupported PE machine 0x{0:x4} in {1}" -f $machine, $dllSource) }
    }
}
finally {
    $reader.Dispose()
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$assetName = "asxp_win_$arch"
$dllPath = Join-Path $OutputDir "$assetName.dll"
$zipPath = Join-Path $OutputDir "$assetName.zip"
Copy-Item -LiteralPath $dllSource -Destination $dllPath -Force
# Explicit inputs prevent stale build files or debug binaries from entering the ZIP.
Compress-Archive -LiteralPath (@($dllPath) + $supportFiles) -DestinationPath $zipPath -CompressionLevel Optimal -Force

$checksums = foreach ($path in @($dllPath, $zipPath)) {
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    "{0}  {1}" -f $hash, [IO.Path]::GetFileName($path)
}
Set-Content -LiteralPath (Join-Path $OutputDir "SHA256SUMS_$arch.txt") -Value $checksums -Encoding ascii
Write-Host "Release assets written to: $OutputDir"
