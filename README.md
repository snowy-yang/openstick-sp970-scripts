# SP970 — Debian 13 + Linux 6.18 LTS

Build system and board port for the **SP970** (`SP970_V3` / `SP970_V10`) 4G USB
stick: a Qualcomm **MSM8916** (Snapdragon 410) dongle with 512 MiB RAM and a
4 GiB eMMC. It turns the stick into a headless Debian 13 (`trixie`) arm64 host
that **shares its own uplink with the computer it is plugged into** over USB.

No cellular/modem functionality is built: this is a plain Linux host and a USB
network adapter, not a 4G modem.

## What gets built

| Artifact | Contents |
| --- | --- |
| `sp970-boot.img` | `Image.gz` (Linux 6.18.67) + SP970 device tree + kernel command line — 10.1 MB |
| `sp970-rootfs.img` | ext4 root filesystem: Debian 13.8 arm64 userland + network sharing — 3.0 GB |

Flash with `fastboot flash boot sp970-boot.img` and
`fastboot flash rootfs sp970-rootfs.img` after installing **lk2nd** as the
second-stage bootloader.

Verified on the artifacts of the final CI build:

```
magic ANDROID!, kernel 0x80080000, tags 0x81e00000, page 2048
cmdline: earlycon root=/dev/mmcblk0p20 rootwait rw console=ttyMSM0,115200 no_framebuffer=true
dtb: mpss/bam_dmux disabled, wcnss + sdhc_1 okay
rootfs: Debian 13.8, /lib -> usr/lib, 346 module files under 6.18.67,
        4 sp970 units enabled, SHA256SUMS OK
```

## Hardware (as established by the survey)

| Item | Value | Confidence |
| --- | --- | --- |
| SoC | MSM8916, 4× Cortex-A53 @ 1.2 GHz, arm64 | certain |
| RAM / storage | 512 MiB LPDDR3 / 4 GiB eMMC 5.0 | certain |
| Wi-Fi/BT combo | **WCN3660B** → `wcn36xx` driver | two independent board ports |
| LEDs | blue GPIO 28, green GPIO 10, red GPIO 9 | downstream + 6.12 port agree |
| Restart button | GPIO 107 | downstream + 6.12 port agree |
| eMMC (root) | `sdhc_1`, `/dev/mmcblk0p20` | OpenStick partition layout |
| USB role | PM8916 `usbin` (VBUS/ID on PMIC), not a GPIO | analysed from DTS |
| Cellular modem | present in silicon, **disabled in this build** | by request |

`openstick.org` lists the radio as **WCN3620**; both device trees actually
written for this board (OpenStick/linux and the 6.12 OpenWrt port) say
**WCN3660B**, and mainline's `wcn36xx` reads this value to pick the RF frontend,
so the DTS spells it out with the reasoning inline.

## Boot chain

```
stock aboot  ->  lk2nd (2nd-stage)  ->  Linux 6.18.67
```

`lk2nd` performs the Qualcomm-specific bring-up that mainline does not do on
its own: it fills the `/memory` node from the SMEM RAM partition table
(`target/msm8916/meminfo.c` → `dev_tree_add_mem_info`), patches `/chosen`, and
hands off with a valid `/memory` region. `msm8916.dtsi` ships `reg = <0 0x80000000 0 0>`
deliberately, because the bootloader is expected to fill it in — this is why the
image must be booted through lk2nd and not directly by aboot.

There is **no initramfs**: the kernel mounts the ext4 root itself, hence
`rootwait` and a plain block device on the command line.

## Kernel configuration

Built from arm64 `defconfig`, then trimmed down to this board by
[`tools/trim-config.sh`](tools/trim-config.sh) plus
[`config/sp970.config`](config/sp970.config).

### Why trim at all

arm64 `defconfig` is a *reference board* config: it enables ~50 platform
families (Apple, Rockchip, Samsung, Tegra, MediaTek, Renesas, NXP, …) with the
complete driver set for each. On a 512 MiB stick that is dead weight in the
image, in `/lib/modules`, and in CI build minutes. The board has no battery,
display, camera, sound, wired NIC, PCIe, SATA or ACPI firmware.

Trimming took the config from **3362 to 1859** built-in symbols and from
**1202 to 405** modules, with all 51 non-Qualcomm platform families and all 91
wired-Ethernet vendor families disabled.

After also dropping the camera stack, wired-NIC PHY/phylink, CAN/NFC/HSR/DSA,
other SoCs' clock and PHY drivers, and the tracing/perf machinery, the final
numbers are:

| | arm64 defconfig | SP970 trimmed |
| --- | --- | --- |
| `Image.gz` | 16.8 MB | **9.8 MB** (−42 %) |
| built-in (`=y`) | 3362 | **1771** |
| modules (`=m`) | 1202 | **342** |
| `.ko` built | 1353 | **346** (−74 %) |
| camera modules | 140 | **0** |
| local build time | ~700 s | **~400 s** |

### How the trim stays safe

`tools/trim-config.sh` **generates** its symbol lists from the tree's own
Kconfig files (`arch/arm64/Kconfig.platforms`, and every `config NET_VENDOR_*`
declaration) instead of hard-coding them. Hand-writing the list produced two
symbols that do not exist (`NET_VENDOR_ENGLIGHNOTE`, `NET_VENDOR_MOXA`) and
missed five real ones — exactly the failure mode
`scripts/05-check-config.sh` exists to catch. Generating them keeps the fragment
correct across 6.18.y point releases.

Two ordering rules matter:

* the trim fragment is merged **before** `sp970.config`, so the board fragment
  always has the last word on a shared symbol. An earlier revision had
  `CONFIG_VETH=y` in `sp970.config` that quietly cancelled the trim.
* `CONFIG_I2C` can only be disabled *after* the wired NIC families are gone,
  because Intel's `IGB` driver does `select I2C`. Trimming in the other order
  leaves I2C on with no explanation.

### What is deliberately kept built-in

* **`CONFIG_QCOM_WCNSS_PIL=y` / `CONFIG_WCN36XX=y`** — without the remoteproc
  the radio never starts and there is no `wlan0`; with no initramfs there is
  nowhere to load a module from.
* **`CONFIG_USB_CONFIGFS_NCM=y`** — the gadget is the feature.
* `QCOM_SMEM`/`SMD_RPM`/`SMP2P`/`SMSM`/`RPMSG_QCOM_*`, the RPM/SPMI clocks and
  regulators, `MMC_SDHCI_MSM`, `SERIAL_MSM_CONSOLE`, `PINCTRL_MSM8916`.
* `MAC80211_LEDS` — supplies the `phy0tx` trigger the device tree asks for.
* **`CONFIG_QCOM_BAM_DMUX=n`**, `QCOM_IPA=n`, `QCOM_Q6V5_MSS=n`, and the
  `mpss`/`mba`/`mpss_mem` devicetree nodes `status = "disabled"`: no modem path.
* `CONFIG_DEBUG_INFO=n`, no `DEBUG_FS`, to keep the image small on a 4 GiB eMMC.

Every symbol in both fragments is checked against the tree's own Kconfig set by
`scripts/05-check-config.sh` before building, because `olddefconfig` silently
drops unknown symbols — that is how `CONFIG_ATH10K` (wrong driver for this
radio), `CONFIG_LEDS_TRIGGER_PHY0TX` (does not exist; the trigger comes from
`MAC80211_LEDS`) and `CONFIG_GPIO_MSM_V2` (removed) were caught.

## Network sharing

The stick is a USB Ethernet adapter for its host:

```
host ── USB CDC-NCM ──> usb0 = 192.168.68.1/24  (DHCP: .2–.199)
                        └─ nftables masquerade ──> stick's uplink (Wi-Fi, …)
```

* CDC-**NCM** rather than RNDIS/ECM: in-box on Linux, macOS and Windows 10+.
* `192.168.68.1` matches the OpenStick community convention, so existing
  host-side instructions keep working.
* `dnsmasq-base` (not `dnsmasq`), started by `sp970-share.service` with
  `--bind-interfaces`, so it never grabs port 53 on the uplink.
* The gadget interface name is discovered at runtime — the NCM netdev is
  usually `usb0` but that is not guaranteed, and the nft rules are rendered
  from the interface that actually appeared.
* If the stick has no uplink yet, the host still gets an address and can reach
  `192.168.68.1` — which is how you SSH in to configure Wi-Fi.

Files: [`assets/network/`](assets/network/).

### Two things real hardware taught us

**1. The Wi-Fi firmware is a naming problem, not a missing blob.** This took a
second pass to get right, and the first pass got it wrong.

`qcom_wcnss.c` requests `wcnss.mdt` (`WCNSS_FIRMWARE_NAME`), and Debian ships no
file by that name — `firmware-atheros` has no wcnss files at all. The obvious
reading is "firmware unavailable", but it is not true: `firmware-qcom-soc`
carries `qcom/apq8016/wcnss.mbn`, and **that file is a combined MDT**. Parsing
its ELF program headers shows all 12 segments inside the file
(`p_offset + p_filesz <= size`), so `qcom_mdt_bins_are_split()` returns false
and `__qcom_mdt_load()` copies each segment straight out of that one file. In
that path the driver never opens `wcnss.b00..bNN`.

So the image installs it under the requested name:

```
/lib/firmware/wcnss.mdt              <- copy of wcnss.mbn (combined MDT)
/lib/firmware/wcnss.b00..b03         <- hard links to it (no extra space)
/lib/firmware/wlan/prima/WCNSS_qcom_wlan_nv.bin
```

Doing this by filename rather than through the devicetree `firmware-name`
property is deliberate: `qcom_wcnss` reads that property from the `wcnss` node
to find the remoteproc image, and `wcn36xx` reads the *same* property from the
same node to find the WLAN NV calibration — one value cannot serve both, so a
DT override would break one of them. `WCNSS_FW_DIR=<dir>` still overrides with
vendor blobs when a board needs its own.

**2. The rootfs does not grow by itself.** The partition table is fixed before
the kernel boots, so the image must already fit the root partition — about
3.3 GiB on the stock layout. Hence the default image size is 3000 MiB, not
"4 GiB and grow later". `sp970-firstboot.sh` treats growing as best-effort and
says so, instead of pretending to fix a full disk.

### Wi-Fi is the escape hatch

The USB gadget is the thing being shared, which makes it the easiest way to
lose access: tear the gadget down and the host stops enumerating the stick.
Wi-Fi is the independent path back in, and `ssh.service` is ordered so that it
does not depend on the USB interface. That is also why the board pins a stable,
per-network MAC (`mac_addr=1`) — a changed MAC after a reflash gets rejected by
routers with MAC binding (`ASSOC-REJECT status_code=31`).

## Building

### GitHub Actions (recommended)

[`.github/workflows/build-sp970.yml`](.github/workflows/build-sp970.yml) runs on
`ubuntu-24.04-arm`, GitHub's **native arm64** runner. That matters: the Debian
userland work (debootstrap, `apt-get install`, maintainer scripts, `depmod`)
has to execute aarch64 binaries, and doing it under qemu on an x86 host is both
slow and historically rough on maintainer scripts. The kernel is cross-compiled
natively there, which is the normal supported configuration.

Trigger it from **Actions → build-sp970 → Run workflow**. Inputs: kernel version
(default `6.18.67`), Debian suite (default `trixie`), rootfs size.

Artifacts: `sp970-kernel`, `sp970-rootfs`, and `sp970-images` (boot.img +
rootfs.img + `SHA256SUMS`).

### Locally

On an arm64 Linux host, the same steps run natively:

```bash
sudo apt install build-essential bc bison flex libssl-dev libelf-dev \
  device-tree-compiler gcc-aarch64-linux-gnu debootstrap \
  e2fsprogs dosfstools rsync zstd

bash scripts/01-extract.sh 6.18.67          # fetch + unpack linux-6.18.67
bash scripts/02-prepare-tree.sh <tree>      # install the SP970 DTS + Makefile entry
bash scripts/05-check-config.sh <tree>      # verify the fragment's symbols
bash scripts/04-build-kernel.sh 6.18.67     # Image.gz + dtb -> out/

sudo debootstrap --arch=arm64 --variant=minbase \
  --components=main,contrib,non-free-firmware trixie <root> https://deb.debian.org/debian
bash scripts/06-build-rootfs.sh 6.18.67     # userland + kernel into /boot
bash scripts/07-network-share.sh            # gadget + NAT + DHCP
bash scripts/08-pack-rootfs.sh 3500         # ext4 image
bash scripts/09-pack-images.sh 6.18.67      # boot.img
```

On x86_64 the rootfs steps need `qemu-user-static` registered in binfmt_misc;
`06-build-rootfs.sh` detects a `--foreign` debootstrap tree and completes it.

`tools/mkbootimg_v0.py` is a self-contained boot-image packer (header v0) used
when `mkbootimg` is unavailable. Its output is **byte-identical** to Android's
`mkbootimg` — verified on the dev host, including two behaviours that are easy
to get wrong: a component that is absent gets address `0` in the header, and the
`id` field hashes *all three* `(blob, size)` pairs, empty ones included.

## Layout

```
dts/msm8916-sp970.dts     board device tree (mainline style, derived from msm8916-ufi.dtsi)
config/sp970.config       kernel config fragment
assets/network/           gadget script, NAT rules, dnsmasq, systemd units
scripts/                  numbered build pipeline + validation helpers
tools/mkbootimg_v0.py     boot image packer
docs/                     survey notes and decisions
```

## Attribution

The board's GPIO assignment and radio choice were taken from the OpenStick
community work — `OpenStick/linux`
(`msm8916-handsome-openstick-sp970.dts`, © HandsomeYingyan, GPL-2.0) — and
cross-checked against the 6.12 OpenWrt port in
`peterhon168/q410-sp970-openwrt`. The device tree here is a rewrite against
mainline 6.18 structure, not a copy: the old tree referenced removed nodes
(`pronto`, `msm8916-modem.dtsi`) and had to be re-expressed in terms of
`msm8916-ufi.dtsi`.
