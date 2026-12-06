# Lab

Sample repositories for exercising the CI/CD tool in `../tool`. Each directory is its own Git checkout, created by `.\ws.ps1 init` from the URLs in `workspace.json`.

| Directory | Role | Remote |
| --- | --- | --- |
| `control/` | Control repo: `repositories.yaml` lists the repos the tool builds | https://github.com/mrdalrymple/cicd.control |
| `project-app/` | Target repo: `greet`, a small C++17 static library built for Linux and Windows by two stages (separate Dockerfiles) in one pipeline, packaged as `mrdalrymple/greet` | https://github.com/mrdalrymple/cicd.project-app |
| `project-app-b/` | Target repo: `greeter`, a CLI built on the `greet` package for Linux and Windows (cross-repository dependency) | https://github.com/mrdalrymple/cicd.project-app-b |

## How the tool uses these

The tool does not run against these checkouts directly. The dev wrappers (`tool/dev.ps1`, `tool/dev.bat`) keep a separate runtime workspace under `tool/.dev`, including its own clone of the control repo at `tool/.dev/control`.

To change lab configuration while the tool is running, edit and push from `lab/control`. The running tool fast-forwards `tool/.dev/control` from the remote when it syncs, so unpushed commits are not seen. Likewise, builds read target repos through their remotes, so push changes to `project-app` before building them.

Running a pipeline needs Docker available. Once the control repo lists a target repo, build one of its commits with `tool/dev.ps1 run <repo-url> <full-sha>` (the wrapper sets `CICD_WORKSPACE`; outside the wrappers add `-w <workspace>`), or from the web UI.

## Mixed-OS and cross-repo status

- Both lab repos build a Linux stage and a Windows stage. Docker Desktop exposes one engine at a time, so a full run needs both a Linux and a Windows Docker context reachable; otherwise one stage fails with a platform error. The Linux stages were verified directly in Docker; the Windows images and stages have not been run.
- `project-app-b` declares `mrdalrymple/greet` as a package dependency. The tool does not resolve package dependencies yet, so its pipeline validates (`cicd validate`) but fails at inbox transfer when run.
