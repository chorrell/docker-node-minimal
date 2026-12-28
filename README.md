# docker-node-minimal

[![Tests](https://github.com/chorrell/docker-node-minimal/actions/workflows/tests.yml/badge.svg)](https://github.com/chorrell/docker-node-minimal/actions/workflows/tests.yml)
[![Update Image](https://github.com/chorrell/docker-node-minimal/actions/workflows/update-current-image.yml/badge.svg)](https://github.com/chorrell/docker-node-minimal/actions/workflows/update-current-image.yml)

A minimal Docker image with just Node.js.

The image starts from `scratch` and contains only a fully static Node.js binary compiled from source with [build.sh](build.sh). There is no OS, shell, or package manager. Multi-arch manifests are published for `linux/amd64` and `linux/arm64`.

## Tags

Images are published for the latest Node.js [Current](https://nodejs.org/en/about/previous-releases) release and the latest release of every supported LTS line (Active and Maintenance LTS). A daily job checks for new releases and builds any that haven't been published yet. Every build is available from both registries with the following tags:

| Tag | Description |
| --- | ----------- |
| `24.21.0` | Exact Node.js version |
| `24` | Major version (latest release of that major) |
| `krypton` | LTS codename (latest release of that LTS line) |
| `lts` | The latest Active LTS release |
| `current` | The latest Node.js Current release, or the same image as `latest` if there is no Current release |
| `latest` | The highest Node.js version published |

LTS lines are built until they reach [end-of-life](https://github.com/nodejs/release#release-schedule). After that, their major and codename tags stop receiving updates, so switch to `lts` or a newer major to keep getting security fixes.

`latest` and `current` always point to the same image. When a major version enters LTS before the next major version is available, there is no Current release. Both tags then point to the new LTS release, because the last Current release gets no more security fixes.

## Use the Docker Hub Image

This image is published to Docker Hub:

<https://hub.docker.com/r/chorrell/node-minimal>

To pull the latest node-minimal image:

```sh
docker pull chorrell/node-minimal:latest
```

To pull a specific version:

```sh
docker pull chorrell/node-minimal:20.10.0
```

## Use the GitHub Container Image

This image is published to the GitHub Container Registry:

<https://github.com/chorrell/docker-node-minimal/pkgs/container/node-minimal>

To pull the latest node-minimal image:

```sh
docker pull ghcr.io/chorrell/node-minimal:latest
```

To pull a specific version:

```sh
docker pull ghcr.io/chorrell/node-minimal:20.10.0
```

## Usage

The entrypoint is the Node.js binary itself, so arguments are passed straight to Node:

```sh
docker run --rm chorrell/node-minimal:latest -e "console.log('Hello from Node.js ' + process.version)"
```

To run a script, mount it into the container and pass its path:

```sh
docker run --rm -v "$PWD:/app" -w /app chorrell/node-minimal:latest app.js
```

## Verifying the Image

Every published image and the compiled Node.js binary are signed with a GitHub artifact attestation: an in-toto provenance statement signed with a Sigstore-issued certificate that binds the artifact to the repository, workflow run, and commit that produced it. Verified with the GitHub CLI:

```sh
gh attestation verify oci://ghcr.io/chorrell/node-minimal:latest -R chorrell/docker-node-minimal
gh attestation verify oci://docker.io/chorrell/node-minimal:latest -R chorrell/docker-node-minimal
```

The images additionally carry Docker Buildx provenance and an SBOM embedded in the image, inspectable with OCI tooling:

```sh
docker buildx imagetools inspect ghcr.io/chorrell/node-minimal:latest --format "{{json .Provenance}}"
docker buildx imagetools inspect ghcr.io/chorrell/node-minimal:latest --format "{{json .SBOM}}"
```

## Building from Source

Node.js is compiled from source as a fully static binary by `build.sh`, then copied into the scratch image by the [Dockerfile](Dockerfile):

```sh
./build.sh -n 20.10.0
cp node-src/out/Release/node node
docker build -t node-minimal .
```

See [AGENTS.md](AGENTS.md) for the development guide and [SETUP.md](SETUP.md) for local pre-commit hook setup.

## Static builds and ICU

The binary includes full [ICU](https://nodejs.org/api/intl.html) data, the same as the official Node.js builds. ICU supplies `Intl`, `String.prototype.normalize()` and the Unicode properties in regular expressions, for example `/\p{Letter}/u`. Do not add `--without-intl` to `build.sh`. Without ICU, packages that use these features fail. For example, Express 5 cannot start ([#357](https://github.com/chorrell/docker-node-minimal/issues/357)).

`build.sh` configures Node.js with `--fully-static`. This flag adds `-static` or `-static-pie` to each link command in the generated makefiles. It also applies to the host tools and the shared libraries that the build makes. This caused two problems in the past ([nodejs/node#41497](https://github.com/nodejs/node/issues/41497)):

- `gen-regexp-special-case` is a V8 host tool that operates only in builds with ICU. With a static link, it crashed on older systems ([nodejs/node#30180](https://github.com/nodejs/node/issues/30180)). It operates correctly on Ubuntu 26.04, which the workflows use.
- `test_crypto_engine` is a shared library, and a shared library cannot have a static link. Node.js 18.0.0 removed it from the default build ([nodejs/node#41830](https://github.com/nodejs/node/pull/41830)).

If one of these problems occurs again, `make` shows one of these errors:

- A crash of `gen-regexp-special-case`
- A linker error, for example `crtbeginT.o: relocation ... can not be used when making a shared object`

To correct the problem, remove the static flag from the makefile of the applicable target. Do this after `./configure` and before `make`. An example of a makefile is `out/tools/v8_gypfiles/gen-regexp-special-case.target.mk`.
