# Threat model: docker-node-minimal
<!-- threat-model-format: 1 -->

## System

Builds Node.js from the official source tarball as a fully static binary and
publishes it as a `FROM scratch` image to Docker Hub (`chorrell/node-minimal`)
and GHCR (`ghcr.io/chorrell/node-minimal`). Everything runs in GitHub Actions
in a public repository. A daily scheduled workflow picks the versions and tags,
compiles them, attests the binary and the image indexes, and pushes them.
Consumers pull the images by tag (`latest`, `lts`, `current`, `<major>`,
`<codename>`, `<version>`). The tests (`test/`), the pre-commit tooling, and the
docs do not ship.

## Principals

- P1 Fork pull request author: anyone with a GitHub account. Controls: the
  content of a PR (scripts, Dockerfile, workflow files, tests) and its branch
  name and title. Trusted for: nothing; their PR runs only `pull_request`
  workflows with a read-only token and no secrets.
- P2 Upstream data sources: nodejs.org (`dist/index.json`, release tarballs,
  `SHASUMS256.txt.asc`), `raw.githubusercontent.com/nodejs/Release`
  (`schedule.json`), `github.com/nodejs/node` (README with release key
  fingerprints), the OpenPGP keyservers, and the Docker Hub tag API. Controls:
  release versions, LTS codenames, EOL dates, tarball bytes, and tag-existence
  answers. Trusted for: release metadata; tarball contents only once the
  signature and checksum check passes.
- P3 Third-party GitHub Actions and reusable workflows: actions pinned by commit
  SHA (`actions/*`, `docker/*`, `hendrikmuhs/ccache-action`) and the owner's
  reusable workflows `chorrell/workflows@v1` (pinned by tag). Controls: code that
  runs in jobs, some of which hold registry credentials and `id-token: write`.
  Trusted for: what the job grants them.
- P4 Dependabot: opens the monthly "tooling" PR that `dependabot-automerge.yml`
  merges when every update is minor or patch. Controls: the pinned versions of
  actions and pre-commit hooks.
- P5 Repository owner / code owner: merges to `main`, triggers
  `workflow_dispatch` with a `node_version` input, holds the
  `DOCKERHUB_USERNAME`/`DOCKERHUB_TOKEN` secrets. Trusted for: everything.

## Assets

- A1 The published images and their tags on Docker Hub and GHCR: whoever can
  push or retag them runs code in every consumer that pulls them.
- A2 Registry credentials: `DOCKERHUB_TOKEN` and the `packages: write`
  `GITHUB_TOKEN` in the publish jobs.
- A3 Attestation identity: the `id-token: write` OIDC token that signs GitHub
  artifact attestations as this repository and workflow.
- A4 Build caches shared with the publish workflow: ccache (keyed by
  os/platform/major) and the Buildx `type=gha` cache (scoped by major/platform).
- A5 Tag correctness: `latest`, `lts`, `current`, `<major>` and `<codename>`
  point at the release consumers expect, not an older, skipped or EOL build.
- A6 Repository contents on `main` (write access via the automerge job).

## Wanted

- W1 Untrusted code or bytes reach the published binary or image: a tarball
  that is not signed by a Node.js release key, a poisoned ccache or Buildx cache
  read by the publish workflow, or build-context files other than `node`.
  Where: S1, S3, S4. Why: A1 is the product. Source: README "Verifying the
  Image" (attested builds) and the signature check in `build.sh`.
- W2 A principal below P5 obtains or uses A2 or A3: secrets or a write/OIDC
  token reachable from a `pull_request` run, script injection from event data
  into `run:` steps, or a third-party action with more permissions than it
  needs. Where: S3, S4, S5. Source: AGENTS.md "Workflow Security" (zizmor
  must pass); c8eb27e fixed excessive permissions.
- W3 Data from P2 changes which tags are pushed or which version they point
  at, beyond publishing a genuine release: a codename, version or EOL value
  that makes the publish job overwrite `latest`/`lts`/another tag, or inject
  arguments into `imagetools create`. Where: S2, S4. Source: README "Tags"
  (what each tag means to consumers); #353.
- W4 A PR from someone other than Dependabot, or a major-version tooling
  update, is merged by `dependabot-automerge.yml`. Where: S5. Source:
  `.github/dependabot.yml` (automerge only for minor and patch updates).
- W5 A `workflow_dispatch` input or PR-controlled string reaches a shell
  command unquoted or unvalidated. Where: S2, S4. Source: c8eb27e fixed
  template injection; AGENTS.md "Workflow Security" (zizmor).

## Not wanted

<!-- Empty in the first version: add entries for report classes the owner
has closed as not actionable, with the reason and source. -->

## Validation

- V1 A finding names the principal (P1-P4), the input they control, the
  workflow, job and step it flows through, and what it changes in A1-A6.
- V2 A finding that depends on GitHub Actions platform behaviour (cache scope
  between refs, token permissions for fork PRs, secret availability) names the
  documented behaviour it relies on; otherwise it is needs-validation.
- V3 Script findings can be checked offline with
  `bats test/get-build-targets.bats` and fixtures in `test/fixtures/`
  (`NODE_INDEX_URL`, `NODE_SCHEDULE_URL`, `TODAY` accept `file://` URLs).
  Image findings can be checked with `test/image.bats` and a published image.
- V4 Workflow findings can be checked with `zizmor .github/workflows/`.

## Surfaces

### S1 Source download and verification

- paths: `build.sh`
- reached by: P2, P5
- input: `NODE_VERSION` (from S2 or the dispatch input), the nodejs/node README,
  keyserver responses, the tarball and `SHASUMS256.txt.asc` from nodejs.org.
- invariants:
  - I1 The tarball is extracted and compiled only after `SHASUMS256.txt.asc`
    carries a good signature (`VALIDSIG`) whose primary key is one of the
    README's release-key fingerprints, checked in a `GNUPGHOME` that holds only
    those keys, and the tarball's line passes `sha256sum -c`. The exit status
    of `gpg --decrypt` alone does not count: it is 0 for an unsigned message.
    Enforced: `build.sh` `SIGNER` check and `sha256sum -c`.
  - I2 Release keys are imported by the fingerprints listed in the
    nodejs/node README (fetched over HTTPS), not by name or email. Enforced:
    `build.sh` `NODE_KEYS`.
  - I3 The build uses `--fully-static --without-npm`; no
    other code is added to the source tree. Enforced: `build.sh` `configure`.
- sinks: `tar -Jxf`, `./configure`, `make` (run code from the tarball),
  `rm -rf node-src`.

### S2 Build target and tag resolution

- paths: `get-build-targets.sh`, `test/**`
- reached by: P2, P5
- input: `dist/index.json` (versions, `lts` codenames), `schedule.json` (EOL
  dates), Docker Hub tag API status codes, `-n VERSION`.
- invariants:
  - I4 A version given with `-n` must match `^[0-9]+\.[0-9]+\.[0-9]+$`.
    Enforced: `get-build-targets.sh` `VERSION` check after `getopts`.
  - I5 Only versions matching `^[0-9]+\.[0-9]+\.[0-9]+$` and not in
    `SKIP_VERSIONS` become targets. Enforced: `get-build-targets.sh`
    `TARGETS_FILTER` step 1.
  - I6 Values reach `jq` through `--arg`/`--argjson`, never by string
    interpolation into the filter. Enforced: `get-build-targets.sh` `jq -c`
    call.
  - I16 An LTS codename becomes a tag only if it is one plain word
    (`^[A-Za-z]+$`) that does not lowercase to `latest`, `lts` or `current`;
    any other value stops the run. Enforced: `get-build-targets.sh`
    `TARGETS_FILTER` step 1.
  - I17 Docker Hub's `Retry-After` header is used only as a plain number of
    seconds, capped at 300; no response value is evaluated by the shell.
    Enforced: `get-build-targets.sh` `check_tag_with_retry`.
  - I20 Only a 404 response from Docker Hub makes a version count as not
    published. If other errors continue after the retries, the run stops.
    Enforced: `get-build-targets.sh` `check_tag_with_retry`.
- sinks: the `TARGETS` JSON written to `$GITHUB_OUTPUT`, which becomes the
  build matrix and the tag list in S4; bash arithmetic and `sleep` in
  `check_tag_with_retry`.

### S3 Pull request CI

- paths: `.github/workflows/dockerimage.yml`, `.github/workflows/tests.yml`,
  `.github/workflows/linting.yml`, `.github/workflows/pre-commit.yml`,
  `.github/workflows/zizmor.yml`, `Dockerfile`, `test/**`, `example/**`
- reached by: P1, P3
- input: all files of the PR, including the scripts it runs and the workflow
  files themselves.
- invariants:
  - I7 Every workflow sets top-level `permissions: contents: read`, and PR
    workflows use `pull_request` (not `pull_request_target`). Enforced: each
    file's `permissions:` and `on:` blocks.
  - I8 `actions/checkout` runs with `persist-credentials: false`. Enforced:
    every `actions/checkout` step.
  - I9 Third-party actions are pinned by full commit SHA; only
    `chorrell/*` reusable workflows may use a tag. Enforced:
    `.github/zizmor.yml` `unpinned-uses` and the zizmor workflow.
- sinks: writes to the ccache and Buildx `type=gha` caches (A4), `docker run`
  of the built image, and `npm ci` in the build of `example/`, which runs code
  from the npm registry in a container (`test/integration.bats`).

### S4 Publish pipeline

- paths: `.github/workflows/update-current-image.yml`, `Dockerfile`,
  `build.sh`, `get-build-targets.sh`, `test/image.bats`
- reached by: P2, P3, P5
- input: the `node_version` dispatch input, `TARGETS` from S2 (versions,
  majors, tags), the caches (A4), the build context.
- invariants:
  - I10 The dispatch input reaches the shell through an environment variable,
    not `${{ }}` interpolation in `run:`, and is validated by I4. Enforced:
    `update-current-image.yml` `check_version` `GITHUB_EVENT_INPUTS_NODE_VERSION`.
  - I11 Registry and OIDC permissions (`packages: write`, `id-token: write`,
    `attestations: write`) are granted only to the `build` and `merge` jobs;
    `actions: write` only to `keepalive`; `issues: write` only to `alert`.
    Enforced: job-level `permissions:`.
  - I12 The image contains only the `node` binary. Enforced: `Dockerfile`
    `FROM scratch` and `COPY --link node /bin/`.
  - I13 The binary and both image indexes are attested by digest. Enforced:
    `update-current-image.yml` `actions/attest` steps.
  - I18 Every tag is checked against `^[a-z0-9][a-z0-9._-]{0,127}$` and kept
    as one list entry (never word-split) before `imagetools create -t`.
    Enforced: `update-current-image.yml` `merge` step "Validate image tags".
  - I21 The publish workflow does not run `test/integration.bats`, because that
    suite runs code from the npm registry and Docker Hub. `test/image.bats`
    runs only the image under test. Enforced: `update-current-image.yml`
    `build` step "Test Image".
  - I19 An index digest is written to `$GITHUB_ENV` only if it matches
    `^sha256:[0-9a-f]{64}$`. Enforced: `update-current-image.yml` `merge`
    manifest steps.
- sinks: `docker buildx imagetools create -t <tag>` on both registries,
  `build-push-action` with `push: true`, the attestation signing,
  `$GITHUB_ENV`.

### S5 Dependency updates and automerge

- paths: `.github/dependabot.yml`, `.github/workflows/dependabot-automerge.yml`,
  `.pre-commit-config.yaml`, `example/package-lock.json`
- reached by: P1, P3, P4
- input: Dependabot PRs; any PR also triggers the automerge workflow.
- invariants:
  - I14 Dependabot updates wait a 7-day cooldown. Enforced:
    `.github/dependabot.yml` `cooldown`.
  - I15 The automerge job has `contents: write` and `pull-requests: write`
    only at job level; the decision of which PRs it merges lives in
    `chorrell/workflows/.github/workflows/dependabot-automerge.yml@v1`, outside
    this repository. Enforced: `dependabot-automerge.yml` `permissions:`.
- sinks: merges to `main` (A6), changes to pinned action SHAs (P3).

## Global invariants

- G1 Changes reach `main` only through a squash-merged pull request with
  resolved review threads and passing `pre-commit / pre-commit`,
  `zizmor / zizmor`, `tests-gate` and `image-gate` checks; `main` cannot be
  deleted or force-pushed. No approving review is required, and repository
  admins can bypass the rules.
  Enforced: the `default-branch` ruleset, managed in `chorrell/github-settings`
  (`modules/repository/main.tf` `github_repository_ruleset.default_branch`,
  required checks from `repos.yaml`).
- G2 A `pull_request` run can restore caches of `main`, but its own caches
  are scoped to `refs/pull/<n>/merge`: runs on `main` never restore them.
  Only `push`, `schedule`, `workflow_dispatch` and the other trusted triggers
  write to `main`'s cache scope. Here that is every job of
  `update-current-image.yml`, `tests.yml` on schedule or dispatch, and
  `zizmor.yml` on push. Code that runs in those jobs (scripts, actions,
  reusable workflows) can therefore add cache entries that the publish build
  restores (A4). The ccache (`actions/cache`) and Buildx `type=gha` caches
  share this scoping: Buildx stores to the same Actions cache service with the
  runner's token, and Docker's docs state that GitHub's cache access
  restrictions still apply. Enforced: GitHub platform ("Restrictions for
  accessing a cache" in GitHub's dependency caching docs; Docker's "GitHub
  Actions cache" backend docs).
- G3 `pull_request` runs from forks get no secrets and a read-only
  `GITHUB_TOKEN`; the repository is public, so no setting can send them
  secrets or a write token. They run only after an owner approves them
  (approval for all external contributors), and no workflow uses
  `pull_request_target`, `workflow_run` or `issue_comment`. Dependabot PRs are
  treated like fork PRs: they get no Actions secrets (the repository has no
  Dependabot secrets), but a workflow can raise their token with
  `permissions:`, which `dependabot-automerge.yml` does (I15). Enforced:
  GitHub platform ("Using secrets in GitHub Actions" and "Troubleshooting
  Dependabot on GitHub Actions" docs); the read-only default token is set in
  `chorrell/github-settings` (`default_workflow_permissions`), and the
  fork approval policy in the repository's Actions settings (not managed as
  code).
