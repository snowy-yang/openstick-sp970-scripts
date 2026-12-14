#!/bin/bash
set -uo pipefail
D=/mnt/d/openstick-sp970
chmod +x "$D/scripts/12-build-lk2nd.sh" 2>/dev/null || true
bash -n "$D/scripts/12-build-lk2nd.sh" && echo "syntax OK"
echo
echo "=== 用已有源码验证脚本能复现构建 ==="
LK2ND_SRC=/tmp/lk2nd-latest LK2ND_OUT=/tmp/lk2nd-out bash "$D/scripts/12-build-lk2nd.sh" lk1st-msm8916 --with-lk2nd-boot 2>&1 | tail -20