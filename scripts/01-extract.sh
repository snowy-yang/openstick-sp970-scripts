#!/bin/bash
set -uo pipefail
SRC="$HOME/sp970/src"
cd "$SRC"
for i in $(seq 1 60); do
  if ! pgrep -f "curl -fL" >/dev/null 2>&1; then break; fi
  sleep 5
done
ls -l linux-6.18.67.tar.xz
if [ ! -d linux-6.18.67 ]; then
  echo "=== extracting ==="
  tar -xf linux-6.18.67.tar.xz && echo EXTRACT_OK
fi
du -sh linux-6.18.67
echo "=== Makefile version ==="
head -6 linux-6.18.67/Makefile