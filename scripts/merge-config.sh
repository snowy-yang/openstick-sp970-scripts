#!/bin/bash
#
# Merge a .config fragment into an existing kernel .config.
#
#   usage: merge-config.sh <path-to-.config> <fragment> [more-fragments...]
#
# Prefers the kernel's own scripts/kconfig/merge_config.sh when it is available
# (it is, in every normal tree), because it understands Kconfig value semantics
# better than appending text. Falls back to a plain append, which olddefconfig
# resolves afterwards anyway.
set -euo pipefail

CONF="${1:?usage: $0 <config> <fragment>...}"
shift

[ -f "$CONF" ] || { echo "no such config: $CONF" >&2; exit 1; }

TREE="${TREE:-$(cd "$(dirname "$CONF")" && pwd)}"
MERGE="$TREE/scripts/kconfig/merge_config.sh"

if [ -x "$MERGE" ]; then
	echo "using $MERGE"
	# -m: only merge, do not run olddefconfig yet (the caller does that)
	"$MERGE" -m -O "$TREE" "$CONF" "$@" >/dev/null
else
	echo "merge_config.sh not found, appending fragments"
	for f in "$@"; do
		printf '\n# --- from %s ---\n' "$(basename "$f")" >> "$CONF"
		cat "$f" >> "$CONF"
	done
fi
