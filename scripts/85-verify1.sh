#!/bin/bash
set -uo pipefail
cd /tmp/sp970-art/images
echo "############ checksums ############"
sha256sum -c SHA256SUMS 2>&1 || echo "CHECKSUM MISMATCH"
echo
echo "############ boot.img ############"
ls -l sp970-boot.img
xxd -l 48 sp970-boot.img 2>/dev/null || od -A d -t x1 -N 48 sp970-boot.img
echo "--- cmdline ---"
python3 -c "
import sys
d=open('sp970-boot.img','rb').read()
print('magic:', d[:8])
cmd=d[64:576].split(b'\x00')[0].decode()
print('cmdline:', cmd)
import struct
k=struct.unpack_from('<I',d,8)[0]; ka=struct.unpack_from('<I',d,12)[0]
t=struct.unpack_from('<I',d,32)[0]; p=struct.unpack_from('<I',d,36)[0]
print(f'kernel_size={k} kernel_addr=0x{ka:08x} tags=0x{t:08x} page={p}')
assert d[:8]==b'ANDROID!'
assert ka==0x80080000 and t==0x81e00000 and p==2048
print('boot.img geometry OK')
"
echo
echo "############ dtb ############"
dtc -I dtb -O dts msm8916-sp970.dtb 2>/dev/null | grep -E 'model|compatible' | head -3
echo "--- modem nodes must be disabled ---"
dtc -I dtb -O dts msm8916-sp970.dtb 2>/dev/null | awk '/remoteproc@4080000/{f=1} f&&/status/{print "mpss:", $0; f=0}'