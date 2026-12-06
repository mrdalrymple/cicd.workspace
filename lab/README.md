# Lab

Sample repositories for exercising the CI/CD tool in `../tool`. Each directory is its own Git checkout, created by `.\ws.ps1 init` from the URLs in `workspace.json`.

| Directory | Role | Remote |
| --- | --- | --- |
| `control/` | Control repo: `repositories.yaml` lists the repos the tool builds | https://github.com/mrdalrymple/cicd.control |
| `project-app/` | Target repo: minimal C++17 hello-world with a `.cicd/pipeline.yaml` that builds and packages it | https://github.com/mrdalrymple/cicd.project-app |
| `project-app-b/` | Second target repo | https://github.com/mrdalrymple/cicd.project-app-b |

## How the tool uses these

The tool does not run against these checkouts directly. The dev wrappers (`tool/dev.ps1`, `tool/dev.bat`) keep a separate runtime workspace under `tool/.dev`, including its own clone of the control repo at `tool/.dev/control`.

To change lab configuration while the tool is running, edit and push from `lab/control`. The running tool fast-forwards `tool/.dev/control` from the remote when it syncs, so unpushed commits are not seen. Likewise, builds read target repos through their remotes, so push changes to `project-app` before building them.

Running a pipeline needs Docker available. Once the control repo lists a target repo, build one of its commits with `tool/dev.ps1 run <workspace> <repo-url> <full-sha>`, or from the web UI.
