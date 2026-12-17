<#
.SYNOPSIS
Build the extension and optionally refresh local registration.
.DESCRIPTION
Use -Register to build and register a private copy of the new DLL. Legacy locks
on the build output are released first. Use -StopProcesses to release locks
without registering.
Explorer is restored if it was stopped to release a DLL lock. Add
-RestartExplorer to restart Explorer and its preview hosts in the current
Windows session after successful registration.
-Architecture selects a Visual Studio target and defaults its output to
build-task/<architecture>. Use -CleanTaskBuilds to remove that build tree.
.EXAMPLE
./scripts/build.ps1 -Register
.EXAMPLE
./scripts/build.ps1 -Ninja -BuildDir build-gpu-ninja -Register -RestartExplorer
.EXAMPLE
./scripts/build.ps1 -Ninja
.EXAMPLE
./scripts/build.ps1 -BuildDir build-review -Clean -StopProcesses
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidateSet("VisualStudio", "Ninja")]
    [string]$Generator = "VisualStudio",

    [ValidateSet("Debug", "Release", "RelWithDebInfo", "MinSizeRel")]
    [string]$Config = "MinSizeRel",

    [ValidateSet("Native", "amd64", "arm64")]
    [string]$Architecture,

    [string]$BuildDir = "",
    [switch]$Clean,
    [switch]$CleanTaskBuilds,
    [switch]$Ninja,
    [switch]$Register,
    [switch]$RestartExplorer,
    [switch]$StopProcesses,
    [switch]$SoftStop,

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$RemainingArgs
)

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$taskBuildRoot = Join-Path $repoRoot "build-task"
$script:buildSessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
$script:explorerNeedsRestore = $false
. (Join-Path $PSScriptRoot "visual-studio.ps1")

function Get-NativeArchitecture {
    # Process architecture can be x86 or x64 under emulation on ARM64.
    if (-not ([System.Management.Automation.PSTypeName]'Apium.NativeArchitecture').Type) {
        Add-Type -Namespace Apium -Name NativeArchitecture -MemberDefinition @"
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);
"@
    }
    [uint16]$processMachine = 0
    [uint16]$nativeMachine = 0
    if (-not [Apium.NativeArchitecture]::IsWow64Process2([IntPtr](-1), [ref]$processMachine, [ref]$nativeMachine)) {
        throw [ComponentModel.Win32Exception]::new()
    }

    switch ($nativeMachine) {
        0x8664 { return "amd64" }
        0xAA64 { return "arm64" }
        default { throw ("Unsupported Windows architecture (machine type 0x{0:X4})." -f $nativeMachine) }
    }
}

function Get-VsDevCmdPath {
    $vswhere = Get-VsWherePath
    if (-not $vswhere) {
        throw "vswhere.exe not found. Install Visual Studio 2022 with C++ tools."
    }

    $installPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $installPath) {
        throw "No Visual Studio installation with MSVC tools was found."
    }

    $installPath = ($installPath | Select-Object -First 1).Trim()
    $vsDevCmd = Join-Path $installPath "Common7\Tools\VsDevCmd.bat"
    if (-not (Test-Path $vsDevCmd)) {
        throw "VsDevCmd.bat not found at: $vsDevCmd"
    }

    return $vsDevCmd
}

function Get-LockingPidsFromRestartManager {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )

    if (-not ([System.Management.Automation.PSTypeName]'RestartManagerNative').Type) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class RestartManagerNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct RM_UNIQUE_PROCESS {
        public int dwProcessId;
        public System.Runtime.InteropServices.ComTypes.FILETIME ProcessStartTime;
    }

    public enum RM_APP_TYPE {
        RmUnknownApp = 0,
        RmMainWindow = 1,
        RmOtherWindow = 2,
        RmService = 3,
        RmExplorer = 4,
        RmConsole = 5,
        RmCritical = 1000
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct RM_PROCESS_INFO {
        public RM_UNIQUE_PROCESS Process;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string strAppName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string strServiceShortName;
        public RM_APP_TYPE ApplicationType;
        public uint AppStatus;
        public uint TSSessionId;
        [MarshalAs(UnmanagedType.Bool)]
        public bool bRestartable;
    }

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    public static extern int RmStartSession(out uint pSessionHandle, int dwSessionFlags, string strSessionKey);

    [DllImport("rstrtmgr.dll")]
    public static extern int RmEndSession(uint pSessionHandle);

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    public static extern int RmRegisterResources(
        uint pSessionHandle,
        uint nFiles,
        string[] rgsFilenames,
        uint nApplications,
        IntPtr rgApplications,
        uint nServices,
        string[] rgsServiceNames
    );

    [DllImport("rstrtmgr.dll")]
    public static extern int RmGetList(
        uint dwSessionHandle,
        out uint pnProcInfoNeeded,
        ref uint pnProcInfo,
        [In, Out] RM_PROCESS_INFO[] rgAffectedApps,
        ref uint lpdwRebootReasons
    );
}
"@
    }

    [uint32]$sessionHandle = 0
    $sessionKey = [Guid]::NewGuid().ToString()
    $start = [RestartManagerNative]::RmStartSession([ref]$sessionHandle, 0, $sessionKey)
    if ($start -ne 0) {
        return @()
    }

    try {
        $register = [RestartManagerNative]::RmRegisterResources(
            $sessionHandle,
            1,
            @($FilePath),
            0,
            [IntPtr]::Zero,
            0,
            $null
        )
        if ($register -ne 0) {
            return @()
        }

        [uint32]$needed = 0
        [uint32]$count = 0
        [uint32]$reasons = 0
        $first = [RestartManagerNative]::RmGetList($sessionHandle, [ref]$needed, [ref]$count, $null, [ref]$reasons)

        $ERROR_MORE_DATA = 234
        if ($first -ne 0 -and $first -ne $ERROR_MORE_DATA) {
            return @()
        }
        if ($needed -eq 0) {
            return @()
        }

        $apps = New-Object RestartManagerNative+RM_PROCESS_INFO[] $needed
        $count = $needed
        $second = [RestartManagerNative]::RmGetList($sessionHandle, [ref]$needed, [ref]$count, $apps, [ref]$reasons)
        if ($second -ne 0) {
            return @()
        }

        $pids = @()
        for ($i = 0; $i -lt [int]$count; $i++) {
            $pids += $apps[$i].Process.dwProcessId
        }
        return $pids
    }
    finally {
        [void][RestartManagerNative]::RmEndSession($sessionHandle)
    }
}

function Get-LockingPidsFromProcessModules {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ResolvedDllPath
    )

    $wanted = $ResolvedDllPath.ToLowerInvariant()
    $pids = New-Object System.Collections.Generic.HashSet[int]

    foreach ($proc in Get-Process -ErrorAction SilentlyContinue) {
        try {
            foreach ($module in $proc.Modules) {
                if ($null -eq $module.FileName) {
                    continue
                }
                if ($module.FileName.ToLowerInvariant() -eq $wanted) {
                    [void]$pids.Add($proc.Id)
                    break
                }
            }
        }
        catch {
            continue
        }
    }

    return @($pids)
}

function Stop-PidList {
    param(
        [int[]]$Pids,
        [switch]$SoftStop
    )

    $currentPid = $PID
    foreach ($pidValue in ($Pids | Sort-Object -Unique)) {
        if ($pidValue -eq $currentPid) {
            continue
        }

        $proc = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
        if (-not $proc) {
            continue
        }

        try {
            $restoreExplorer = $proc.ProcessName -eq "explorer" -and $proc.SessionId -eq $script:buildSessionId
            if ($SoftStop) {
                Stop-Process -Id $pidValue -ErrorAction Stop
            }
            else {
                Stop-Process -Id $pidValue -Force -ErrorAction Stop
            }
            if ($restoreExplorer) { $script:explorerNeedsRestore = $true }
            Write-Host ("Stopped PID {0} ({1})" -f $proc.Id, $proc.ProcessName)
        }
        catch {
            Write-Warning ("Could not stop PID {0} ({1}): {2}" -f $proc.Id, $proc.ProcessName, $_.Exception.Message)
        }
    }
}

function Test-ExclusiveWriteOpen {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $fs.Close()
        return $true
    }
    catch {
        return $false
    }
}

function Import-VsDevEnvironment {
    $vsDevCmd = Get-VsDevCmdPath
    # Only the trusted VS installation path enters cmd.exe. Build arguments are
    # passed directly to CMake so paths with spaces remain individual arguments.
    $environment = cmd.exe /d /c "`"$vsDevCmd`" -no_logo -arch=x64 -host_arch=x64 >nul && set"
    if ($LASTEXITCODE -ne 0) { throw "VS DevCmd failed with exit code $LASTEXITCODE." }
    foreach ($line in $environment) {
        if ($line -match '^([^=]+)=(.*)$') {
            [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
        }
    }
}

function Release-DllLocks {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        if (Test-ExclusiveWriteOpen -Path $Path) { return }
        $rmPids = @(Get-LockingPidsFromRestartManager -FilePath $Path)
        $modulePids = @(Get-LockingPidsFromProcessModules -ResolvedDllPath $Path)
        $lockingPids = @($rmPids + $modulePids | Sort-Object -Unique)
        if ($lockingPids.Count -gt 0) {
            Stop-PidList -Pids $lockingPids -SoftStop:$SoftStop
        }
        Start-Sleep -Milliseconds 300
    }
    if (-not (Test-ExclusiveWriteOpen -Path $Path)) {
        throw "DLL is still locked. Close previews of .gcode/.a3d/.stl/.obj files and retry: $Path"
    }
}

function Invoke-RegistrationScript {
    param([string]$Name, [string[]]$Arguments)

    $systemDir = Join-Path $env:SystemRoot "System32"
    $sysnative = Join-Path $env:SystemRoot "Sysnative"
    if (Test-Path -LiteralPath $sysnative -PathType Container) { $systemDir = $sysnative }
    $powershell = Join-Path $systemDir "WindowsPowerShell/v1.0/powershell.exe"
    & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $Name) @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Name failed with exit code $LASTEXITCODE." }
}

function Get-CurrentSessionProcess {
    param([string]$Name)

    Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object SessionId -eq $script:buildSessionId
}

function Stop-ExplorerForRestart {
    Write-Host "Restarting Explorer and preview hosts in the current Windows session."
    $explorerProcesses = @(Get-CurrentSessionProcess -Name "explorer")
    $previewProcesses = @(Get-CurrentSessionProcess -Name "prevhost")
    $thumbnailHosts = @(Get-CurrentSessionProcess -Name "dllhost" | Where-Object {
        try { $_.Modules.ModuleName -contains "ApiumSlicerExplorerPreview.dll" }
        catch { $false }
    })
    $script:explorerNeedsRestore = $true
    # Release cached preview handlers before restarting their caller.
    foreach ($process in ($previewProcesses + $thumbnailHosts + $explorerProcesses)) {
        try {
            Stop-Process -InputObject $process -Force -ErrorAction Stop
            Wait-Process -InputObject $process -Timeout 5 -ErrorAction Stop
        }
        catch {
            if (-not $process.HasExited) { throw }
        }
    }
}

function Restore-Explorer {
    if ($script:explorerNeedsRestore -and -not (Get-CurrentSessionProcess -Name "explorer")) {
        Start-Process -FilePath (Join-Path $env:SystemRoot "explorer.exe") -WindowStyle Hidden | Out-Null
    }
}

if ($RemainingArgs -and $RemainingArgs.Count -gt 0) {
    $unknown = @($RemainingArgs | Where-Object { $_ -ne "--ninja" })
    if ($unknown.Count -gt 0) { throw "Unknown argument(s): $($unknown -join ', ')" }
    if ($RemainingArgs -contains "--ninja") { $Ninja = $true }
}
if ($Ninja) { $Generator = "Ninja" }
if ($RestartExplorer -and -not $Register) {
    throw "-RestartExplorer requires -Register."
}
if ($CleanTaskBuilds) {
    if (Test-Path -LiteralPath $taskBuildRoot) {
        $buildTree = Get-Item -LiteralPath $taskBuildRoot -Force
        if (-not $buildTree.PSIsContainer -or ($buildTree.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            (Get-ChildItem -LiteralPath $buildTree.FullName -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1)) {
            throw "Expected a local build directory without links: $taskBuildRoot"
        }
        Write-Host "Removing $($buildTree.FullName)"
        Remove-Item -LiteralPath $buildTree.FullName -Recurse -Force
    }
    return
}

$platform = "x64"
if ($Architecture) {
    if ($Generator -ne "VisualStudio") { throw "-Architecture requires the Visual Studio generator." }
    if ($Architecture -eq "Native" -or $Register) {
        $nativeArchitecture = Get-NativeArchitecture
        if ($Architecture -eq "Native") { $Architecture = $nativeArchitecture }
        if ($Register -and $Architecture -ne $nativeArchitecture) {
            throw "Installation requires a native $nativeArchitecture build."
        }
    }
    $Architecture = $Architecture.ToLowerInvariant()
    if ($Architecture -eq "arm64") { $platform = "ARM64" }
    if ([string]::IsNullOrWhiteSpace($BuildDir)) { $BuildDir = Join-Path $taskBuildRoot $Architecture }
}
if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    $BuildDir = if ($Generator -eq "Ninja") { "build-ninja" } else { "build" }
}
if (-not [IO.Path]::IsPathRooted($BuildDir)) { $BuildDir = Join-Path $repoRoot $BuildDir }
$BuildDir = [IO.Path]::GetFullPath($BuildDir)
$dllPath = if ($Generator -eq "Ninja") {
    Join-Path $BuildDir "ApiumSlicerExplorerPreview.dll"
} else {
    Join-Path $BuildDir "$Config/ApiumSlicerExplorerPreview.dll"
}

try {
    # Release the old binary before deleting it or linking a replacement.
    if ($Register -or $StopProcesses) { Release-DllLocks -Path $dllPath }
    if ($Clean -and (Test-Path -LiteralPath $BuildDir)) {
        $workspacePrefix = $repoRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if (-not $BuildDir.StartsWith($workspacePrefix, [StringComparison]::OrdinalIgnoreCase) -or
            -not (Test-Path -LiteralPath (Join-Path $BuildDir "CMakeCache.txt") -PathType Leaf)) {
            throw "Refusing to clean a directory that is not a CMake build directory inside the repository: $BuildDir"
        }
        Write-Host "Cleaning build directory: $BuildDir"
        Remove-Item -LiteralPath $BuildDir -Recurse -Force
    }

    Write-Host "Configuring ($Generator): $BuildDir"
    if ($Generator -eq "VisualStudio") {
        $cmakeArgs = @("-S", $repoRoot, "-B", $BuildDir, "-G", "Visual Studio 17 2022", "-A", $platform)
        if ($Architecture -and -not (Test-Path -LiteralPath (Join-Path $BuildDir "CMakeCache.txt"))) {
            $vsPath = Find-Vs2022Path -Components $msvcComponents[$Architecture]
            if (-not $vsPath) { throw "Visual Studio 2022 C++ tools for $Architecture are missing. Run task setup." }
            $cmakeArgs += "-DCMAKE_GENERATOR_INSTANCE=$vsPath"
        }
        cmake @cmakeArgs
    } else {
        if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) { Import-VsDevEnvironment }
        cmake -S $repoRoot -B $BuildDir -G Ninja "-DCMAKE_BUILD_TYPE=$Config"
    }
    if ($LASTEXITCODE -ne 0) { throw "CMake configure failed with exit code $LASTEXITCODE." }

    Write-Host "Building ($Config): $BuildDir"
    cmake --build $BuildDir --config $Config
    if ($LASTEXITCODE -ne 0) { throw "CMake build failed with exit code $LASTEXITCODE." }

    if ($Register) {
        $resolvedDll = (Resolve-Path -LiteralPath $dllPath).Path
        Invoke-RegistrationScript -Name "register.ps1" -Arguments @("-DllPath", $resolvedDll)
        Write-Host "Development registration completed."
        if ($RestartExplorer) { Stop-ExplorerForRestart }
    }
} finally {
    Restore-Explorer
}
