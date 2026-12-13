#!/bin/bash
set -uo pipefail
cd /tmp
rm -rf sp970-art && mkdir -p sp970-art
cd sp970-art
export GH_TOKEN=$(powershell.exe -NoProfile -Command 'gh auth token' 2>/dev/null | tr -d '\r\n')
echo "token len: ${#GH_TOKEN}"
AID=$(curl -fsSL -H "Authorization: Bearer $GH_TOKEN" \
  "https://api.github.com/repos/snowy-yang/openstick-sp970-scripts/actions/artifacts?name=sp970-images" \
  | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["artifacts"][0]["id"])')
echo "artifact id: $AID"
curl -fsSL -H "Authorization: Bearer $GH_TOKEN" \
  "https://api.github.com/repos/snowy-yang/openstick-sp970-scripts/actions/artifacts/$AID/zip" \
  -o images.zip
ls -l images.zip
unzip -o -q images.zip -d images && echo UNZIP_OK
ls -l images/