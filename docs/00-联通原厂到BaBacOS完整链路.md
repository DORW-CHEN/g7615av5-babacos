# 00 · 从联通原厂固件到 BaBacOS：完整刷机链路

本文补齐此前缺失的**起点段**：这台 G7615AV5 出厂跑的是**联通定制原厂固件**，中间隔了两次"换发行版"，才到现在的 BaBacOS。

> 阅读顺序建议：先看本文的「总览」和「分区视图三态」，再按需跳 `docs/01`（一次刷机手册）、`docs/11`（无 TTL 升级）。
>
> **口径澄清**：`docs/07` 早期把起点写成"厂商 FerroOS 5.0.10"，那是**上游源码树的版本标注**（`Heroicus/ZWRT-G100S-17N3` fork 自 `fxfall/ZWRT`，标注 FerroOS v5.0.10），不是设备当时跑的系统。设备真实的起点是**联通原厂 `V3.0.5P1N4`**，见阶段 A。

---

## 一、全链路总览

| 阶段 | 时间 | 起点系统 | 终点系统 | 落地手法 | 是否需要 TTL |
| :--- | :--- | :--- | :--- | :--- | :--- |
| A | 设备到手 | — | 联通原厂 `V3.0.5P1N4`（U-Boot `V3.0.5P1N2`） | — | — |
| B | 2026-12-25 16:0x | 原厂 | 原厂（只读） | 整机备份 7 分区 + 整片 256 MiB | 否 |
| C | 2026-12-25 16:12–16:21 | 原厂 | ZWRT `25.12-SNAPSHOT r38569` | ZWRT 仓库**模式 [3] 传统两阶段直刷**：写 `mtd8` initramfs → 改 U-Boot env → 内存系统里 `ubiformat` + `sysupgrade -n` | 否（TTL 仅兜底） |
| D | 2026-12-25 晚间 | ZWRT | 自编 **FerroOS 25.12.6**（`r0-ac4beb8`，内核 7.3.10） | 运行系统里 `sysupgrade -n`（跨发行版，不保留配置） | 否 |
| E | 2026-12-26 | FerroOS 6.0.3 | 修 FTTR 下行 → 改名 **BaBacOS** → 两次刷挂、两次 initramfs 救回 → **v8 一次过** | u-boot TFTP 拉 initramfs + `flash-g7615av5.sh` 整段重写 | 否（救砖时用过） |
| F | 2026-12-30 | BaBacOS v8 | **v12 → v13**（当前） | 补丁固化进 rootfs，运行系统里 `sysupgrade` 一条命令 | **完全不需要**（拔掉 CH340 实测） |

一句话概括因果：**原厂 U-Boot 只认自己的 `zxboot` 那套 15 项分区表，必须先借 ZWRT 的安装器把 U-Boot env 换成 9 项、并把 FIT 启动路径打通；换成 OpenWrt 系分区布局之后，才轮到 FerroOS/BaBacOS 的 sysupgrade 与 initramfs 流程。**

---

## 二、阶段 A：原厂联通固件的底子

| 项 | 实测值 | 说明 |
| :--- | :--- | :--- |
| 系统版本 | 联通定制 **`V3.0.5P1N4`** | 与 ZWRT 仓库台架验证的移动版 `V3.0.6P3N3/P3N4` 不同批次 |
| U-Boot | `U-Boot V3.0.5P1N2 20240309165754`（`versioninfo`，从 `mtd1` 的 `0x280000` 解出，CRC32 `0xea211bfb` 通过） | 不在 ZWRT 的已验证白名单（仅 `V3.0.6P1N6`）内，实测可用 |
| `bootcmd` / `bootdelay` | `zxboot` / `1` | 没有 TFTP/u-boot 手动控制的常用命令集，`bootdelay=1`，窗口极短 |
| 访问方式 | telnet `root` / `12345` | 原厂**没有 `dd`**（`which dd` 为空），备份必须换工具 |
| 光口状态 | `onu_state=O1`、`rx_los=1`（无光） | 刷机全程拔光纤 |

原厂 15 项 `mtdparts`（本机真实值，**不是** README 里含 `osgi1/osgi2` 的移动版）：

```
mtdparts=spi-nand0:256m@0x0(whole flash),3m@0x0(u-boot),2m@0x300000(others),
2m@0x500000(parameter tags),2m@0x700000(wlan),8m@0x900000(usercfg),
6m@0x1100000(preplugin),48m@0x1700000(kernel1),48m@0x4700000(kernel2),
16m@0x7700000(framework),16m@0x8700000(framework1),104m@0x9700000(plugin_data),
48m@0x1700000(rootfs1),48m@0x4700000(rootfs2),
```

三处必须记住的差异：

1. **`mtd6` 在原厂叫 `preplugin`**（6 MiB @0x1100000，只读挂 `/usr/tmp`，联通插件区）；ZWRT 把它改名 `middle`，位置大小不变。
2. **`rootfs1/rootfs2` 与 `kernel1/kernel2` 是同段物理地址的两个视图**（`0x1700000`、`0x4700000`），所以分区大小相加超过 256 MiB 属正常，不是备份出错。
3. **活动系统在哪个槽不固定，必须现场读 `/proc/cmdline` 判定**：备份那次是 `root=/dev/mtdblock12`（活动在 kernel1，`mtd8`/kernel2 空闲）；2026-12-30 回原厂后重刷时读到的却是 `root=/dev/mtdblock13`（活动在 kernel2，空闲槽变成 `mtd7`/kernel1 @`0x1700000`）。同一个恢复包、同一台机器、两次开机落到不同槽是正常的（原厂 A/B 槽会随升级/回滚切换）。所以脚本按 cmdline 自动选空闲槽，**不要硬编码 `mtd8`**，写之前必须现场确认。

---

## 二·五、同期另一台：G7615V5（联通版）——判定不可刷

2026-12-25 同一天还有一份**只读采集**记录（`G7615V5-ZWRT刷机评估与备份清单.md`，16:18 生成），对象是**另一台**联通机器：

| 项 | 实测值 |
| :--- | :--- |
| 主机名 / 板型 | `G7615V5`（不是 `G7615AV5`） |
| 软件版本 | `V3.0.5P1N26`（`/proc/csp/softVersion`） |
| BOOT 版本 | `V3.0.5P1N13`（`/proc/csp/bootVersion`） |
| 内核 | `5.4.196 #6 SMP aarch64`（2024-07-27 构建） |
| 设备树 compatible | `zte,133` |
| 硬件版本 | `V2.0` |
| CSP 平台 | `CSP_VERSION V3.0.02U01T02` |
| 上行模式 | `XGPON`，`WANTYPE=36` |
| SN / GPONSN / MAC1 | 已脱敏（备份中含原文，不入库） |
| 分区 | 14 项：`mtd6 preplugin`、`mtd9 framework`、`mtd10 framework1`、`mtd12 rootfs1`、`mtd13 rootfs2` |

**结论：不能套用本仓库流程。** 三条硬差异：

1. 板型标识是 `G7615V5`，本仓库与 ZWRT 仓库支持的 `G7615AV5`（`vid=104`）不一致；
2. `mtd9/mtd10` 是 `framework/framework1`，而 AV5 是 `osgi1/osgi2`；V5 还多出 `rootfs1/rootfs2`（mtd12/13）；
3. `mtd6` 同样是 `preplugin`，但**模式 [1]/[2] 会在校验之前先往 `mtd6` 写 BootWeb**，那一写就毁掉原厂插件分区 —— 所以"反正脚本会拦住"这个心态在模式 1/2 上是错的。

这台机器当时只做了只读评估，**没有写入任何数据**。本文后续所有内容（阶段 B 起）都只针对 `G7615AV5`。

---

## 三、阶段 B：整机备份（唯一可回原厂的依据）

目录：`chats\2026-12-25\new-chat\G7615AV5-整机备份\`

| 文件 | 大小 | SHA-256 |
| :--- | :--- | :--- |
| `mtd0_whole_flash.bin` | 268,435,456 B（256 MiB 整片） | `8565633291f6ad71462a60c3971d60b23b3c1e5af03d206f37984dbdf9f9917c` |
| `mtd1_u-boot.bin` | 3,145,728 B | `863890c7207ed5a4606007fa3bfb3d9ce2199b942cac10201f240c62b0f307e0` |
| `mtd2_others.bin` | 2,097,152 B | `afe29890940a8ed6b5cf2edcaac39727ba7f3be399c6c82d0667da72af86dd22` |
| `mtd3_parameter_tags.bin` | 2,097,152 B | `1fedc33912e955305b999ac1c422a1ea326cdf6cb83cc8e947fd21dafd759735` |
| `mtd4_wlan.bin` | 2,097,152 B | `eaf562cbc5398fd762f6351cfa3ea9362a4c452eff8ff8ef63ebc6379aee2660` |
| `mtd5_usercfg.bin` | 8,388,608 B | `3390c26c18b468c3834345bd94a7dafe034798977cd848efcabfa78693681cea` |
| `mtd6_preplugin.bin` | 6,291,456 B | `a7b92bbb27a4ccd8dd6995821ce8d18fcdea01681278326d241f42245c9adff8` |
| `rollback\u_boot_env_orig.bin` | 131,072 B | `0026e844c9f7e8df1eb94f83e44ad8bb346a6e7f070c98e36455b66c5eef11ba` |
| `meta\*` | 8 个文本 | `/proc/mtd`、`/proc/cmdline`、`setmac show`、`ubinfo -a`、`mount`、`df`、`uname` |

**通道**：因为原厂没有 `dd`，仓库的 `backup_all_mtd.py` 直接用会失败；本次改用设备自带 `mtd_debug read` 分块导出 + busybox `tftp` 主动上传（PC 侧 Python TFTP 跑在 **UDP 6969**，实测约 1 MiB/s，未动防火墙）。

**三重校验**（这套流程可复用到同款机器）：

1. 逐块双向哈希：每个 8 MiB 块设备端 `sha256sum`、PC 端再算一次，28 块（整片 32 块）全一致才落盘；
2. 交叉一致性：`mtd0_whole_flash.bin` 按地址切片与 6 个分区文件逐字节比对，`mtd1@0x0`、`mtd2@0x300000`、`mtd3@0x500000`、`mtd4@0x700000`、`mtd5@0x900000`、`mtd6@0x1100000`，6/6 吻合；
3. env 结构校验：从 `mtd1_u-boot.bin` 的 `0x280000` 解出 env，CRC32 自校验通过，能解析出 17 个变量。

> ⚠️ 这份备份含 `parameter tags`（PON SN/MAC/密钥）与 `usercfg`（超管账号、Wi-Fi、宽带参数），是回原厂的**唯一**依据，**必须另存一份到 U 盘或另一块硬盘**，且不可外传。

---

## 四、阶段 C：原厂 → ZWRT（模式 [3] 传统两阶段直刷）

仓库：`https://github.com/vhu231/ZWRT-G7615AV5`，固件版本 `v2026.12.24-77b61fe908`。

### 1. 为什么只能用模式 [3]

| 模式 | 入口 | 本机判定 | 原因 |
| :--- | :--- | :--- | :--- |
| `[1]` 备份+BootWeb+固件+验收 | `一键刷机_G7615AV5.bat` 输入 1 | **不可用** | 硬校验 `mtd6: 00600000 00020000 "middle"`，本机是 `preplugin`，必被拦（好在拦在写入之前） |
| `[2]` 只刷 BootWeb 恢复台 | `刷入BootWeb恢复台_G7615AV5.bat` | **不可用** | 同上 |
| `[3]` 传统两阶段直刷 | 脚本直接回车 | **可用** | 安全校验只查 `mtd1/mtd7/mtd8`，完全不看 `mtd6`（`flash_g7615av5.py` 第 730–735 行） |

### 2. 四个固件/工具文件（哈希与仓库 `firmware/sha256sums`、Release 清单三方一致）

| 文件 | 大小 | SHA-256 |
| :--- | :--- | :--- |
| `zwrt-…-initramfs.itb` | 18,191,548 B | `ebd2d58f81cb7506a9eb86859adf3c5e541a25de5daa7c143cb346f7026877ed` |
| `zwrt-…-squashfs-sysupgrade.bin` | 34,324,769 B | `7a286a2a3ccac784aa27abedbb2ef7625d7e87d8fb264a5f367d403f6c159c34` |
| `zwrt-…-zte_g7615av5.manifest` | 13,234 B | `152ff20b06d75a680805f385fa235f09b8d8033b0f8609aae57e3d8677974abb` |
| `tools\mtd_flash_aarch64` | 333,120 B | `2333c9b370c9c6b2e2c75696b6b9d9d196b1389d5fc14814cf85fe2f1ccc4867` |

预生成两个文件放在 `G7615AV5-整机备份\flash_staging\`（可直接当 TFTP 根目录）：

- `initramfs_padded.itb` 18,192,384 B（`0x1159800`，按 2048 字节对齐补 `0xFF`）`bb13ba39…788850`
- `new_uboot_env.bin` 131,072 B，CRC32 `0x27e0c78b`，`e5bcb969…088f83`

新 env 的 `bootcmd`（保留 `; zxboot` 兜底，这是"最坏也能回落原厂"的关键）：

```
mtd read spi-nand0 0x88000000 0x1700000 0x1400000; bootm 0x88000000#config-1;
mtd read spi-nand0 0x88000000 0x4700000 0x1160000; bootm 0x88000000#config-1; zxboot
```

### 3. 执行步骤（实际跑过的那一套）

一键（脚本自己逐步校验）：

```powershell
cd "...\zwrt-work\ZWRT-G7615AV5-main"
python scripts\flash_g7615av5.py --legacy-initramfs `
  --bind-ip 192.168.1.114 `
  --telnet-user root --telnet-pass 12345 `
  --backup-dir "...\G7615AV5-整机备份" `
  --zx-recv "" --tftp-port 6969
```

模式 [3] 内部依次做 8 件事：

1. 从 `mtd1_u-boot.bin` 读 BOOT 版本 → 读 `0x280000` 处 128 KiB 原厂 env → 校验 CRC32；
2. 选槽：按 `/proc/cmdline` 取**非活动**的那一个 —— `root=/dev/mtdblock12` → 目标 `mtd8`（kernel2 @`0x4700000`）；`root=/dev/mtdblock13` → 目标 `mtd7`（kernel1 @`0x1700000`）。两种情况本机都实际跑过（前者 2026-12-25，后者 2026-12-30），不要写死 `mtd8`；
3. **写 initramfs**：`mtd_flash write /dev/mtd8 0x0 /tmp/itb.bin`，遇坏块自动跳块（本机无坏块，偏移 0）；
4. 回读 `mtd_debug read … 0x1159800` 比对 SHA-256；
5. **改 env**：`mtd_flash write /dev/mtd1 0x280000 /tmp/env.bin`（只写一个 128 KiB 擦除块，**不碰 `0x0–0x280000` 的 U-Boot 本体**），再回读校验；
6. `sync; reboot` → U-Boot 按新 `bootcmd` 进 ZWRT 内存系统（SSH 22）；
7. 内存系统里 `ubidetach -m 7; ubiformat /dev/mtd7 -y; sysupgrade -n /tmp/sysupgrade.bin`；
8. 等 ZWRT 正式系统上线，跑 `zwrt-ppu-selftest --quick`。

两条高危命令的前置条件（缺一条都不要按）：

- 写目标槽（下表以 `mtd8`/kernel2 举例；若 `cmdline` 是 `root=/dev/mtdblock13`，这里全部换成 `mtd7`/kernel1 @`0x1700000`）：`/proc/mtd` 里目标名与地址对得上；`/proc/cmdline` 指向**另一个**槽；`/tmp/itb.bin` 哈希 = `bb13ba39…`；目标槽前 4 个擦除块 `bad_blocks=0`。成功标志 `MTD_FLASH_OK:`。
- 写 env：上一步与回读校验都通过；`env.bin` 哈希 = `e5bcb969…`；原厂 env 备份在手且已另存；TTL 线已备；确认不断电。

### 4. 实测时间线（2026-12-25）

| 时间 | 动作 | 结果 |
| :--- | :--- | :--- |
| 16:0x | 整机备份 7 分区 | 7/7 哈希一致，6 区域切片交叉比对吻合 |
| 16:12 | 前置校验 4 项 + 三段文件传输 | 全通过，initramfs 17 s 传完，三段哈希全对 |
| 16:14 | 🔴 写 `mtd8` | `MTD_FLASH_OK: 18192384 bytes written & verified` |
| 16:15 | 回读 `mtd8` | `bb13ba39…788850` 一致 |
| 16:15 | 🔴 写 `mtd1` env @0x280000 | `MTD_FLASH_OK: 131072 bytes written & verified` |
| 16:16 | 回读 env | `e5bcb969…088f83` 一致 |
| 16:16 | `sync; reboot` | **43 秒**后内存系统 SSH 上线 |
| 16:17 | 内存系统自检 | `board_name=zte,g7615av5`、`sysupgrade` 存在、`/tmp` 202.8 MiB |
| 16:18 | 上传 sysupgrade.bin（34.3 MB） | 哈希一致 |
| 16:19 | 🔴 `ubidetach -m 7; ubiformat /dev/mtd7 -y` | 1736 个擦除块格式化到 100%，坏块 0 |
| 16:20 | 🔴 `sysupgrade -n` | 写入完成，**88 秒**后 ZWRT 正式系统上线 |
| 16:21 | 冷重启验证 | `uptime` 归零，系统自主从 Flash 启动 |

验收数据：`board_name=zte,g7615av5`；内核 `Linux ZWRT 7.3.10 #0 SMP PREEMPT Thu Dec 24 08:20:35 2026 aarch64`；版本 `ZWRT 25.12-SNAPSHOT r38569+1267-7e5ef9ddf2`；分区 9 项（`u-boot / others / parameter tags / wlan / usercfg / middle / kernel 16M / ubi 217M`）；UBI `rootfs 25.5 MiB` + `rootfs_data 179.3 MiB`；`/overlay 163.7 MiB`（可用 158.9）；自检 `PASS=8 FAIL=0 SKIP=2`。

### 5. 这一步留下的五条经验

1. **ZWRT 的分区编号比原厂整体前移 1 位**：原厂有 `whole flash` 占 mtd0，ZWRT 没有，所以 ZWRT 里 `mtd6=kernel`、`mtd7=ubi`。**不要拿原厂 mtd 编号去套 ZWRT**。
2. `mtd6` 从 `preplugin` 改名 `middle` 不影响启动（实测无异常）。
3. 模式 [3] 的校验确实不看 `mtd6`，`preplugin` 状态直接通过。
4. 联通 `U-Boot V3.0.5P1N2` **确实支持 `mtd read` + `bootm …#config-1`**：第一段从 `0x1700000` 读取失败后，成功回落到 `0x4700000` 的 initramfs —— 这条"未验证 BOOT 版本"的兜底链路在本机有效。
5. `sysupgrade` 会打印 `Command failed: ubus call system sysupgrade … (Connection failed)`，那是它主动关掉所有 shell 会话造成的，**不是失败**；判据是 60–90 秒后新系统自己上线。

### 6. 原厂系统在此彻底消失

`ubiformat /dev/mtd7` 擦掉的是 `framework / framework1 / plugin_data / rootfs1 / rootfs2` 的全部内容。**原厂系统只能靠阶段 B 的备份恢复**，不是"还能回落"。

---

## 五、阶段 D：ZWRT → 自编 FerroOS 25.12.6

- 源码：`Heroicus/ZWRT-G100S-17N3`（fork 自 `fxfall/ZWRT`，标注 FerroOS v5.0.10），编译 commit `959de2e67ce865d06104ecdb56caa734c342a9a5`
- 编译机：WSL2 / Ubuntu 24.04.5 / 16 核 / 62 GB；产物 `aarch64_cortex-a53` / musl / GCC 14.3.0
- 内核 `Linux 7.3.10 #0 SMP PREEMPT Fri Dec 25 09:48:42 2026`；发行版 `FerroOS 25.12.6`，target `zte/zx279133`，board `zte_g7615av5`

| 产物 | 大小 | SHA-256 |
| :--- | :--- | :--- |
| `ferroos-…-squashfs-sysupgrade.bin` | 31,140,110 B | `cb4d70f3fa5cfac33788a50240ab6cb6bffed1799e6134b40d4b879fd81aaa28` |
| `ferroos-…-initramfs.itb` | 28,849,908 B | `b807d3af0c5234c7f2eafa779251610e0c18fa8ad66733e98ed1621591f71bb5` |

内部结构 `tar -tvf`：`CONTROL`（`BOARD=zte_g7615av5`）+ `kernel`（FIT 9.78 MB，`config-1`）+ `root`（squashfs 21.3 MB）。

刷法（在 ZWRT 正式系统里）：

```sh
# 上传并双向校验
scp ferroos-…-squashfs-sysupgrade.bin root@192.168.1.1:/tmp/fw.bin
sha256sum /tmp/fw.bin                       # 必须 cb4d70f3…aaa28
sysupgrade -T /tmp/fw.bin && echo 预检通过    # 只校验不写盘
sysupgrade -n /tmp/fw.bin                   # 跨发行版，必须 -n，不保留配置
```

刷前核对四条：两处哈希一致；`board_name=zte,g7615av5`；`/proc/mtd` 中 `kernel=01000000`、`ubi=0d900000`；`/tmp ≥ 40 MB`（实测 202.8 MB）。

**这一版已知的功能变化**（刷前必须接受）：Web 从 LuCI 换成 `ferro-apid`；**FTTR 下联光口 `status = "disabled"` —— 挂从猫会断**（ZWRT 的 PON 驱动只做了上行 ONU，没有开源 mini-OLT 下联，这正是阶段 E 要解决的第一个问题）；`revision=unknown`；配置不保留，需要重配上网/Wi-Fi。

编译侧另踩 7 个坑（root 下编 tar、`commitcount` 产生点号导致版本非法、缺 Rust 工具链、`~REVISION` 拼进版本、`ZWRT_BUILD_ID` 取空、WSL 注入 Windows PATH、上游下载只有 10–30 KB/s 需换清华源 + aria2），逐条根因与修法记在原始方案文档里。

---

## 六、阶段 E：FerroOS 6.0.3 → BaBacOS（含两次刷挂）

这一段的细节在 `docs/02`（FTTR 下行修复）、`docs/03`（`/ferro/` → `/babacos/`）、`docs/04`（两次刷挂复盘）、`docs/07`（时间线），此处只给因果骨架：

1. **FTTR 下行**：从猫永远到不了 O5，`ploam_crc_ok` 恒 0。根因是驱动把 mini-OLT 的 SerDes 跑在 **2.488G 过采样**（A 版 `0x201d` 的 profile），而本机 `chip_id` 读作 `0xffffffff`，必须 **1.244G native**；采样率错一倍 → 每个 bit 采两次 → 没有 PLOAM 帧能过 CRC。修法是补 48 寄存器 native profile，并把 `probe`、`fttr_ctrl enable=1`、`miniolt_power=1` 三条默认路径全改 native（第三条藏在 `/etc/init.d/zte-fttrd`）。
2. **改名**：全局 BaBacOS；Web 入口 `/ferro/` → `/babacos/`，关键点是本机 Web 不是 uhttpd 而是 Rust 守护进程 `ferro-apid`，`serve_static_www()` 里硬编码 `/ferro/`，只 `mv` 目录会 404；保留 `/ferro/` → 301 带 query 透传。
3. **第一次刷挂（v6）**：运行态 `sysupgrade` 后不回。串口 `Wrong Image Format for bootm command` → `can't get kernel image!` → 回落 `0x4700000` 旧 FIT → `data abort` 循环；initramfs 里 `dd if=/dev/mtd6` 全 0x00。两个坑：`flash_erase -j`（cleanmarker 落数据区）+ `nandwrite` 缺 `-p`（FIT 9,719,124 B 非 2048 对齐）。正解 `flash_erase` + `nandwrite -p` + 写后 `head -c <len> /dev/mtd6 | sha256sum` 比对（`3a28d543…407ab`）。
4. **第二次刷挂（v7）**：改动进了 `nand.sh`，运行态 `sysupgrade` 仍然必炸 —— 走的是 `mtd write -`（stdin 写坏 kernel），接着 `ubirmvol … Resource busy` → `not enough PEBs, only 173 available`（root 涨到 174 LEB，差 1 个）。结论固化为**本板禁止运行态 sysupgrade，统一从 initramfs 整刷**。
5. **v8 一次过**：`flash-g7615av5.sh`（校验 → 写 kernel 回读比对重试 3 次 → `ubidetach/ubiformat/ubiattach/ubimkvol/ubiupdatevol` → 重建 `rootfs_data` → `sync` → `DONE`）+ 板级 `94-g7615av5-defaults`（首启自动开双频 + FTTR 主单元）。验收：`BaBacOS-6.0.3`、`/babacos/` 200、双频 AP 自动起、FTTR 双 ONU O5。

---

## 七、阶段 F：v12 / v13 无 TTL 升级（当前状态）

`docs/11` 有完整版，这里只留结论：

- 在 `/lib/upgrade/platform.sh` 里加 `zte,g7615av5` 分支 + `zte_g7615av5_do_upgrade()`：kernel 走 `flash_erase` + `nandwrite -p` + 回读 sha256（最多 3 次）；rootfs **不 detach UBI**，只 `ubiblock -r` 摘影子设备后 `ubirmvol -N rootfs` + `ubimkvol` + `ubiupdatevol`，`rootfs_data`(overlay) 完全不动。
- 空间预检：`projected = avail_eraseblocks + 旧 rootfs reserved_ebs`，只有 `projected < need` 才腾空间，否则打印 `rootfs untouched` 并安全中止 —— 这条是 v9 那次 `ubi_create_volume: cannot create volume 0, error -28`（ENOSPC，删成功建失败）变砖事故的直接修复。
- 镜像用 `mksquashfs -comp xz -b 1048576` 重压，root 21,319,680 B（168 LEB），比 174 LEB 的旧卷空间更紧一点也装得下。
- **实测**：物理拔掉 CH340（系统里已无 COM3），只靠 SSH + `curl` + `sysupgrade`，88 秒后设备自行恢复；`/babacos/` 200、root/12345 可登、`/overlay` 167.7M 保留、两卷 State OK。

---

## 八、分区视图三态对照（最容易搞错的地方）

| 地址 | 原厂（15 项） | ZWRT（9 项） | BaBacOS（8 项） |
| :--- | :--- | :--- | :--- |
| `0x0` 3M | `u-boot` | `u-boot` | `u-boot` |
| `0x300000` 2M | `others` | `others` | `mtd1` |
| `0x500000` 2M | `parameter tags` | `parameter tags` | `mtd2` |
| `0x700000` 2M | `wlan` | `wlan` | `mtd3 wlan` |
| `0x900000` 8M | `usercfg` | `usercfg` | `mtd4 usercfg` |
| `0x1100000` 6M | `preplugin` | `middle` | `mtd5 middle` |
| `0x1700000` 16M | `kernel1`（48M 视图） | `kernel` | `mtd6 kernel` |
| `0x2700000` 217M | `framework` / `framework1` / `plugin_data`（48M 视图另称 rootfs1） | `ubi` | `mtd7 ubi` |
| `0x4700000` | `kernel2` / `rootfs2` | 被并入上面的 `ubi` | 同左 |

**编号偏移**：原厂 mtd0 是 `whole flash`；ZWRT/BaBacOS 没有这一项，所以同样一块 NAND，`kernel` 在原厂是 `mtd7`，在 OpenWrt 系是 `mtd6`；`ubi/plugin_data` 在原厂是 `mtd11`，在 OpenWrt 系是 `mtd7`。

---

## 九、回滚与救砖素材（按阶段）

| 想回到 | 需要的东西 | 在哪 |
| :--- | :--- | :--- |
| 联通原厂 | `mtd0_whole_flash.bin`（整片 256 MiB）+ 原厂 env | `G7615AV5-整机备份\`；`rollback_prepare.py all/env/kernel1/kernel2/ubiarea` 按需切块 |
| ZWRT | `zwrt-…-sysupgrade.bin` + initramfs | `zwrt-work\ZWRT-G7615AV5-main\firmware\` |
| FerroOS 6.0.3（v8 之前） | `firmware/v5`、`firmware/v6`、`firmware/v7` 的 sysupgrade bin | 已归档（只归档 bin + manifest，`initramfs.itb` 未归档，救砖用 v8 那份）。三版都**不带 v13 补丁**，只能 initramfs 整刷，禁止运行态 `sysupgrade` |
| BaBacOS v8 | `firmware/v8/…sysupgrade.bin` + initramfs | 仓库 `firmware/v8/`、Release `v8-BaBacOS-6.0.3` |
| BaBacOS v13 | `firmware/v13/…sysupgrade.bin` | 仓库 `firmware/v13/`、Release `v13-BaBacOS-6.0.3` |

**原厂回滚要点**：先 `setenv bootcmd 'zxboot'` + 写回真实 `mtdparts` + `saveenv`（这一步决定能不能回到能启动的状态），再 `nand kwrite` 回写 `kernel1`/`kernel2`/`ubiarea` 数据区，最后 `sync; reboot`。顺序不能反 —— 先恢复启动参数并确认能回落，再动数据区。

**BaBacOS 救砖要点**（无 rootfs 时唯一手段）：TTL 打断 u-boot（连发 `\r`，必要时 `setenv bootdelay 10`）→ `tftpboot 0x88000000 orig.itb` + `bootm` → RAM 系统内 `ubimkvol /dev/ubi0 -N rootfs -s <原厂 LEB 数>` → `curl` 拉镜像 → `ubiupdatevol /dev/ubi0_0`。PC 侧需同时具备 `192.168.1.197` 与 `169.254.156.84`（u-boot 的 `ipaddr/serverip` 每次 reset 会丢）。

---

## 十、从零复现的完整顺序（一台全新的联通原厂 G7615AV5）

1. 拔光纤；网线插 LAN2/3/4（不要插 2.5G 的 LAN1）；PC 静态 IP 设到同网段。
2. telnet `root/12345` 登入，记录 `/proc/mtd`、`/proc/cmdline`、`vid`、坏块、`setmac show`。
3. **整机备份**（`mtd_debug` 分块 + TFTP 6969 上传，三重校验），另存一份到 U 盘。
4. 从 `mtd1_u-boot.bin` 的 `0x280000` 解原厂 env，存 `u_boot_env_orig.bin`。
5. ZWRT 模式 [3]：写 `mtd8` initramfs → 回读校验 → 写 env → 回读校验 → `reboot`。
6. 内存系统（43 s 上线）：`ubidetach -m 7; ubiformat /dev/mtd7 -y` → `sysupgrade -n /tmp/zwrt-…bin`（88 s 上线）。
7. ZWRT 验收：`board_name`、9 项分区、`/overlay ~163 MiB`、`zwrt-ppu-selftest --quick`。
8. 先配 PON（SN/LOID/模式）**再插光纤**；给 root 设密码。
9. 刷自编 FerroOS 6.0.3：`sysupgrade -T` 预检 → `sysupgrade -n`（跨发行版不保留配置）。
10. 修 FTTR 下行（native 1.244G profile 三条默认路径）、改名 `/babacos/`。
11. 从 initramfs 整刷 v8（`flash-g7615av5.sh`），按 `docs/01` 五条验收。
12. 之后一律走 v13：`curl` + `sysupgrade -v`，无需串口/ TFTP。

---

## 十·五、原厂 Web 超管侧：需要记录什么（本次未采集）

**先说清楚现状，别把这一段当资料用**：

- 本次原厂阶段**没有采集**原厂 Web 超管界面的截图、账号、菜单结构；
- `mtd5_usercfg.bin`（8 MiB）里确实存着原厂配置，但它是二进制/压缩存放，用 `strings` 扫 `admin/loid/pppoe/vlan/ssid/ponmode` 等关键词**扫不到明文**，所以**无法从备份反推出超管账号与页面设置**；
- 因此下表是**下次动手前要人工记录的清单**，不是"已知值"。谁再碰一台新的联通 G7615，建议先照着这张表填完再刷。

### 1. 采集清单（刷机前逐项截图或抄录）

| # | 项目 | 在哪看 | 为什么必须记 |
| :--- | :--- | :--- | :--- |
| 1 | Web 入口与超管账号**类型** | 浏览器打开 `http://192.168.1.1`，看登录框与页面路径 | 联通版超管账号与移动版不同，**不要照抄移动版的 `CMCCAdmin`**（ZWRT README 里给的是移动版账号）；账号密码请自己留存，不要写进仓库 |
| 2 | 软件版本 / BOOT 版本 / 硬件版本 | 设备信息页，或 `cat /proc/csp/softVersion` / `bootVersion` / `hardVersion` | 判断板型与批次（本机 AV5 是 `V3.0.5P1N4` + BOOT `V3.0.5P1N2`） |
| 3 | PON 认证参数 | 网络 → PON 设置 | SN / GPONSN / LOID / 认证密码 / PON 模式（XGPON 或 GPON）—— 刷机后必须手工重填才能注册 |
| 4 | WAN / 宽带参数 | 网络 → WAN | 连接方式（PPPoE / DHCP / 静态）、宽带账号、MTU、**VLAN ID**（含 IPTV、管理 VLAN），这些运营商侧下发，丢了很难查 |
| 5 | Wi-Fi 默认 | 无线设置 | SSID、密码、频宽、发射功率、是否开了 EasyMesh / FTTR 组网 |
| 6 | FTTR 从猫 | FTTR / 组网页 | 从猫型号、配对状态、是否已 O5（刷机后要重新组网） |
| 7 | 远程管理 | 管理 → TR-069 / ACS | ACS 地址与开关状态；刷机后这条链路消失，运营商侧可能看不到设备 |
| 8 | 其它业务 | 各页面 | 端口映射、DDNS、NTP、防火墙开关、IPv6 开关 |
| 9 | 分区与标识 | `cat /proc/mtd`、`setmac show` | 写入前唯一能证明"板型对得上"的证据；SN/MAC 脱敏后再入库 |

### 2. 为什么这张表比"记住密码"更重要

回滚到原厂靠的是**整片备份**（阶段 B），但备份只能把设备恢复到"能启动 + 参数还在"，**不能替你记住运营商给了什么 VLAN、什么 LOID**。一旦 `usercfg` 被覆盖、备份又不在手，重配宽带就会变成打电话给装维。

### 3. 入库红线

`parameter tags` / `usercfg` 里有 PON SN、MAC、密钥、宽带账号、Wi-Fi 密码。**这些只进本地备份，不进 GitHub**；文档里只写"在哪看、要看什么"，不写具体值。

---

## 十一、这份记录的证据边界

- **实测**：阶段 B 的备份哈希与交叉比对、阶段 C 的全部命令输出与时间戳（43 s / 88 s / 1736 擦除块 / 自检 PASS=8）、阶段 F 的拔串口复验（88 s 恢复）。
- **来自源码判断并被实测证实**：模式 [3] 不看 `mtd6`；联通 `U-Boot V3.0.5P1N2` 支持 `mtd read` + `bootm #config-1`。
- **未实测、仅有推理**：改装 `mtdparts` 后**回落 `zxboot` 能否正常起原厂**（本次没走到这一步，因为一次就进了 ZWRT）。真要走回滚，请以阶段 B 的整片备份为唯一依据。
- **未记录**：原厂 PON 侧的具体业务参数（宽带账号、SN 原文）未归档到仓库，只存在备份的 `parameter tags` / `usercfg` 里。

---

## 十二、2026-12-26 补记：整链重跑一遍 + v13 刷死 + v14 修好

本节是上面十节的续实测，细节见 `docs/12-v14-就地原子更新.md`。

### 1. 回联通原厂（验收通过）

- 设备 `u-boot` 本体全程未被改：`head -c 2621440 /dev/mtd0` 的 sha256 与原始 2,621,440 B 镜像一致（`99227a9c…4b0`）。ZWRT 当年只写了 `0x280000` 起的 128 KiB env。
- 回写三处：`mtd6`（kernel1 前 16 MiB）、`mtd7`（217 MiB framework/framework1/plugin_data）、`mtd0` 里的 128 KiB env。前三类参数分区**不能在 Linux 侧写**，原因见下条。
- **取证结论：`/sys/class/mtd/mtdN/flags` 里 mtd0–mtd5 = `0x0`（无 `MTD_WRITEABLE`），mtd6/mtd7 = `0x400`。** 所以 `flash_erase /dev/mtd2` 之类必然 `Permission denied (error 13)`。要写这些分区只能在 **u-boot** 里用 `mtd erase/write spi-nand0 <off> <size>`。
- 恢复后原厂起来：`softVersion V3.0.5P1N4`、`bootVersion V3.0.5P1N2`、`hardVersion V2.0`，cmdline `root=/dev/mtdblock13 ro rootfstype=jffs2 vid=104`，15 项原厂分区齐全。

### 2. 原厂 → ZWRT（模式 [3] 再跑一次，88 秒上线）

- `flash_g7615av5.py --legacy-initramfs` 的 stage1 正常：写 `/dev/mtd7 @0x0`（18,192,384 B）+ `/dev/mtd1 @0x280000`（131,072 B）后重启。
- 脚本在「等 SSH」阶段会拿错 bind-ip（自动切到 `192.168.1.22`）而超时；实际设备已在 initramfs 且 SSH 可达（root 空密码 none auth）。**用 `--stage2-only`，或手工接管 stage2**：
  ```
  scp zwrt_fw.bin → /tmp/
  ubidetach -m 7; ubiformat /dev/mtd7 -y; sysupgrade -n /tmp/zwrt_fw.bin
  ```
- 上线：`ZWRT 25.12-SNAPSHOT r38569+1267-7e5ef9ddf2`，8 项分区、overlay 163.7M。

### 3. ZWRT → BaBacOS v13（成功），再同尺寸重刷（v13 刷死）

- 跨发行版必须 `sysupgrade -n`（清掉 ZWRT 的配置与密码，shadow 会变成 `root:::`）。
- v13 起来一切正常；随后「同尺寸重刷」（`sysupgrade -v` 同一个 v13.bin）**让设备彻底起不来**：`ubiblock0_0` 只有 3968 KiB（= 32 LEB），`No filesystem could mount root` → `Kernel panic - not syncing: VFS`。
- 根因：v5 口径的补丁先 `ubirmvol` 删 rootfs(32) 再 `ubimkvol -s 21319680`(168 LEB)。当时 `rootfs_data` 占 1524 LEB、空闲只有 134，删卷后可用 166 < 168 → `ubimkvol` 报 -28 → 兜底分支用了未初始化的 `dleb`、按 32 LEB 建了个空卷。**有卷、能挂 ubiblock、里面没有 squashfs。**

### 4. 救机（TTL + initramfs，实测可用）

- u-boot 网络：`ethact` 只有 `eth0`（`eth4` → `No ethernet found`）；PHY `0x0D` 是唯一能 link 的（100M）；设备重启后 PC 的 `192.168.1.197` 常掉成 `169.254.156.84`，此时用 `ipaddr 169.254.156.85 / serverip 169.254.156.84 / netmask 255.255.0.0` 反而最稳，TFTP 2 MiB/s。
- RAM 系统里修卷三步（M1/M2/M3 全 0）+ `ubiupdatevol` 写回 root（21,319,680 B，回读 sha256 一致）→ reboot 恢复。
- **副作用（已写进 v14 的设计约束）**：`ubirsvol` 缩卷会让 UBIFS superblock 里记的 LEB 数与实际不符 → `bad LEB count: 1524 in superblock, 1518 on UBI volume` → overlay 挂不上、退化 tmpfs。**所以 v14 彻底不做 shrink。**

### 5. v14：把一次刷机做成确定性流程

- rootfs 改 `ubiupdatevol` 就地原子更新（保留配置路径），或 `ubidetach + ubiformat` 整盘重建（全新装路径）；
- kernel 最后写（启动开关），写前预检 magic / 长度，写后全量 sha256 回读 3 次重试；
- 容量不够时**明确中止**而不是删卷兜底。
- 实测：`sysupgrade -n` 与 `sysupgrade -v`（同尺寸重刷）两条都一次过，overlay 正常挂 `/dev/ubi0_1`、rootfs 仍 168 LEB、Web 200。

### 6. 传输侧的坑

31 MB 镜像用 `scp` 曾 `Broken pipe`（设备 /tmp 只落了 20 MB）并把链路带崩（ping/22/80 全断，重启才恢复）；改用设备侧 `wget` 从 PC 的 8080 拉取后稳定。以后统一 `wget`。
