<#
.SYNOPSIS
Manages the repositories listed in workspace.json.

.DESCRIPTION
Clones, inspects, syncs, and pushes every repository in the workspace
manifest. Run without arguments, or with -h or --help, for a short usage
screen.

.PARAMETER Action
The command to run:
  init    Clone missing repositories and verify existing checkouts.
  status  Show branch, local changes, and ahead/behind for each repository.
  sync    Fast-forward each repository from its upstream (pull --ff-only).
  push    Push each repository, setting the upstream on first push.
  help    Show the usage screen.

.PARAMETER WorkspaceRoot
Directory that contains workspace.json. Defaults to the script's folder.

.PARAMETER Help
Show the usage screen.

.EXAMPLE
.\ws.ps1 status
Show the state of every repository in the workspace.

.EXAMPLE
.\ws.ps1 init C:\work\cicd
Clone the repositories listed in C:\work\cicd\workspace.json.
#>
param(
    [Parameter(Position = 0)]
    [string]$Action,

    [Parameter(Position = 1)]
    [string]$WorkspaceRoot,

    [Alias('h')]
    [switch]$Help
)

$ErrorActionPreference = 'Stop'

function Show-Usage {
    $useColor = -not $env:NO_COLOR
    $heading = { param($Text) if ($useColor) { Write-Host $Text -ForegroundColor Cyan } else { Write-Host $Text } }

    & $heading 'ws - manage the repositories listed in workspace.json'
    Write-Host ''
    & $heading 'USAGE'
    Write-Host '  .\ws.ps1 <command> [workspace-root]'
    Write-Host ''
    & $heading 'COMMANDS'
    Write-Host '  init      Clone missing repositories and verify existing checkouts'
    Write-Host '  status    Show branch, local changes, and ahead/behind for each repository'
    Write-Host '  sync      Fast-forward each repository from its upstream (pull --ff-only)'
    Write-Host '  push      Push each repository (sets upstream on first push)'
    Write-Host '  help      Show this help'
    Write-Host ''
    & $heading 'ARGUMENTS'
    Write-Host '  workspace-root   Directory containing workspace.json (default: the script folder)'
    Write-Host ''
    & $heading 'OPTIONS'
    Write-Host '  -h, --help       Show this help'
    Write-Host ''
    & $heading 'EXAMPLES'
    Write-Host '  .\ws.ps1 status'
    Write-Host '  .\ws.ps1 init C:\work\cicd'
}

function Stop-WithError {
    param([string]$Message, [int]$Code = 1)

    if ($env:NO_COLOR) { Write-Host "error: $Message" }
    else { Write-Host 'error: ' -ForegroundColor Red -NoNewline; Write-Host $Message }
    exit $Code
}

if ($Help -or $Action -in @('help', '--help', '-h')) {
    Show-Usage
    exit 0
}

if (-not $Action) {
    Show-Usage
    exit 0
}

if ($Action -notin @('init', 'status', 'sync', 'push')) {
    Write-Host "error: unknown command '$Action'" -ForegroundColor Red
    Write-Host "Run '.\ws.ps1 --help' to see available commands."
    exit 2
}

function Normalize-Remote {
    param([string]$Url)

    # Reduce https://, ssh://, and scp-style (user@host:path) remotes to host/path
    # so equivalent remotes compare equal.
    $normalized = $Url.Trim()
    if ($normalized -match '^[a-z][a-z0-9+.-]*://(?:[^@/]+@)?([^/:]+)(?::\d+)?/(.+)$') {
        $normalized = "$($Matches[1])/$($Matches[2])"
    }
    elseif ($normalized -match '^(?:[^@/\\]+@)?([^/:\\]{2,}):(.+)$') {
        $normalized = "$($Matches[1])/$($Matches[2])"
    }

    $normalized = $normalized.TrimEnd('/')
    if ($normalized.EndsWith('.git', [StringComparison]::OrdinalIgnoreCase)) {
        $normalized = $normalized.Substring(0, $normalized.Length - 4)
    }

    return $normalized.ToLowerInvariant()
}

function Get-WorkspaceRepositories {
    # With -IncludeRoot the workspace repository itself comes first, but only
    # when the workspace root is its own Git checkout.
    param([string]$Root, [switch]$IncludeRoot)

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw 'Git was not found. Install Git and make sure it is on PATH.'
    }

    if (-not $Root) {
        $Root = $PSScriptRoot
    }

    $Root = [System.IO.Path]::GetFullPath($Root)
    $manifestPath = Join-Path $Root 'workspace.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Workspace manifest not found: $manifestPath"
    }

    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if (-not $manifest.repositories -or $manifest.repositories.Count -eq 0) {
        throw "No repositories are configured in $manifestPath"
    }

    $rootPrefix = $Root.TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    ) + [System.IO.Path]::DirectorySeparatorChar

    if ($IncludeRoot -and (Test-Checkout $Root)) {
        [pscustomobject]@{
            Name       = 'Workspace'
            Path       = '.'
            Url        = $null
            TargetPath = $Root
        }
    }

    foreach ($repository in $manifest.repositories) {
        if (-not $repository.name -or -not $repository.path -or -not $repository.Url) {
            throw 'Each repository entry must have name, path, and url fields.'
        }

        $targetPath = [System.IO.Path]::GetFullPath(
            (Join-Path $Root $repository.path)
        )
        if (-not $targetPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Repository path must be inside the workspace: $($repository.Path)"
        }

        [pscustomobject]@{
            Name       = $repository.name
            Path       = $repository.path
            Url        = $repository.Url
            TargetPath = $targetPath
        }
    }
}

function Test-Checkout {
    # True only when the path is the top level of its own checkout; a plain
    # directory inside the workspace would otherwise resolve to the workspace repo.
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        return $false
    }

    $repoRoot = & git -C $Path rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0) {
        return $false
    }

    $repoRoot = [System.IO.Path]::GetFullPath(($repoRoot | Out-String).Trim())
    return $repoRoot.Equals($Path, [StringComparison]::OrdinalIgnoreCase)
}

function Initialize-Workspace {
    param([string]$Root)

    foreach ($repository in Get-WorkspaceRepositories -Root $Root) {
        $targetPath = $repository.TargetPath

        Write-Host "Checking $($repository.Name) ($($repository.Path))..."

        # An empty directory has nothing to preserve, so it is cloned into below.
        # Checking it with git would wrongly resolve to the enclosing workspace repo.
        $hasContent = (Test-Path -LiteralPath $targetPath -PathType Container) -and
            (@(Get-ChildItem -LiteralPath $targetPath -Force).Count -gt 0)
        if ($hasContent) {
            $repoRoot = & git -C $targetPath rev-parse --show-toplevel 2>$null
            if ($LASTEXITCODE -eq 0) {
                $repoRoot = [System.IO.Path]::GetFullPath(($repoRoot | Out-String).Trim())
                if (-not $repoRoot.Equals($targetPath, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Path is inside a different Git checkout: $targetPath"
                }

                $origin = & git -C $targetPath remote get-url origin 2>$null
                if ($LASTEXITCODE -eq 0) {
                    if ((Normalize-Remote ($origin | Out-String)) -ne
                        (Normalize-Remote $repository.Url)) {
                        throw "The origin for '$($repository.Name)' does not match $($repository.Url)"
                    }
                }
                else {
                    & git -C $targetPath remote add origin $repository.Url
                    if ($LASTEXITCODE -ne 0) {
                        throw "Could not set origin for '$($repository.Name)'."
                    }
                    Write-Host "  Added origin: $($repository.Url)"
                }

                Write-Host '  Existing checkout verified; leaving its working tree unchanged.'
                continue
            }

            throw "Target exists but is not a Git checkout; move or preserve it before setup: $targetPath"
        }

        $parentPath = Split-Path -Parent $targetPath
        New-Item -ItemType Directory -Path $parentPath -Force | Out-Null
        & git clone -- $repository.Url $targetPath
        if ($LASTEXITCODE -ne 0) {
            throw "Clone failed for '$($repository.Name)' ($($repository.Url))."
        }
    }

    Write-Host 'Workspace setup complete.'
}

function Show-WorkspaceStatus {
    param([string]$Root)

    foreach ($repository in Get-WorkspaceRepositories -Root $Root -IncludeRoot) {
        $targetPath = $repository.TargetPath
        $label = '{0,-20}' -f $repository.Path

        if (-not (Test-Checkout $targetPath)) {
            Write-Host "$label missing (run .\ws.ps1 init)"
            continue
        }

        $branch = (& git -C $targetPath branch --show-current | Out-String).Trim()
        if (-not $branch) {
            $branch = '(detached)'
        }

        $dirty = @(& git -C $targetPath status --porcelain).Count
        $state = if ($dirty -gt 0) { "$dirty changed" } else { 'clean' }

        # Compares with the last fetched upstream; this does not contact the remote.
        $counts = & git -C $targetPath rev-list --left-right --count '@{upstream}...HEAD' 2>$null
        if ($LASTEXITCODE -eq 0) {
            $behind, $ahead = ($counts | Out-String).Trim() -split '\s+'
            $sync = "ahead $ahead, behind $behind"
        }
        else {
            $sync = 'no upstream'
        }

        Write-Host "$label $branch  $state  $sync"
    }
}

function Invoke-OnCurrentBranches {
    # Runs the action in every checkout that is on a branch. A failure in one
    # repository does not stop the others; the script exits non-zero at the end.
    param(
        [string]$Root,
        [scriptblock]$Body
    )

    $failed = @()
    foreach ($repository in Get-WorkspaceRepositories -Root $Root -IncludeRoot) {
        Write-Host "$($repository.Name) ($($repository.Path))..."

        if (-not (Test-Checkout $repository.TargetPath)) {
            Write-Host '  Skipped: missing (run .\ws.ps1 init)'
            continue
        }

        $branch = (& git -C $repository.TargetPath branch --show-current | Out-String).Trim()
        if (-not $branch) {
            Write-Host '  Skipped: detached HEAD'
            continue
        }

        if (-not (& $Body $repository.TargetPath $branch)) {
            Write-Host "  FAILED on $branch (see the Git output above)"
            $failed += $repository.Path
        }
    }

    if ($failed.Count -gt 0) {
        Write-Host "Failed: $($failed -join ', ')"
        exit 1
    }
}

function Test-Upstream {
    param([string]$Path, [string]$Branch)

    # Read from config so that a branch whose upstream was deleted still counts.
    & git -C $Path config --get "branch.$Branch.merge" | Out-Null
    return $LASTEXITCODE -eq 0
}

function Sync-Workspace {
    param([string]$Root)

    Invoke-OnCurrentBranches -Root $Root -Body {
        param($path, $branch)

        if (-not (Test-Upstream $path $branch)) {
            Write-Host "  Skipped: $branch has no upstream"
            return $true
        }

        # Fast-forward only: never merge, rebase, or stash on the user's behalf.
        & git -C $path pull --ff-only --no-rebase --no-autostash | Out-Host
        return $LASTEXITCODE -eq 0
    }
}

function Push-Workspace {
    param([string]$Root)

    Invoke-OnCurrentBranches -Root $Root -Body {
        param($path, $branch)

        if (Test-Upstream $path $branch) {
            & git -C $path push | Out-Host
        }
        else {
            & git -C $path push --set-upstream origin $branch | Out-Host
        }
        return $LASTEXITCODE -eq 0
    }
}

# Failures are reported as a one-line message instead of a PowerShell stack trace.
try {
    switch ($Action) {
        'init'   { Initialize-Workspace -Root $WorkspaceRoot }
        'status' { Show-WorkspaceStatus -Root $WorkspaceRoot }
        'sync'   { Sync-Workspace -Root $WorkspaceRoot }
        'push'   { Push-Workspace -Root $WorkspaceRoot }
    }
}
catch {
    Stop-WithError $_.Exception.Message
}
