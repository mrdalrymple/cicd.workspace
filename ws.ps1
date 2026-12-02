param(
    [Parameter(Position = 0)]
    [string]$Action,

    [Parameter(Position = 1)]
    [string]$WorkspaceRoot
)

$ErrorActionPreference = 'Stop'

if (-not $Action) {
    throw 'Specify an action. Usage: .\ws.ps1 init [-WorkspaceRoot <path>]'
}

function Normalize-Remote {
    param([string]$Url)

    $normalized = $Url.Trim()
    if ($normalized -match '^git@github\.com:(.+)$') {
        $normalized = "https://github.com/$($Matches[1])"
    }

    $normalized = $normalized.TrimEnd('/')
    if ($normalized.EndsWith('.git', [StringComparison]::OrdinalIgnoreCase)) {
        $normalized = $normalized.Substring(0, $normalized.Length - 4)
    }

    return $normalized.ToLowerInvariant()
}

function Initialize-Workspace {
    param([string]$Root)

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

    foreach ($repository in $manifest.repositories) {
        if (-not $repository.name -or -not $repository.path -or -not $repository.url) {
            throw 'Each repository entry must have name, path, and url fields.'
        }

        $targetPath = [System.IO.Path]::GetFullPath(
            (Join-Path $Root $repository.path)
        )
        if (-not $targetPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Repository path must be inside the workspace: $($repository.path)"
        }

        Write-Host "Checking $($repository.name) ($($repository.path))..."

        $isCheckout = $false
        if (Test-Path -LiteralPath $targetPath -PathType Container) {
            $repoRoot = & git -C $targetPath rev-parse --show-toplevel 2>$null
            $isCheckout = ($LASTEXITCODE -eq 0)

            if ($isCheckout) {
                $repoRoot = [System.IO.Path]::GetFullPath(($repoRoot | Out-String).Trim())
                if (-not $repoRoot.Equals($targetPath, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Path is inside a different Git checkout: $targetPath"
                }

                $origin = & git -C $targetPath remote get-url origin 2>$null
                if ($LASTEXITCODE -eq 0) {
                    if ((Normalize-Remote ($origin | Out-String)) -ne
                        (Normalize-Remote $repository.url)) {
                        throw "The origin for '$($repository.name)' does not match $($repository.url)"
                    }
                }
                else {
                    & git -C $targetPath remote add origin $repository.url
                    if ($LASTEXITCODE -ne 0) {
                        throw "Could not set origin for '$($repository.name)'."
                    }
                    Write-Host "  Added origin: $($repository.url)"
                }

                Write-Host '  Existing checkout verified; leaving its working tree unchanged.'
                continue
            }

            if (@(Get-ChildItem -LiteralPath $targetPath -Force).Count -gt 0) {
                throw "Target exists but is not a Git checkout; move or preserve it before setup: $targetPath"
            }
        }

        $parentPath = Split-Path -Parent $targetPath
        New-Item -ItemType Directory -Path $parentPath -Force | Out-Null
        & git clone -- $repository.url $targetPath
        if ($LASTEXITCODE -ne 0) {
            throw "Clone failed for '$($repository.name)' ($($repository.url))."
        }
    }

    Write-Host "Workspace setup complete: $Root"
}

switch ($Action) {
    'init' {
        Initialize-Workspace -Root $WorkspaceRoot
    }

    default {
        throw "Unknown action '$Action'. Available actions: init."
    }
}
