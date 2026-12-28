#!/usr/bin/env bats

# Test suite for the Docker image
#
# Set IMAGE to the image under test. Set NODE_VERSION (X.Y.Z) to also make sure
# that the image contains that version. The containers have no network, because
# the publish workflow runs this suite and must not depend on other services.

setup_file() {
  if [[ -z "${IMAGE:-}" ]]; then
    echo "IMAGE is not set. Example: IMAGE=node-minimal bats test/image.bats" >&2
    return 1
  fi
}

# Run JavaScript in the image. An assertion failure gives a non-zero exit code.
node_eval() {
  docker run --rm --network none --read-only "$IMAGE" -e "$1"
}

# ============================================================================
# Image Tests
# ============================================================================

@test "image contains the expected Node.js version" {
  [[ -n "${NODE_VERSION:-}" ]] || skip "NODE_VERSION is not set"
  run docker run --rm "$IMAGE" --version
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "v${NODE_VERSION}" ]
}

@test "image contains only the node binary" {
  container=$(docker create "$IMAGE")
  docker export "$container" > "${BATS_TEST_TMPDIR}/image.tar"
  docker rm "$container" > /dev/null
  # Docker adds the files in the grep expression to each container.
  run bash -c "tar -tf '${BATS_TEST_TMPDIR}/image.tar' | grep -vE '/\$|^(\.dockerenv|dev/console|etc/(hostname|hosts|mtab|resolv\.conf))\$'"
  echo "$output"
  [ "$output" = "bin/node" ]
}

@test "entrypoint passes the exit code of the script" {
  run node_eval 'process.exit(42)'
  [ "$status" -eq 42 ]
}

@test "image runs as a user that is not root" {
  run docker run --rm --network none --user 1000:1000 "$IMAGE" -p 'process.getuid()'
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "1000" ]
}

@test "image runs a mounted script" {
  echo 'console.log(process.argv[2])' > "${BATS_TEST_TMPDIR}/app.js"
  run docker run --rm --network none -v "${BATS_TEST_TMPDIR}:/app:ro" -w /app "$IMAGE" app.js hello
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "hello" ]
}

@test "image runs a TypeScript file" {
  echo 'const text: string = "typed"; console.log(text)' > "${BATS_TEST_TMPDIR}/app.ts"
  run docker run --rm --network none -e NODE_NO_WARNINGS=1 -v "${BATS_TEST_TMPDIR}:/app:ro" "$IMAGE" /app/app.ts
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "typed" ]
}

# ============================================================================
# Intl and Unicode Tests (configure flag --without-intl)
# ============================================================================

@test "regular expressions support Unicode properties" {
  node_eval '
    const assert = require("node:assert");
    assert.match("\u00e9", /^\p{Letter}$/u);
    assert.match("\u03b1", /^\p{Script=Greek}$/u);
    assert.doesNotMatch("1", /\p{Letter}/u);
  '
}

@test "strings support Unicode normalization" {
  node_eval '
    const assert = require("node:assert");
    assert.strictEqual("e\u0301".normalize("NFC"), "\u00e9");
    assert.strictEqual("\u00e9".normalize("NFD"), "e\u0301");
  '
}

# These locales fail if the binary has the English ICU data only.
@test "Intl has the data for all locales" {
  node_eval '
    const assert = require("node:assert");
    assert.strictEqual(new Intl.NumberFormat("de-DE").format(1234567.8), "1.234.567,8");
    assert.strictEqual(new Intl.DisplayNames("fr", { type: "region" }).of("DE"), "Allemagne");
    assert.deepStrictEqual(["z", "\u00e4", "a"].sort(new Intl.Collator("sv").compare), ["a", "z", "\u00e4"]);
  '
}

@test "Intl has the time zone data" {
  node_eval '
    const assert = require("node:assert");
    const options = { timeZone: "America/Toronto", hour: "2-digit", hourCycle: "h23" };
    assert.strictEqual(new Intl.DateTimeFormat("en-CA", options).format(0), "19");
  '
}

@test "TZ environment variable sets the time zone" {
  run docker run --rm --network none -e TZ=Asia/Tokyo "$IMAGE" -p 'new Date(0).getHours()'
  echo "$output"
  [ "$output" = "9" ]
}

@test "TextDecoder supports legacy encodings" {
  node_eval '
    const assert = require("node:assert");
    const bytes = Uint8Array.of(0x82, 0xa0);
    assert.strictEqual(new TextDecoder("shift_jis").decode(bytes), "\u3042");
  '
}

# ============================================================================
# Node.js Feature Tests (other optional parts of the build)
# ============================================================================

@test "crypto and TLS are available" {
  node_eval '
    const assert = require("node:assert");
    const crypto = require("node:crypto");
    assert.strictEqual(
      crypto.createHash("sha256").update("abc").digest("hex"),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
    const { privateKey, publicKey } = crypto.generateKeyPairSync("ed25519");
    const data = Buffer.from("data");
    assert.ok(crypto.verify(null, data, publicKey, crypto.sign(null, data, privateKey)));
    assert.ok(require("node:tls").rootCertificates.length > 50);
  '
}

@test "SQLite is available" {
  node_eval '
    const assert = require("node:assert");
    const { DatabaseSync } = require("node:sqlite");
    const db = new DatabaseSync(":memory:");
    assert.strictEqual(db.prepare("SELECT 1 + 1 AS sum").get().sum, 2);
  '
}

@test "inspector is available" {
  node_eval '
    const assert = require("node:assert");
    const { Session } = require("node:inspector");
    const session = new Session();
    session.connect();
    session.post("Runtime.evaluate", { expression: "1 + 1" }, (error, { result }) => {
      assert.ifError(error);
      assert.strictEqual(result.value, 2);
    });
  '
}

@test "zlib compresses and decompresses data" {
  node_eval '
    const assert = require("node:assert");
    const zlib = require("node:zlib");
    const data = Buffer.from("data".repeat(100));
    for (const [compress, decompress] of [
      ["gzipSync", "gunzipSync"],
      ["brotliCompressSync", "brotliDecompressSync"],
      ["zstdCompressSync", "zstdDecompressSync"],
    ]) {
      assert.deepStrictEqual(zlib[decompress](zlib[compress](data)), data);
    }
  '
}

@test "WebAssembly is available" {
  node_eval '
    const header = Uint8Array.of(0, 0x61, 0x73, 0x6d, 1, 0, 0, 0);
    new WebAssembly.Instance(new WebAssembly.Module(header));
  '
}

@test "worker threads operate" {
  node_eval '
    const assert = require("node:assert");
    const { Worker } = require("node:worker_threads");
    const worker = new Worker("require(\"node:worker_threads\").parentPort.postMessage(42)", { eval: true });
    let message;
    worker.on("message", (value) => { message = value; });
    process.on("exit", () => assert.strictEqual(message, 42));
  '
}

@test "node starts a child node process" {
  node_eval '
    const assert = require("node:assert");
    const { execFileSync } = require("node:child_process");
    assert.strictEqual(execFileSync(process.execPath, ["-p", "1 + 1"], { encoding: "utf8" }), "2\n");
  '
}

@test "HTTP server and fetch operate" {
  node_eval '
    const assert = require("node:assert");
    const server = require("node:http").createServer((request, response) => response.end("hello"));
    server.listen(0, "127.0.0.1", async () => {
      const response = await fetch("http://127.0.0.1:" + server.address().port);
      assert.strictEqual(await response.text(), "hello");
      process.exit(0);
    });
  '
}
