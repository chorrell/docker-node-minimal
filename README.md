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
| `current` | The highest Node.js version published (same as `latest`) |
| `latest` | The highest Node.js version published |

LTS lines are built until they reach [end-of-life](https://github.com/nodejs/release#release-schedule). After that, their major and codename tags stop receiving updates, so switch to `lts` or a newer major to keep getting security fixes.

`latest` and `current` always point to the same image: the highest Node.js version, LTS or not.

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

### Build an Application Image

The image does not contain npm, a shell or other programs. As a result, a `RUN` instruction does not operate in a stage that uses this image. Use a multi-stage Dockerfile. The builder stage installs the packages, and the final stage copies the result.

The [example](example) directory contains a full application that uses Express. This is its Dockerfile:

```dockerfile
# The builder stage has npm and a shell.
FROM node:26-slim AS builder
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev
COPY app.js ./

# The final stage has only Node.js and the application.
FROM chorrell/node-minimal:26
WORKDIR /app
COPY --from=builder /app ./
ENV NODE_ENV=production
USER 1000:1000
EXPOSE 3000
HEALTHCHECK --start-period=10s --start-interval=1s \
  CMD ["/bin/node", "-e", "fetch('http://127.0.0.1:3000/').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
CMD ["app.js"]
```

To build and start the example:

```sh
docker build -t my-app example
docker run --rm -p 3000:3000 my-app
```

Then open <http://localhost:3000>.

If your application has a build step, for example a bundler, run it in the builder stage. Then copy only the output and the production packages to the final stage.

Obey these rules when you write your Dockerfile:

- Use the same Node.js major version in the two stages.
- Write `CMD` and `HEALTHCHECK CMD` in the exec form (a JSON array). The shell form needs a shell.
- Put only the arguments for Node.js in `CMD`, because the entrypoint is `/bin/node`. For example, write `CMD ["app.js"]`, not `CMD ["node", "app.js"]`.
- Use a numeric `USER` other than `0`, for example `USER 1000:1000`. The image has no `/etc/passwd` file, thus a user name does not operate and `os.userInfo()` fails. The ID `1000` is the same as the `node` user in the official Node.js images.
- Add a handler for `SIGTERM`, as in [app.js](example/app.js), or start the container with `docker run --init`. Without one of these, `docker stop` waits 10 seconds and then kills the process.

The image also has these limits:

- **Native addons:** Packages that load a `.node` file, for example `bcrypt`, do not operate. These files need shared libraries that the image does not contain. Use a JavaScript or WebAssembly alternative.
- **Temporary files:** The image has no `/tmp` directory. If your application needs one, start the container with `--tmpfs /tmp`.
- **Child processes:** `child_process.exec()` and the `shell` option fail, because there is no shell. A script can start `process.execPath`, which is Node.js.

To examine a container that operates, use Node.js, because there is no shell:

```sh
docker exec -it <container> /bin/node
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

To do the tests of the image, install [Bats](https://github.com/bats-core/bats-core) and run:

```sh
IMAGE=node-minimal bats test/image.bats
IMAGE=node-minimal bats test/integration.bats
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
