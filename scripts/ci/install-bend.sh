#!/bin/sh
# Install the Bend version pinned in scripts/ci/bend.env for CI/release jobs.
# Chooses the archive and checksum tool from uname so macOS never runs sha256sum
# (which is missing on Darwin and broke the release workflow in 77fbe53).
set -eu

root=$(CDPATH= cd "$(dirname "$0")/../.." && pwd -P)
# shellcheck disable=SC1091
. "$root/scripts/ci/bend.env"

case "$(uname -s):$(uname -m)" in
  Linux:x86_64|Linux:amd64)
    archive=$BEND_LINUX_X64_ARCHIVE
    sha256=$BEND_LINUX_X64_SHA256
    ;;
  Darwin:arm64)
    archive=$BEND_DARWIN_ARM64_ARCHIVE
    sha256=$BEND_DARWIN_ARM64_SHA256
    ;;
  *)
    echo "error: unsupported platform $(uname -s):$(uname -m); add pins to scripts/ci/bend.env" >&2
    exit 1
    ;;
esac

workdir=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
cd "$workdir"
curl -fsSL --retry 3 -o "$archive" \
  "https://github.com/bendlang/bend/releases/download/v${BEND_VERSION}/$archive"

case "$(uname -s)" in
  Darwin)
    printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c -
    ;;
  *)
    printf '%s  %s\n' "$sha256" "$archive" | sha256sum --check --strict
    ;;
esac

mkdir -p "$HOME/.bend"
tar -xzf "$archive" -C "$HOME/.bend" --strip-components=1
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$HOME/.bend/bin" >>"$GITHUB_PATH"
fi
export PATH="$HOME/.bend/bin:$PATH"
command -v bend >/dev/null
