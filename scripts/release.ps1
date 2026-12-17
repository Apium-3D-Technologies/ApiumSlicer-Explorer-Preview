# Validate the native build before creating and pushing a stable release.
$ErrorActionPreference = 'Stop'

function Invoke-ReleaseGit {
    $output = & git @args
    if ($LASTEXITCODE -ne 0) { throw "git $($args[0]) failed with exit code $LASTEXITCODE." }
    return $output
}

function Assert-CleanCheckout {
    if (Invoke-ReleaseGit status --porcelain --untracked-files=all --ignore-submodules=none) {
        throw 'Commit or stash all Git changes before running the release task.'
    }
}

function Publish-PreviewRelease {
    Assert-CleanCheckout
    $branch = Invoke-ReleaseGit symbolic-ref HEAD
    $head = Invoke-ReleaseGit rev-parse HEAD
    $pushUrls = Invoke-ReleaseGit remote get-url --push --all origin
    $versionPath = (Resolve-Path -LiteralPath 'version.inc').Path
    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $original = $encoding.GetString([IO.File]::ReadAllBytes($versionPath))
    $stableVersion = '(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}'
    $versionPattern = '(?m)^[ \t]*set\([ \t]*ASXP_VERSION[ \t]+"(' + $stableVersion + ')"[ \t]*\)'
    $definitions = [regex]::Matches($original, $versionPattern)
    if ($definitions.Count -ne 1) { throw 'Expected one stable ASXP_VERSION in version.inc.' }
    $current = $definitions[0].Groups[1]

    $buildDir = 'build-task/release'
    & "$PSScriptRoot/build.ps1" -Architecture Native -BuildDir $buildDir -Config MinSizeRel
    & ctest --test-dir $buildDir -C MinSizeRel --output-on-failure --no-tests=error
    if ($LASTEXITCODE -ne 0) { throw 'Release tests failed.' }

    $inputVersion = Read-Host "New release version (current v$($current.Value))"
    if ([string]::IsNullOrWhiteSpace($inputVersion)) { throw 'Release cancelled.' }
    if ($inputVersion.Trim() -cnotmatch ('^v?(' + $stableVersion + ')$')) {
        throw 'Enter a stable release version in the form X.Y.Z or vX.Y.Z.'
    }
    $version = $Matches[1]
    if ([version]$version -le [version]$current.Value) {
        throw "The new release version must be newer than v$($current.Value)."
    }

    $tag = "v$version"
    $tagRef = "refs/tags/$tag"
    if (Invoke-ReleaseGit tag --list $tag) { throw "Tag $tag already exists locally." }
    foreach ($url in $pushUrls) {
        & git ls-remote --exit-code --refs --tags $url $tagRef | Out-Null
        if ($LASTEXITCODE -eq 0) { throw "Tag $tag already exists on an origin push destination." }
        if ($LASTEXITCODE -ne 2) { throw 'Could not check release tags on an origin push destination.' }
    }

    Assert-CleanCheckout
    if ((Invoke-ReleaseGit symbolic-ref HEAD) -cne $branch -or (Invoke-ReleaseGit rev-parse HEAD) -cne $head) {
        throw 'The checkout changed after validation. Run the release task again.'
    }

    $subject = "chore: Bump version to $tag"
    $updated = $original.Remove($current.Index, $current.Length).Insert($current.Index, $version)
    try {
        [IO.File]::WriteAllText($versionPath, $updated, $encoding)
        Invoke-ReleaseGit commit --only -m $subject -- version.inc
    } finally {
        # Restore only our own edit if the commit failed or was cancelled.
        if ((Invoke-ReleaseGit rev-parse HEAD) -ceq $head -and
            $encoding.GetString([IO.File]::ReadAllBytes($versionPath)) -ceq $updated) {
            [IO.File]::WriteAllText($versionPath, $original, $encoding)
        }
    }

    $commit = Invoke-ReleaseGit rev-parse HEAD
    try {
        Invoke-ReleaseGit tag -a $tag -m $subject $commit
        Invoke-ReleaseGit push --atomic --no-follow-tags origin "${commit}:$branch" "${tagRef}:$tagRef"
    } catch {
        throw "$_ Release commit $commit is saved locally. Check $tag and the origin destinations before retrying the push."
    }
    Write-Host "Pushed $tag and $($branch.Substring('refs/heads/'.Length)) to origin."
}

Push-Location -LiteralPath (Join-Path $PSScriptRoot '..')
try {
    Publish-PreviewRelease
} catch {
    [Console]::Error.WriteLine("Release stopped. $($_.Exception.Message)")
    exit 1
} finally {
    Pop-Location
}
