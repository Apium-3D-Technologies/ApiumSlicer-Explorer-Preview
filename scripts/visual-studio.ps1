$msvcComponents = @{
    amd64 = "Microsoft.VisualStudio.Component.VC.Tools.x86.x64"
    arm64 = "Microsoft.VisualStudio.Component.VC.Tools.ARM64"
}

function Get-VsWherePath {
    foreach ($programFiles in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
        if ($programFiles) {
            $candidate = Join-Path $programFiles "Microsoft Visual Studio/Installer/vswhere.exe"
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
}

function Find-Vs2022Path {
    param([string[]]$Components)

    $vswhere = Get-VsWherePath
    if (-not $vswhere) { return }
    $vswhereArgs = @("-latest", "-products", "*", "-version", "[17.0,18.0)", "-property", "installationPath")
    if ($Components) { $vswhereArgs += @("-requires") + $Components }
    & $vswhere @vswhereArgs
    if ($LASTEXITCODE -ne 0) { throw "vswhere failed with exit code $LASTEXITCODE." }
}
