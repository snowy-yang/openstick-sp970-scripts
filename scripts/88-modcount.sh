#!/bin/bash
set -uo pipefail
T="$HOME/sp970/src/linux-6.18.67"
echo "=== how many symbols are =m in the built config? ==="
grep -c '=m$' "$HOME/sp970/out/config-6.18.67-sp970" 2>/dev/null || true
echo
echo "=== are any of them needed at boot? sample list ==="
grep '=m$' "$HOME/sp970/out/config-6.18.67-sp970" 2>/dev/null | head -20
echo
echo "=== count ==="
grep '=m$' "$HOME/sp970/out/config-6.18.67-sp970" 2>/dev/null | wc -l