#!/bin/sh
# Print the CLI version string from main.bend (e.g. "typed-sql 1.0.0").
# CI and tests/cli.sh must use this instead of hardcoding the version.
set -eu

root=$(CDPATH= cd "$(dirname "$0")/../.." && pwd -P)
version=$(sed -n 's/^  "\(typed-sql [0-9][0-9.]*\)"$/\1/p' "$root/main.bend")
lines=$(printf '%s\n' "$version" | sed '/^$/d' | wc -l | tr -d ' ')
if [ -z "$version" ] || [ "$lines" -ne 1 ]; then
  echo "error: expected exactly one CLI version string in main.bend version()" >&2
  echo "error: update def version() in main.bend; do not hardcode the version in CI or tests/cli.sh" >&2
  exit 1
fi
printf '%s\n' "$version"
