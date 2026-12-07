#!/bin/sh
# Proof-check every pure root module. Impure (IO / package entry) modules are
# allowlisted below; new root *.bend files are checked automatically so CI cannot
# forget them the way rows/decode/url were hand-added to the workflow list.
set -eu

root=$(CDPATH= cd "$(dirname "$0")/../.." && pwd -P)
cd "$root"

is_impure() {
  case "$1" in
    main.bend|package.bend|files.bend|runtime.bend|migrations.bend)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

found=0
for path in *.bend; do
  [ -f "$path" ] || continue
  if is_impure "$path"; then
    continue
  fi
  found=1
  bend "$path" --check-only
done

if [ "$found" -eq 0 ]; then
  echo "error: no pure root modules found to check" >&2
  exit 1
fi

bend tests/decode.bend --check-only
bend tests/fuzz.bend --check-only
