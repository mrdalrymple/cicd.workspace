# CI/CD development workspace

This repository describes the development workspace. The tool and lab projects
are separate Git repositories, cloned into this directory by the initializer;
they are not submodules and their files are not tracked here.

## Set up

Install Git and PowerShell, clone this workspace repository, then run:

```powershell
.\ws.ps1 init
```

The `init` action reads `workspace.json` and clones missing repositories into
their listed paths. It verifies the `origin` of existing checkouts and adds
`origin` when an existing checkout has none. It does not fetch, pull, reset, or
overwrite existing files. If a target directory contains files but is not the
expected Git checkout, the command stops and explains the conflict.

Run `.\ws.ps1 status` at any time to see each repository's branch, whether it has local changes, and how far it is ahead of or behind its upstream (as of the last fetch).

All listed repositories must be accessible to you. Configure Git credentials
before setup if any repository is private.

## Day-to-day

```powershell
.\ws.ps1 sync   # fast-forward each repository's current branch
.\ws.ps1 push   # push each repository's current branch
```

`sync` only fast-forwards: a branch that has diverged, or local changes that
would be overwritten, are reported as failures and left alone. Branches with no
upstream are skipped. `push` publishes a branch that has no upstream yet to
`origin` and tracks it. Both skip missing checkouts and detached HEADs, carry on
past a failing repository, and exit non-zero if any failed. They cover the
repositories in `workspace.json` and this workspace repository itself. `status`
lists it too.

## Repositories

- `tool/` — the CI/CD tool under development
- `lab/control/` — control-repo configuration for the lab
- `lab/project-app/` and `lab/project-app-b/` — sample target repositories

Each checkout has its own Git history and can be branched, committed, and
pushed independently. The root `.gitignore` keeps those checkouts out of this
workspace repository.

To change the repositories or their local paths, edit `workspace.json`.

## Test the setup script

`ws.ps1` has tests that use throwaway local repositories and need no network or extra modules:

```powershell
pwsh -NoProfile -File .\tests\ws.tests.ps1
```
