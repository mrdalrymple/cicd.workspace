# Tests for ws.ps1. Run with:  pwsh -NoProfile -File .\tests\ws.tests.ps1
#
# The script is exercised as a child process against throwaway local bare
# repositories, so no network or credentials are needed. This file has no
# module dependencies; it exits non-zero if any check fails.

$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$wsScript = Join-Path $repositoryRoot 'ws.ps1'
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("ws-tests-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null

$script:failures = @()
$script:passes = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        $script:passes++
    }
    else {
        $script:failures += $Message
        Write-Host "  FAIL: $Message" -ForegroundColor Red
    }
}

function Invoke-Ws {
    # Runs ws.ps1 in a child process and returns its exit code and combined output.
    param([string[]]$Arguments)
    $output = & pwsh -NoProfile -File $wsScript @Arguments 2>&1 | Out-String
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
}

function Invoke-Git {
    param([string]$Directory, [string[]]$Arguments)
    $prefix = if ($Directory) { @('-C', $Directory) } else { @() }
    & git @prefix @Arguments 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed in '$Directory'"
    }
}

function New-Remote {
    # A bare repository with one commit on main; returns its path.
    param([string]$Name)
    $remote = Join-Path $scratch "$Name.git"
    $seed = Join-Path $scratch "$Name-seed"
    Invoke-Git '' @('init', '-q', '--bare', '-b', 'main', $remote)
    Invoke-Git '' @('init', '-q', '-b', 'main', $seed)
    Invoke-Git $seed @('-c', 'user.name=Test', '-c', 'user.email=test@example.com',
        'commit', '-q', '--allow-empty', '-m', 'initial')
    Invoke-Git $seed @('push', '-q', $remote, 'main')
    return ($remote -replace '\\', '/')
}

function New-Workspace {
    # Creates a workspace root with a manifest listing the given repositories.
    param([string]$Name, [object[]]$Repositories)
    $root = Join-Path $scratch $Name
    New-Item -ItemType Directory -Path $root | Out-Null
    @{ repositories = $Repositories } | ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath (Join-Path $root 'workspace.json')
    return $root
}

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    Write-Host $Name
    try {
        & $Body
    }
    catch {
        $script:failures += "${Name}: $($_.Exception.Message)"
        Write-Host "  ERROR: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# Load Normalize-Remote without running the script's action switch.
$ast = [System.Management.Automation.Language.Parser]::ParseFile($wsScript, [ref]$null, [ref]$null)
$normalizeAst = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq 'Normalize-Remote'
    }, $true)
. ([scriptblock]::Create($normalizeAst.Extent.Text))

try {
    Test-Case 'Normalize-Remote treats equivalent remotes as equal' {
        $expected = 'github.com/foo/bar'
        foreach ($url in @(
                'https://github.com/foo/bar',
                'https://github.com/Foo/Bar.git',
                'https://github.com/foo/bar/',
                'https://user@github.com/foo/bar.git',
                'git@github.com:foo/bar.git',
                'ssh://git@github.com/foo/bar',
                'ssh://git@github.com:22/foo/bar.git')) {
            Assert-True ((Normalize-Remote $url) -eq $expected) "$url should normalize to $expected, got $(Normalize-Remote $url)"
        }
    }

    Test-Case 'Normalize-Remote keeps different remotes apart' {
        Assert-True ((Normalize-Remote 'https://github.com/foo/bar') -ne (Normalize-Remote 'https://github.com/foo/baz')) 'different repositories must differ'
        Assert-True ((Normalize-Remote 'https://github.com/foo/bar') -ne (Normalize-Remote 'https://gitlab.com/foo/bar')) 'different hosts must differ'
    }

    Test-Case 'Normalize-Remote leaves local paths usable' {
        Assert-True ((Normalize-Remote 'C:/data/remote.git') -eq 'c:/data/remote') 'a Windows path must not be parsed as host:path'
    }

    $remote = New-Remote 'shared'

    Test-Case 'init clones missing repositories, including nested paths' {
        $root = New-Workspace 'clone' @(
            @{ name = 'A'; path = 'a'; url = $remote },
            @{ name = 'B'; path = 'group/b'; url = $remote })
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -eq 0) "init should succeed: $($result.Output)"
        Assert-True (Test-Path (Join-Path $root 'a/.git')) 'a should be cloned'
        Assert-True (Test-Path (Join-Path $root 'group/b/.git')) 'group/b should be cloned'
    }

    Test-Case 'init is idempotent and leaves working trees alone' {
        $root = New-Workspace 'idempotent' @(@{ name = 'A'; path = 'a'; url = $remote })
        [void](Invoke-Ws @('init', $root))
        $marker = Join-Path $root 'a/local.txt'
        'keep me' | Set-Content $marker
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -eq 0) "second init should succeed: $($result.Output)"
        Assert-True (Test-Path $marker) 'an untracked file must survive a second init'
    }

    Test-Case 'init clones into an empty directory inside the workspace repository' {
        $root = New-Workspace 'empty' @(@{ name = 'A'; path = 'lab/a'; url = $remote })
        # The workspace itself is a Git repository, as in real use.
        Invoke-Git '' @('init', '-q', $root)
        New-Item -ItemType Directory -Path (Join-Path $root 'lab/a') -Force | Out-Null
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -eq 0) "an empty target directory should be cloned into: $($result.Output)"
        Assert-True (Test-Path (Join-Path $root 'lab/a/.git')) 'the empty directory should now be a clone'
    }

    Test-Case 'init refuses a directory with files that is not a checkout' {
        $root = New-Workspace 'occupied' @(@{ name = 'A'; path = 'a'; url = $remote })
        New-Item -ItemType Directory -Path (Join-Path $root 'a') | Out-Null
        'x' | Set-Content (Join-Path $root 'a/file.txt')
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -ne 0) 'init must fail for an occupied non-checkout directory'
        Assert-True (Test-Path (Join-Path $root 'a/file.txt')) 'the existing file must not be touched'
    }

    Test-Case 'init rejects a checkout whose origin differs' {
        $root = New-Workspace 'mismatch' @(@{ name = 'A'; path = 'a'; url = $remote })
        [void](Invoke-Ws @('init', $root))
        Invoke-Git (Join-Path $root 'a') @('remote', 'set-url', 'origin', 'https://example.com/other/repo')
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -ne 0) 'a different origin must fail'
        Assert-True ($result.Output -match 'does not match') "the error should explain the mismatch: $($result.Output)"
    }

    Test-Case 'init adds a missing origin to an existing checkout' {
        $root = New-Workspace 'noorigin' @(@{ name = 'A'; path = 'a'; url = $remote })
        New-Item -ItemType Directory -Path (Join-Path $root 'a') | Out-Null
        Invoke-Git (Join-Path $root 'a') @('init', '-q')
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -eq 0) "init should add the origin: $($result.Output)"
        $origin = & git -C (Join-Path $root 'a') remote get-url origin
        Assert-True ($origin -eq $remote) "origin should be $remote, got $origin"
    }

    Test-Case 'init rejects paths outside the workspace' {
        $root = New-Workspace 'escape' @(@{ name = 'A'; path = '../outside'; url = $remote })
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -ne 0) 'a path outside the workspace must fail'
        Assert-True (-not (Test-Path (Join-Path $scratch 'outside'))) 'nothing may be cloned outside the workspace'
    }

    Test-Case 'init validates manifest entries' {
        $root = New-Workspace 'invalid' @(@{ name = 'A'; path = 'a' })
        $result = Invoke-Ws @('init', $root)
        Assert-True ($result.ExitCode -ne 0) 'an entry without a url must fail'
        $empty = Join-Path $scratch 'nomanifest'
        New-Item -ItemType Directory -Path $empty | Out-Null
        Assert-True ((Invoke-Ws @('init', $empty)).ExitCode -ne 0) 'a missing manifest must fail'
    }

    Test-Case 'status reports missing, clean, dirty, and ahead repositories' {
        $root = New-Workspace 'status' @(
            @{ name = 'A'; path = 'a'; url = $remote },
            @{ name = 'B'; path = 'b'; url = $remote })
        $before = Invoke-Ws @('status', $root)
        Assert-True ($before.ExitCode -eq 0) "status should succeed: $($before.Output)"
        Assert-True ($before.Output -match 'missing') 'uncloned repositories should be reported as missing'

        [void](Invoke-Ws @('init', $root))
        $clean = Invoke-Ws @('status', $root)
        Assert-True ($clean.Output -match 'main\s+clean\s+ahead 0, behind 0') "clean output was: $($clean.Output)"

        'change' | Set-Content (Join-Path $root 'a/new.txt')
        Invoke-Git (Join-Path $root 'b') @('-c', 'user.name=Test', '-c', 'user.email=test@example.com',
            'commit', '-q', '--allow-empty', '-m', 'local only')
        $changed = Invoke-Ws @('status', $root)
        Assert-True ($changed.Output -match '1 changed') "dirty output was: $($changed.Output)"
        Assert-True ($changed.Output -match 'ahead 1, behind 0') "ahead output was: $($changed.Output)"
    }

    $identity = @('-c', 'user.name=Test', '-c', 'user.email=test@example.com')

    Test-Case 'push sends current branches, including new ones' {
        $remoteA = New-Remote 'push-a'
        $remoteB = New-Remote 'push-b'
        $root = New-Workspace 'push' @(
            @{ name = 'A'; path = 'a'; url = $remoteA },
            @{ name = 'B'; path = 'b'; url = $remoteB },
            @{ name = 'C'; path = 'c'; url = $remoteA })
        [void](Invoke-Ws @('init', $root))
        Remove-Item -LiteralPath (Join-Path $root 'c') -Recurse -Force
        $a = Join-Path $root 'a'
        $b = Join-Path $root 'b'
        Invoke-Git $a ($identity + @('commit', '-q', '--allow-empty', '-m', 'on main'))
        Invoke-Git $b @('switch', '-q', '-c', 'feature')
        Invoke-Git $b ($identity + @('commit', '-q', '--allow-empty', '-m', 'on feature'))

        $result = Invoke-Ws @('push', $root)
        Assert-True ($result.ExitCode -eq 0) "push should succeed: $($result.Output)"
        Assert-True ((& git -C $remoteA log -1 --format=%s main) -eq 'on main') 'main should be pushed'
        Assert-True ((& git -C $remoteB log -1 --format=%s feature) -eq 'on feature') 'a new branch should be pushed'
        Assert-True ((& git -C $b rev-parse --abbrev-ref 'feature@{upstream}') -eq 'origin/feature') 'the new branch should track origin'
        Assert-True ($result.Output -match 'Skipped: missing') "missing checkouts should be reported: $($result.Output)"
    }

    Test-Case 'status, sync, and push include the workspace repository itself' {
        $rootRemote = New-Remote 'self-root'
        $remoteA = New-Remote 'self-a'
        $root = New-Workspace 'self' @(@{ name = 'A'; path = 'a'; url = $remoteA })
        [void](Invoke-Ws @('init', $root))
        Invoke-Git $root @('init', '-q', '-b', 'main')
        Invoke-Git $root @('remote', 'add', 'origin', $rootRemote)
        Invoke-Git $root @('fetch', '-q', 'origin')
        Invoke-Git $root @('reset', '-q', '--soft', 'origin/main')
        Invoke-Git $root @('branch', '-q', '--set-upstream-to=origin/main')
        Invoke-Git $root ($identity + @('commit', '-q', '--allow-empty', '-m', 'workspace change'))

        $status = Invoke-Ws @('status', $root)
        Assert-True ($status.Output -match '(?m)^\.\s+main.*ahead 1') "status should list the workspace repo: $($status.Output)"
        $result = Invoke-Ws @('push', $root)
        Assert-True ($result.ExitCode -eq 0) "push should succeed: $($result.Output)"
        Assert-True ((& git -C $rootRemote log -1 --format=%s main) -eq 'workspace change') 'the workspace repo should be pushed'

        $other = Join-Path $scratch 'self-other'
        Invoke-Git '' @('clone', '-q', $rootRemote, $other)
        Invoke-Git $other ($identity + @('commit', '-q', '--allow-empty', '-m', 'from elsewhere'))
        Invoke-Git $other @('push', '-q', 'origin', 'main')
        $sync = Invoke-Ws @('sync', $root)
        Assert-True ($sync.ExitCode -eq 0) "sync should succeed: $($sync.Output)"
        Assert-True ((& git -C $root log -1 --format=%s) -eq 'from elsewhere') 'the workspace repo should be synced'
    }

    Test-Case 'a workspace root that is not a checkout is skipped quietly' {
        $remoteA = New-Remote 'noroot-a'
        $root = New-Workspace 'noroot' @(@{ name = 'A'; path = 'a'; url = $remoteA })
        [void](Invoke-Ws @('init', $root))
        $result = Invoke-Ws @('status', $root)
        Assert-True ($result.ExitCode -eq 0 -and $result.Output -notmatch 'missing') "status output was: $($result.Output)"
    }

    Test-Case 'sync fast-forwards, and a diverged repository does not stop the rest' {
        $remoteA = New-Remote 'sync-a'
        $remoteB = New-Remote 'sync-b'
        $root = New-Workspace 'sync' @(
            @{ name = 'A'; path = 'a'; url = $remoteA },
            @{ name = 'B'; path = 'b'; url = $remoteB })
        [void](Invoke-Ws @('init', $root))
        foreach ($name in 'sync-a', 'sync-b') {
            $seed = Join-Path $scratch "$name-seed"
            Invoke-Git $seed ($identity + @('commit', '-q', '--allow-empty', '-m', 'from elsewhere'))
            Invoke-Git $seed @('push', '-q', (Join-Path $scratch "$name.git"), 'main')
        }
        $a = Join-Path $root 'a'
        $b = Join-Path $root 'b'
        Invoke-Git $a ($identity + @('commit', '-q', '--allow-empty', '-m', 'local only'))

        $result = Invoke-Ws @('sync', $root)
        Assert-True ($result.ExitCode -ne 0 -and $result.Output -match 'Failed: a') "divergence should fail: $($result.Output)"
        Assert-True ((& git -C $a log -1 --format=%s) -eq 'local only') 'a diverged branch must be left alone'
        Assert-True ((& git -C $b log -1 --format=%s) -eq 'from elsewhere') 'the other repository should still sync'
    }

    Test-Case 'sync skips detached HEAD and branches with no upstream' {
        $root = New-Workspace 'skips' @(
            @{ name = 'A'; path = 'a'; url = $remote },
            @{ name = 'B'; path = 'b'; url = $remote })
        [void](Invoke-Ws @('init', $root))
        Invoke-Git (Join-Path $root 'a') @('switch', '-q', '--detach')
        Invoke-Git (Join-Path $root 'b') @('switch', '-q', '-c', 'unpublished')

        $sync = Invoke-Ws @('sync', $root)
        Assert-True ($sync.ExitCode -eq 0) "skips are not failures: $($sync.Output)"
        Assert-True ($sync.Output -match 'detached HEAD') "sync output was: $($sync.Output)"
        Assert-True ($sync.Output -match 'unpublished has no upstream') "sync output was: $($sync.Output)"
    }

    Test-Case 'unknown or missing actions fail with guidance' {
        $unknown = Invoke-Ws @('frobnicate')
        Assert-True ($unknown.ExitCode -eq 2 -and $unknown.Output -match "unknown command 'frobnicate'" -and $unknown.Output -match '--help') "unknown action output was: $($unknown.Output)"
        foreach ($help in @(@(), @('--help'), @('-h'), @('help'))) {
            $shown = Invoke-Ws $help
            Assert-True ($shown.ExitCode -eq 0 -and $shown.Output -match 'USAGE' -and $shown.Output -match 'COMMANDS') "help output for '$help' was: $($shown.Output)"
        }
    }
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($script:failures.Count -gt 0) {
    Write-Host "$($script:failures.Count) failure(s), $($script:passes) passed:" -ForegroundColor Red
    $script:failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
Write-Host "All $($script:passes) checks passed." -ForegroundColor Green
