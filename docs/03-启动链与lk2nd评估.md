# 启动链：lk2nd 是否值得替换

结论先说：**建议继续用 lk2nd，不替换。** 下面是依据。

---

## 1. 这块板子上 lk2nd 到底做了什么

不是"可选优化"，是三个硬需求：

| 职责 | 依据 |
|---|---|
| **填充 `/memory` 节点** | mainline `msm8916.dtsi` 的 `/memory` 是占位值 `reg = <0 0x80000000 0 0>`，注释写明「We expect the bootloader to fill in the reg」。lk2nd 的 `target/msm8916/meminfo.c` → `target_dev_tree_mem()` → `dev_tree_add_mem_info()` 从 SMEM 的 RAM 分区表填入真实范围。没有它，内核拿不到可用内存。 |
| **32 位引导加载 64 位内核的交接** | lk2nd 是 32 位 ARM 二进制（派生自高通 LK），通过 EL3 monitor 的 `scm_elexec_call()` 完成 EL2/EL1 建立后跳入 AArch64 内核 |
| **多核 bring-up** | 经 qhypstub 的 `qhypstub_set_state_aarch64()` 让各 CPU 进入同一状态 |

它还提供 fastboot，这是刷 boot/rootfs 的入口。

## 2. 候选方案对比

### 2.1 U-Boot（唯一现实的替代）

上游 U-Boot 确实支持 msm8916，且官方文档明确写了它可以取代 LK：

> U-Boot can be used as a replacement for Qualcomm's original Android bootloader
> (a fork of Little Kernel/LK). Like LK, it is installed directly into the
> `aboot` partition. Note that the U-Boot port used to be loaded as an Android
> boot image through LK. This is no longer the case, now U-Boot can replace LK
> entirely.

实测（U-Boot master，2026-12）：

| 项 | 结果 |
|---|---|
| msm8916 板级 config | 仅 `qcom_dragonboard410c_defconfig`、`qcom_dragonboard820c_defconfig` |
| 上网棒类板级（UFI/SP970/UZ801） | **没有** |
| 默认设备树 | `qcom/apq8016-sbc`（DragonBoard 410c，非本项目板子） |
| `CONFIG_TEXT_BASE` | `0x8f600000`（DragonBoard 的加载地址） |
| `CONFIG_DM_USB_GADGET` | **未启用** |
| `CONFIG_OF_LIBFDT_OVERLAY` | `=y` |

**三个关键问题：**

1. **没有对应的板级目标。** 只有 DragonBoard 410c 的配置。SP970 不是 DragonBoard，GPIO、稳压器、LED、eMMC 分区都不同。要做得自己写一个 board port。

2. **`SYS_TEXT_BASE = 0x8f600000` 是 DragonBoard 专用。** U-Boot 自己被加载到哪个物理地址由 aboot 决定，把 DragonBoard 的地址套到 SP970 上大概率直接跑飞。

3. **`DM_USB_GADGET` 没开。** 这是本项目最要命的一点 —— SP970 只有一个 USB 口，网络共享全靠 gadget。用 U-Boot 取代 lk2nd 之后，如果 gadget 在 U-Boot 阶段不可用，就没有任何接入方式（没有显示、没有网口、没有串口）。

另外 U-Boot 取代 aboot 后��`fastboot flash` 这套流程要重新验证（U-Boot 的 fastboot 实现与 LK 不同），等于把已经跑通的东西推倒重来。

### 2.2 原厂 aboot

**不可行。** 原厂 aboot 不填充 `/memory` 的 mainline 语义，也不会挑我们的 DTB（DTB 是附在 boot.img 里由 lk2nd 传给内核的）。而且原厂 aboot 锁定了只加载签名镜像。

### 2.3 直接用 mainline + UEFI/EFI stub

msm8916 没有 UEFI 固件，这条路不存在。

## 3. 结论与建议

**保持 lk2nd。** 理由按重要性排序：

1. 它现在就能用，而且已经通过了本项目需要的全部功能（填充内存、加载我们的 DTB、提供 fastboot、gadget 交给内核）。
2. 替代方案需要从零写板级 port，而唯一的高风险点是 USB gadget 不可用 —— 一旦搞错就没有救援通道，只能上 EDL。
3. 收益几乎为零：lk2nd 在启动后就把控制权交给内核了，它对运行期性能、Wi-Fi、网络共享没有任何影响。换引导器不会让板子变快或更省电。

**唯一值得考虑的时机**：如果将来需要 U-Boot 的 `extlinux.conf` 多内核引导，或者需要在引导阶段做网络启动。对当前目标（一个 Debian 主机 + USB 网卡）没有价值。

## 4. 如果确实要试，安全的做法

不要直接在唯一一块板子上刷。建议顺序：

1. **先确认现有 lk2nd 可恢复**：`fastboot flash aboot` 之前把当前 `aboot` 分区读回来（需要 root 或 lk2nd 的 shell），并验证能用一个已知可用的 `lk2nd.img` 刷回去。
2. **准备 EDL 通道**：确认能进 9008、有对应 firehose 程序。这是唯一的兜底。
3. **起一个 U-Boot board port**：以 `qcom_dragonboard410c` 为模板，改 `TEXT_BASE`、DTS、启用 `DM_USB_GADGET`，并验证 gadget 在 U-Boot 阶段能被识别。
4. **只动 aboot，一次只改一个变量**。

> 本项目不做这一步。`docs/02-刷机与首次配置.md` 第 1 节的"留退路"就是针对这种情况。

## 5. 一个容易误解的点

`lk2nd.img` 是 **32 位 ARM** 二进制，而被引导的内核是 AArch64 —— 这不是配置错误，是高通平台的软件遗产（lk2nd 派生自 Qualcomm LK，其 `arch/` 只有 `arm` 与 `x86`）。跨位宽交接由 EL3 安全监控器完成：

```c
if (IS_ARM64(kptr))
        scm_elexec_call((paddr_t)kernel, tags_phys);   /* 交给 monitor */
else
        entry(0, machtype, tags);                      /* 直接跳 32 位入口 */
```

串口会打印 `Jumping to kernel via monitor`。

## 6. 参考

- lk2nd 源码：`target/msm8916/meminfo.c`、`platform/msm_shared/dev_tree.c`、`app/aboot/aboot.c`
- U-Boot 文档：[dragonboard410c.rst](https://docs.u-boot.org/en/latest/board/qualcomm/dragonboard410c.html)
- 上游：[msm8916-mainline/lk2nd](https://github.com/msm8916-mainline/lk2nd)
