https://github.com/mrdalrymple/cicd.project-app

The control repo registers `project-app` in `control/repositories.yaml`. The
target repo contains a minimal C++17 hello-world executable and a pipeline that
builds and packages it. Run the pipeline from the CI/CD tool with Docker
available and the project-app repository registered in the local workspace.
https://github.com/mrdalrymple/cicd.control
