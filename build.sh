#!/usr/bin/env bash

set -euo pipefail
IFS=$'\n\t'

usage() {
  cat << USAGE
Usage: $0 -n NODE_VERSION
    -n <NODE_VERSION> (Required)
    -h help
Example:
    $0 -n 16.2.0
USAGE
  exit 1
}

NODE_VERSION=

while getopts n:h? options; do
  case ${options} in
    n)
      NODE_VERSION=${OPTARG}
      ;;
    h)
      usage
      ;;
    \?)
      usage
      ;;
  esac
done

if [[ -z ${NODE_VERSION} ]]; then
  echo "FATAL: No value for -n, NODE_VERSION"
  echo ""
  usage
fi

NODE_KEYS=$(curl -fsSLo- --compressed https://github.com/nodejs/node/raw/main/README.md | awk '/^gpg --keyserver hkps:\/\/keys\.openpgp\.org --recv-keys/ {print $5}' | sort | uniq)

if [[ -z "$NODE_KEYS" ]]; then
  echo "FATAL: No Node.js release keys found in the nodejs/node README"
  exit 1
fi

# Use a keyring that holds only the Node.js release keys, so no other key on
# the machine can vouch for SHASUMS256.txt.
GNUPGHOME=$(mktemp -d)
export GNUPGHOME
trap 'rm -rf "$GNUPGHOME"' EXIT

for key in $NODE_KEYS; do
  if ! [[ "$key" =~ ^[0-9A-F]{40}$ ]]; then
    echo "FATAL: '$key' from the nodejs/node README is not a full key fingerprint"
    exit 1
  fi
  gpg --batch --keyserver hkps://keys.openpgp.org --recv-keys "$key" ||
    gpg --batch --keyserver keyserver.ubuntu.com --recv-keys "$key"
done

curl -fsSLO --compressed "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION.tar.xz"
curl -fsSLO --compressed "https://nodejs.org/dist/v$NODE_VERSION/SHASUMS256.txt.asc"

# gpg --decrypt exits 0 for a message that has no signature at all, so its
# exit status alone proves nothing. Require a good signature (VALIDSIG) whose
# primary key is one of the Node.js release keys.
gpg --batch --yes --status-fd 3 --decrypt --output SHASUMS256.txt SHASUMS256.txt.asc 3> "$GNUPGHOME/status"
SIGNER=$(awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" {print $NF}' "$GNUPGHOME/status")
if [[ -z "$SIGNER" ]] || ! grep -qxF "$SIGNER" <<< "$NODE_KEYS"; then
  echo "FATAL: SHASUMS256.txt.asc is not signed by a Node.js release key"
  exit 1
fi
grep " node-v$NODE_VERSION.tar.xz\$" SHASUMS256.txt | sha256sum -c -
tar -Jxf "node-v$NODE_VERSION.tar.xz"
# Build in a version-independent directory so ccache can hit across Node
# version bumps. The extracted tree's name (node-v$NODE_VERSION) is otherwise
# embedded in absolute paths passed to the compiler, which defeats ccache
# reuse between versions even for unchanged files.
if [[ -d node-src ]]; then
  echo "Removing pre-existing node-src/ directory (leftover from a previous build)"
  rm -rf node-src
fi
mv "node-v$NODE_VERSION/" node-src
cd node-src/
# --without-intl keeps V8's gen-regexp-special-case host tool out of the
# build (it crashes when statically linked), and Node 18+ no longer builds
# the test_crypto_engine shared library by default. Neither target needs
# its -static flag stripped anymore. See "Static builds and --without-intl"
# in README.md before changing these flags.
./configure --fully-static --without-npm --without-intl
make -j"$(getconf _NPROCESSORS_ONLN)" V=0
