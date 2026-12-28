#!/usr/bin/env bats

# Integration test suite for the Docker image
#
# Set IMAGE to the image under test. These tests use the internet: Docker Hub,
# the npm registry and nodejs.org. As a result, the publish workflow does not
# run them.

ROOT="${BATS_TEST_DIRNAME}/.."

setup_file() {
  if [[ -z "${IMAGE:-}" ]]; then
    echo "IMAGE is not set. Example: IMAGE=node-minimal bats test/integration.bats" >&2
    return 1
  fi
}

teardown() {
  if [[ -n "${container:-}" ]]; then
    docker rm -f "$container" > /dev/null
  fi
  if [[ -n "${example_image:-}" ]]; then
    docker rmi -f "$example_image" > /dev/null
  fi
}

# Finds a feature that a configure flag or a build problem removed.
@test "image has the same features as the official image" {
  version=$(docker run --rm "$IMAGE" -p 'process.versions.node')
  official="node:${version}-slim"
  run docker pull --quiet "$official"
  if [[ "$status" -ne 0 && "$output" == *"not found"* ]]; then
    skip "${official} is not published"
  fi
  echo "$output"
  [ "$status" -eq 0 ]

  features='
    const crypto = require("node:crypto");
    console.log(JSON.stringify({
      modules: require("node:module").builtinModules,
      globals: Object.getOwnPropertyNames(globalThis).sort(),
      dependencies: Object.keys(process.versions).sort(),
      features: process.features,
      ciphers: crypto.getCiphers(),
      curves: crypto.getCurves(),
      hashes: crypto.getHashes(),
      timeZones: Intl.supportedValuesOf("timeZone"),
    }, null, 2));
  '
  docker run --rm "$official" node -e "$features" > "${BATS_TEST_TMPDIR}/official.json"
  docker run --rm "$IMAGE" -e "$features" > "${BATS_TEST_TMPDIR}/image.json"
  diff -u "${BATS_TEST_TMPDIR}/official.json" "${BATS_TEST_TMPDIR}/image.json"
}

# A static glibc binary can lose name resolution, because glibc can load its
# resolver libraries at runtime.
@test "DNS and HTTPS operate" {
  docker run --rm "$IMAGE" -e '
    const assert = require("node:assert");
    (async () => {
      await require("node:dns/promises").lookup("nodejs.org");
      const response = await fetch("https://nodejs.org/dist/index.json", { method: "HEAD" });
      assert.strictEqual(response.status, 200);
    })();
  '
}

@test "README shows the Dockerfile of the example" {
  awk '/^```dockerfile$/ {show = 1; next} /^```$/ {show = 0} show' "${ROOT}/README.md" |
    diff -u "${ROOT}/example/Dockerfile" -
}

@test "example builds, starts and stops" {
  example_image="node-minimal-example-$$"
  runtime=$(awk '$1 == "FROM" && $2 ~ /node-minimal/ {print $2}' "${ROOT}/example/Dockerfile")
  # The builder with the name of the Docker context can read local images. The
  # build context replaces the published image with the image under test.
  docker buildx build --builder "$(docker context show)" --load --quiet \
    --build-context "${runtime}=docker-image://${IMAGE}" \
    --tag "$example_image" "${ROOT}/example"

  container=$(docker run -d "$example_image")
  for _ in {1..30}; do
    health=$(docker inspect --format '{{.State.Health.Status}}' "$container")
    [[ "$health" != "starting" ]] && break
    sleep 1
  done
  docker logs "$container"
  [ "$health" = "healthy" ]

  # Make sure that the example used the image under test.
  expected=$(docker run --rm "$IMAGE" --version)
  run docker exec "$container" /bin/node -e 'fetch("http://127.0.0.1:3000/").then((r) => r.text()).then(console.log)'
  echo "$output"
  [ "$output" = "Hello from Node.js ${expected}" ]

  docker stop "$container" > /dev/null
  [ "$(docker inspect --format '{{.State.ExitCode}}' "$container")" -eq 0 ]
}
