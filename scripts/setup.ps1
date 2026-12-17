$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "visual-studio.ps1")

function Install-WinGetPackage {
    param([string]$Id, [string[]]$InstallerArgs)

    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        throw "WinGet is required to install $Id. Install or update App Installer and run task setup again."
    }
    winget.exe install --id $Id --exact --source winget --accept-package-agreements --accept-source-agreements @InstallerArgs
    if ($LASTEXITCODE -ne 0) { throw "WinGet could not install ${Id} (exit code $LASTEXITCODE)." }
}

$cmake = Get-Command cmake.exe -ErrorAction SilentlyContinue
$cmakeVersion = if ($cmake) { & $cmake.Source --version | Select-Object -First 1 }
if ($cmakeVersion -notmatch '^cmake version (\d+\.\d+\.\d+)' -or [version]$Matches[1] -lt [version]"3.21") {
    Install-WinGetPackage -Id "Kitware.CMake"
    Write-Host "Open a new terminal after setup to pick up CMake on PATH."
} else {
    Write-Host "$cmakeVersion is available."
}

$sdkComponent = "Microsoft.VisualStudio.Component.Windows11SDK.26100"
$components = @($msvcComponents.amd64, $msvcComponents.arm64, $sdkComponent)
if (Find-Vs2022Path -Components $components) {
    Write-Host "MSVC and the Windows SDK are available for AMD64 and ARM64."
    return
}

$componentArgs = ($components | ForEach-Object { "--add $_" }) -join " "
$existingVs = Find-Vs2022Path
if ($existingVs) {
    Write-Host "Adding C++ tools and the Windows SDK to $existingVs"
    $installer = Join-Path (Split-Path (Get-VsWherePath)) "setup.exe"
    $modifyArgs = "modify --installPath `"$existingVs`" --passive --norestart $componentArgs"
    $process = Start-Process -FilePath $installer -ArgumentList $modifyArgs -Verb RunAs -Wait -PassThru
    if ($process.ExitCode -eq 3010) {
        Write-Host "Restart Windows to finish installing the Visual Studio components."
        return
    }
    if ($process.ExitCode -ne 0) {
        throw "Visual Studio Installer failed with exit code $($process.ExitCode)."
    }
} else {
    $override = "--passive --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools $componentArgs"
    Install-WinGetPackage -Id "Microsoft.VisualStudio.2022.BuildTools" -InstallerArgs @("--override", $override)
}

if (-not (Find-Vs2022Path -Components $components)) {
    throw "Visual Studio 2022 with the AMD64 and ARM64 C++ tools and the Windows SDK was not found after setup."
}
Write-Host "MSVC and the Windows SDK are available for AMD64 and ARM64."
