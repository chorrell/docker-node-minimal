#!/usr/bin/env bash

set -euo pipefail
IFS=$'\n\t'

usage() {
  cat << USAGE
Usage: $0 [-n <VERSION>] [-a]
    -n <VERSION> Resolve the tags for a specific Node.js version (e.g. 20.10.0)
                 instead of auto-detecting the Current and supported LTS releases
    -a           Include targets that are already published to Docker Hub
    -h help

Prints a JSON array of build targets, each with the Node.js version, its major
version, and the image tags it should be published under.

Example:
    $0
    $0 -n 24.21.0
USAGE
  exit 1
}

# The Node.js release index and release schedule (for end-of-life dates).
# Overridable (e.g. with file:// URLs) for tests, along with today's date.
NODE_INDEX_URL="${NODE_INDEX_URL:-https://nodejs.org/dist/index.json}"
NODE_SCHEDULE_URL="${NODE_SCHEDULE_URL:-https://raw.githubusercontent.com/nodejs/Release/main/schedule.json}"
TODAY="${TODAY:-$(date -u +%Y-%m-%d)}"

# Don't build these versions: the static builds are broken.
# These versions fail to compile as static binaries due to compatibility issues
# in Node.js source code. They are treated as if they were never released, so
# the newest non-skipped release of a line is built and tagged instead.
SKIP_VERSIONS=$(
  cat << 'EOF'
23.6.1
23.6.0
23.5.0
23.4.0
23.3.0
22.13.1
22.13.0
EOF
)

VERSION=""
INCLUDE_PUBLISHED="false"

while getopts n:ah? options; do
  case ${options} in
    n)
      VERSION=${OPTARG}
      ;;
    a)
      INCLUDE_PUBLISHED="true"
      ;;
    h)
      usage
      ;;
    \?)
      usage
      ;;
  esac
done

if [[ -n "$VERSION" ]] && ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Error: Invalid version format '$VERSION'. Expected format: X.Y.Z (e.g., 20.10.0)" >&2
  exit 1
fi

# Check if a Docker tag exists on Docker Hub using the Docker Hub API.
# Handles HTTP 429 (rate limit) responses by parsing the Retry-After header
# and retrying with exponential backoff + jitter to avoid thundering herd.
# Only a 404 response shows that a tag does not exist. All other errors, for
# example a 503 response or a network failure, cause a retry. If they continue,
# the script stops, because a wrong answer publishes a version again.
# Reference: https://docs.docker.com/reference/api/hub/latest/#tag/rate-limiting
#
# Parameters:
#   $1 - version: The Node.js version tag to check (e.g., "20.10.0")
#
# Return values:
#   0 - Tag does NOT exist on Docker Hub (version is missing)
#   1 - Tag exists on Docker Hub (version already built)
#   exit 1 - Fatal error: no clear answer from Docker Hub after all retries
check_tag_with_retry() {
  local version="$1"
  local max_retries=10
  local attempt=0

  while [ $attempt -lt $max_retries ]; do
    local response
    # Capture headers (via -D -) and HTTP code (via -w) in single variable
    response=$(curl -w "%{http_code}" -D - -o /dev/null -sSL \
      "https://hub.docker.com/v2/repositories/chorrell/node-minimal/tags/${version}")

    local http_code="${response##*$'\n'}" # Extract last line (HTTP code)
    local headers="${response%$'\n'*}"    # Extract all but last line (headers)
    local reason wait_time

    if [[ "$http_code" == "200" ]]; then
      # Tag found: version already exists on Docker Hub
      return 1
    elif [[ "$http_code" == "404" ]]; then
      # Tag not found: version is missing from Docker Hub
      return 0
    elif [[ "$http_code" == "429" ]]; then
      # Rate limit hit: Docker Hub returned 429 Too Many Requests
      # Extract Retry-After header which specifies seconds to wait before retry
      local retry_after
      retry_after=$(echo "$headers" | grep -i "^retry-after:" | awk '{print $2}' | tr -d '\r' || true)
      # Only trust a plain number of seconds, capped: bash arithmetic below
      # would evaluate anything else as an expression (and run $(...) in it).
      if [[ "$retry_after" =~ ^[0-9]{1,6}$ ]]; then
        retry_after=$((10#$retry_after))
        if [ "$retry_after" -gt 300 ]; then
          retry_after=300
        fi
      else
        retry_after=60
      fi
      reason="rate limit (HTTP 429)"
      wait_time=$retry_after
    else
      # The HTTP code is 000 if curl received no response.
      reason="unexpected response (HTTP ${http_code:-000})"
      wait_time=$((5 * (attempt + 1)))
    fi

    attempt=$((attempt + 1))
    if [ $attempt -ge $max_retries ]; then
      echo "Error: Docker Hub tag check failed after $max_retries attempts for version $version: $reason" >&2
      exit 1
    fi

    # Add random jitter (0-10s) to the wait time to prevent thundering herd
    # when multiple parallel requests fail simultaneously
    local jitter
    jitter=$((RANDOM % 11))
    local total_wait=$((wait_time + jitter))
    echo "Docker Hub tag check for version $version: $reason. Waiting ${total_wait}s (${wait_time}s + jitter: ${jitter}s). Attempt $attempt/$max_retries" >&2
    sleep "$total_wait"
  done
}

# Convert SKIP_VERSIONS to JSON array format for use with jq.
SKIP_VERSIONS_JSON=$(echo "$SKIP_VERSIONS" | jq -R . | jq -s .)

# Resolve the build targets and their tags from the Node.js release index.
#
# Releases are sorted newest first by semantic version (not release date, so a
# maintenance patch published after a Current release never counts as newer).
# From that list:
#   latest   - the highest version overall
#   Current  - the highest version, but only while its line is not yet LTS.
#              Between a major entering LTS and the next major shipping there
#              is no Current release, and the `current` tag is left untouched.
#   LTS      - the highest version of each LTS line (codename) whose major
#              has not reached end-of-life in the release schedule. This covers
#              both the Active LTS and Maintenance LTS lines.
#
# Tags for a release:
#   <version>  always
#   <major>    if it is the newest release of its major
#   <codename> if it is the newest release of its LTS line (e.g. krypton)
#   lts        if it is the newest Active LTS release
#   current    if it is the Current release
#   latest     if it is the highest version overall
#
# Input: the release index, an array of releases, newest first by date, e.g.
#   [{"version": "v24.21.0", "lts": "Krypton", "date": "...", ...},
#    {"version": "v26.10.0", "lts": false,     "date": "...", ...}, ...]
#   `lts` is the LTS codename, or false for releases made before the line
#   entered LTS (and for odd-numbered majors, which never do).
#
# Output: a compact JSON array of build targets, e.g.
#   [{"version": "24.21.0", "major": "24", "tags": ["24.21.0", "24", "krypton", "lts"]}, ...]
#
# jq variables passed in from the shell:
#   $skip     - SKIP_VERSIONS as a JSON array of strings
#   $version  - the version given with -n, or "" to auto-detect targets
#   $schedule - the release schedule, keyed by "v<major>" with an `end` date
#   $today    - today's date (YYYY-MM-DD), compared against `end`
TARGETS_FILTER=$(
  cat << 'JQ'
# ---- Helpers ---------------------------------------------------------------

# "24.21.0" -> "24"
def major: split(".")[0];

# "24.21.0" -> [24, 21, 0], so versions compare numerically (and "24.9.0"
# sorts below "24.10.0", which a plain string comparison gets wrong).
def semver: split(".") | map(tonumber);

# True if the release's major has not reached its end-of-life date yet.
# Dates are YYYY-MM-DD, so comparing them as strings works. A major without
# a schedule entry is assumed to be supported.
def supported: ($schedule["v" + (.version | major)].end // "9999-12-31") > $today;

# ---- Step 1: Normalize the release index ------------------------------------

# Keep only the fields we need, strip the leading "v" from the version, and
# drop any version listed in SKIP_VERSIONS. Prereleases (e.g.
# "27.0.0-alpha.0.0.0") are dropped too: they aren't builds to publish, and
# `semver` can't parse them.
[
  .[]
  | {version: (.version | ltrimstr("v")), lts}
  | select(.version | test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))
  | select(.version | IN($skip[]) | not)
  # The LTS codename becomes an image tag, so it must be one plain word that
  # can't collide with another tag (latest, lts, current, a major or version).
  # Stop rather than skip, so a bad index can't silently move tags either.
  | if .lts == false
      or ((.lts | type) == "string"
          and (.lts | test("^[A-Za-z]+$"))
          and (.lts | ascii_downcase | IN("latest", "lts", "current") | not))
    then .
    else error("invalid LTS codename for v\(.version): \(.lts | tojson)")
    end
]

# Sort newest first by semantic version. Everything below relies on this
# order: "the first match in $all" always means "the newest match".
| sort_by(.version | semver) | reverse

# ---- Step 2: Name the reference releases ------------------------------------

# $all          - every (non-skipped) release, newest first
# $latest       - the highest version overall
# $active_lts   - the newest LTS release; since Active LTS is always the
#                 newest LTS line, this is the release that gets the `lts` tag
| . as $all
| .[0] as $latest
| (first($all[] | select(.lts != false)) // null) as $active_lts

# ---- Step 3: Compute the tags for a release ---------------------------------

# Called on a single release object. Each clause below adds one tag (or
# nothing), in the same order as the tag list in the shell comment above.
# It is defined here, after Step 2, so it can use $all, $latest and $active_lts.
| def tags:
    . as $r
    # <version>: always.
    | [$r.version]
    # <major>: if no newer release of the same major exists.
    + (if first($all[] | select((.version | major) == ($r.version | major))).version == $r.version
       then [$r.version | major] else [] end)
    # <codename>: if this is an LTS release and no newer release of the
    # same LTS line exists. Codenames are lowercased (Krypton -> krypton).
    + (if $r.lts != false and first($all[] | select(.lts == $r.lts)).version == $r.version
       then [$r.lts | ascii_downcase] else [] end)
    # lts: if this is the newest LTS release.
    + (if $r.version == $active_lts.version then ["lts"] else [] end)
    # current: if this is the highest version and its line is not LTS yet.
    + (if $r.version == $latest.version and $r.lts == false then ["current"] else [] end)
    # latest: if this is the highest version.
    + (if $r.version == $latest.version then ["latest"] else [] end);

# ---- Step 4: Pick the releases to build -------------------------------------

  if $version != "" then
    # -n was given: build just that version (empty if it doesn't exist or
    # is skipped; the shell reports that as an error).
    [$all[] | select(.version == $version)]
  else
    # Otherwise build the highest version overall...
    [$latest]
    # ...plus the newest release of each LTS line that is still supported.
    + [
        $all
        | map(select(.lts != false))
        | group_by(.lts)[]
        | max_by(.version | semver)
        | select(supported)
      ]
    # $latest may also be the newest release of an LTS line (while no
    # Current line exists), so drop the duplicate.
    | unique_by(.version)
  end

# ---- Step 5: Shape the output -----------------------------------------------

  | map({version, major: (.version | major), tags: tags})
JQ
)

# curl tries again after a temporary error, for example a 503 response. Do not
# use --retry-all-errors here: it can send part of a file into the pipe twice.
SCHEDULE=$(curl -fsSL --compressed --retry 5 --retry-connrefused "$NODE_SCHEDULE_URL")
TARGETS=$(curl -fsSL --compressed --retry 5 --retry-connrefused "$NODE_INDEX_URL" |
  jq -c \
    --argjson skip "$SKIP_VERSIONS_JSON" \
    --arg version "$VERSION" \
    --argjson schedule "$SCHEDULE" \
    --arg today "$TODAY" \
    "$TARGETS_FILTER")

if [[ -n "$VERSION" ]] && [[ "$TARGETS" == "[]" ]]; then
  echo "Error: Node.js version '$VERSION' was not found in the release index or is in SKIP_VERSIONS" >&2
  exit 1
fi

# Drop targets that are already published, unless a specific version was
# requested (a manual rebuild) or -a was given.
if [[ -z "$VERSION" ]] && [[ "$INCLUDE_PUBLISHED" == "false" ]]; then
  MISSING=()
  while IFS= read -r target_version; do
    if check_tag_with_retry "$target_version"; then
      MISSING+=("$target_version")
    fi
  done < <(jq -r '.[].version' <<< "$TARGETS")

  MISSING_JSON=$(printf '%s\n' "${MISSING[@]+"${MISSING[@]}"}" | jq -R 'select(. != "")' | jq -s .)
  TARGETS=$(jq -c --argjson missing "$MISSING_JSON" 'map(select(.version | IN($missing[])))' <<< "$TARGETS")
fi

echo "$TARGETS"
