# AGENTS.md - Development Guide for AI Agents

## Quick Start

This repository builds minimal Node.js Docker images. To build and test locally:

```bash
# Build Node.js binary for a specific version
./build.sh -n 20.10.0

# Copy the compiled binary into the build context (expected by the Dockerfile)
cp node-src/out/Release/node node

# Test the generated binary
docker build -t node-minimal .
docker run --rm node-minimal -e "console.log('Hello from Node.js ' + process.version)"
```

## Build Process

- **Duration:** Compilation takes 10-30 minutes on a cold cache; a warm ccache (e.g. a patch version bump) can be substantially faster

## CI/CD Workflows

### Gate jobs

- `tests-gate` (`tests.yml`) and `image-gate` (`dockerimage.yml`) are the required checks for the tests and the image builds
- Do not add a `paths` filter to the `pull_request` trigger of these workflows. A required check that does not start blocks the pull request. The `changes` job finds the changed files.
- Each gate job must `needs:` every other job in its workflow, except `alert`
- If you change the name of a gate job, change it in `chorrell/github-settings` also

### Scheduled-run failure alerts

- `update-current-image.yml` and `tests.yml` each end with an `alert` job that calls the shared [chorrell/workflows](https://github.com/chorrell/workflows) `scheduled-failure-issue` workflow
- When a scheduled run fails (any job's result is `failure`), it opens an issue titled `Scheduled run failing: <workflow name>` assigned to the repository owner, or comments on the one already open
- The next scheduled run that succeeds closes the issue; PR and `workflow_dispatch` runs never open or close it, so a manual run can't hide a real failure
- The `alert` job must `needs:` every other job in the workflow (a `check_version` failure leaves `build` and `merge` skipped, not failed), and is the only job with `issues: write`
- A workflow that fails before any job starts (e.g. invalid YAML) can't reach the `alert` job

## Code Quality

- **Workflow Security:** All workflows under `.github/` must pass a [zizmor](https://docs.zizmor.sh/) audit (`zizmor .github/workflows/`) with no unsuppressed findings before merging
- **Pre-commit hooks:** configured in `.pre-commit-config.yaml`
  - See [SETUP.md](./SETUP.md) for detailed installation instructions
  - Quick start: `prek install` then hooks run automatically on commit (requires Docker)
- **Branch Protection:** changes reach `main` only through squash-merged pull requests with resolved review threads and passing `pre-commit / pre-commit`, `zizmor / zizmor`, `tests-gate` and `image-gate` checks; no approving review is required. The `default-branch` ruleset is managed in [chorrell/github-settings](https://github.com/chorrell/github-settings)

## Testing

- Run tests: `bats test/get-build-targets.bats`
- One integration test runs against the live release index and Docker Hub
- Run image tests: `IMAGE=node-minimal bats test/image.bats`. `IMAGE` can also be a published image. This is faster than a build.
- `test/image.bats` must not use the network, because the publish workflow runs it before each push. Put tests that use the network in `test/integration.bats`.
- The Dockerfile in `README.md` must be the same as `example/Dockerfile`. A test in `test/integration.bats` compares them.
