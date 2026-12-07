#!/bin/sh
# Fail if workflows re-embed Bend archive names/hashes (they must call install-bend.sh)
# or if README drifts from scripts/ci/bend.env.
set -eu

root=$(CDPATH= cd "$(dirname "$0")/../.." && pwd -P)
# shellcheck disable=SC1091
. "$root/scripts/ci/bend.env"

if grep -nE 'bend-[0-9]+\.[0-9]+\.[0-9]+-(linux|darwin)' \
  "$root"/.github/workflows/*.yml; then
  echo "error: Bend archive names belong only in scripts/ci/bend.env; call scripts/ci/install-bend.sh from workflows" >&2
  exit 1
fi

if grep -nE 'bendlang/bend/releases/download/' \
  "$root"/.github/workflows/*.yml; then
  echo "error: Bend download URLs belong only in scripts/ci/install-bend.sh" >&2
  exit 1
fi

if ! grep -Fq "Bend $BEND_VERSION" "$root/README.md"; then
  echo "error: README.md must mention the pinned toolchain as \"Bend $BEND_VERSION\" (see scripts/ci/bend.env)" >&2
  exit 1
fi

echo "Bend pins OK (version $BEND_VERSION)"
