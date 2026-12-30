# G7615AV5 · BaBacOS（OpenWrt 6.0.3 基线）自编固件与刷机实录

中兴 **G7615AV5**（ZX279133 + ZX279201，FTTR 主光猫）上自编、自刷、自修 OpenWrt 系固件（品牌线 **BaBacOS**）的全过程记录：
从上游源码合并、FTTR 下行光口（mini-OLT）打通、Web 入口 `/ferro/` → `/babacos/` 改名，到**连刷两次刷挂、两次从 initramfs 救回**，最后收敛出一套「一次刷机就成功」的固定流程。

> **起点在哪**：这台机器的原始系统是**联通定制原厂固件 `V3.0.5P1N4`**（U-Boot `V3.0.5P1N2`），中间先换成 **ZWRT**、再换成自编 **FerroOS 6.0.3**，才到 BaBacOS。原厂 → ZWRT → FerroOS → BaBacOS → v13 的完整链路、命令、时间戳与回滚素材见 `docs/00-联通原厂到BaBacOS完整链路.md`。

> 结论先行：这台机器的坑**全在写入侧**，跟镜像内容无关。两个必踩的坑：
> ① `flash_erase -j` 会写坏 kernel 分区（cleanmarker 落数据区）；
> ② 运行系统内 `sysupgrade` 必砖（先删 rootfs 卷，`rootfs_data` 删不掉，新卷建不出来）。
> 正确姿势只有一个：**进 initramfs，用 `scripts/flash-g7615av5.sh` 整段重写**。

---

## 设备与目标

| 项 | 值 |
|---|---|
| 机型 | ZTE G7615AV5，board `zte_g7615av5`，product_vid=104 |
| 主控 | ZX279133（2×A53 @1000MHz，512MiB DDR3）+ ZX279201（mini-OLT / FTTR 下行） |
| 无线 | MT7916（2.4G ch1 / 5G ch36，HE160） |
| 存储 | SPI NAND，`mtd6 kernel` 16MiB @0x1700000，`mtd7 ubi` 217MiB @0x2700000，LEB 126,976 B |
| 系统 | BaBacOS 25.12.6（OpenWrt 6.0.3 基线，`r0-ac4beb8`），内核 7.3.10 aarch64 |
| 关键怪点 | ZX279201 的 `chip_id` 读作 `0xffffffff`（非标批次），mini-OLT SerDes 必须跑 **1.244G native**，不能按 A 版 0x201d 的 2.488G 过采样 |

## 目录

```
docs/
  00-联通原厂到BaBacOS完整链路.md ★ 全链路起点：联通原厂 V3.0.5P1N4 → ZWRT → FerroOS → BaBacOS → v13
  01-一次刷机成功手册.md      ★ 主文档：7 条失败模式、刷前自检、唯一刷机路径、验收、救砖
  02-FTTR下行修复记录.md      FTTR 下行光口（mini-OLT）从「永远不 O5」到两台从光猫在线的完整根因分析
  03-Web入口改名记录.md       /ferro/ → /babacos/ 的全链路改名（含 Rust apid 静态服务硬编码）
  04-刷机失败复盘.md          两次刷挂的时间线、串口证据与根因推导
  05-源码改动清单.md          所有改动文件、改法、为什么
  06-构建说明.md              编译环境、命令、产物校验
  07-刷机全过程时间线.md      从 5.0.10 到 v8 的七个阶段，哪一步引入了什么问题
  08-串口与TFTP环境搭建.md    COM3/网口/TFTP/HTTP/setsid/u-boot 1 秒窗口
  09-备份与救砖.md            分区表、备份命令、三级救援
  10-排障速查表.md            现象 → 含义 → 处理，全部来自真机日志
  11-无TTL-sysupgrade升级.md  ★ 彻底去掉 TTL：platform.sh 补丁 + 空间预检 + 1M 块重压，一条 sysupgrade 刷完
scripts/
  flash-g7615av5.sh           ★ initramfs 内一键刷机脚本（校验 → 写 kernel → 重建 UBI → 回读比对）
  backup-g7615av5.sh          刷机前备份 mtd0..mtd5（可选 ubi），带 sha256 与大小核对
  pc/ub_prompt.ps1            抢 u-boot 提示符（1 秒窗口）
  pc/ub_cmd.ps1               串口注入单条命令并抓回显
  pc/ttl_capture.ps1          串口被动抓取（可注入命令）
  pc/tftpd.py                 PC 侧 TFTP 服务
  pc/range_server.py          PC 侧 HTTP（支持 Range，避免 31MB 镜像截断）
  pc/platform.sh.patched      ★ 打好 zte,g7615av5 分支的 /lib/upgrade/platform.sh（无 TTL 升级核心）
patches/
  upgrade-nand-kernel-write.patch   nand.sh：去掉 flash_erase -j、nandwrite 加 -p、写后回读校验+重试
  94-g7615av5-defaults              板级 uci-defaults：首启自动开双频 WiFi + FTTR 主单元
  800-mfd-zx279201-native-gpon-us.patch  驱动：mini-OLT SerDes 1.244G native（48 寄存器 profile）
firmware/v5/                  历史版：FTTR 下行 native 1.244G 打通（从猫首次 O5）
firmware/v6/                  历史版：品牌 BaBacOS + Web 入口 /babacos/ 落地
firmware/v7/                  历史版：nand.sh 修复（去 -j、补 -p、回读校验）
firmware/v8/                  ★ 本次实测固件（sysupgrade bin / initramfs itb / manifest / SHA256SUMS）
firmware/v12/                 无 TTL 版（补丁已固化进 rootfs，1M 块，168 LEB）
firmware/v13/                 ★ 最新无 TTL 版（空间判断改为 projected < need，拔掉串口实测通过）
SHA256SUMS.txt                本次实测固件产物的校验值
```

## 无 TTL 重刷（v12，只需网线）

已有的 BaBacOS 设备升级，不再需要串口 / TFTP：

```sh
# PC：python scripts\pc\range_server.py
curl -sS -C - -m 150 -o /tmp/v13.bin http://<PC-IP>:8080/v13.bin
sha256sum /tmp/v13.bin     # 95f8bbff35131bb7a77470bb190939a4d106f92f7e767dd69b1b86b686ec9d92
sysupgrade -v /tmp/v13.bin
```

要点（详见 `docs/11`）：kernel 走 `flash_erase`+`nandwrite -p`+回读 sha256；rootfs 只摘 ubiblock 后原地换卷，`rootfs_data`(overlay) 不动；
升级前先算 `avail + 旧 rootfs 占用 LEB` 是否够放新 root，不够就安全中止而不是先删卷。

## 历史中间版本（v5 / v6 / v7）：只作证据，不要直接刷

`firmware/v5` `v6` `v7` 是归档的历史产物，**都带已知缺陷**：

- v5（`6e2f555e…`，31,590,673 B）：FTTR 下行刚打通，验证"从猫能到 O5"用；
- v6（`8440cb20…`，31,631,633 B）：品牌与 `/babacos/` 落地版 —— **第一次刷挂就发生在这一版之后的运行态 `sysupgrade`**；
- v7（`b6bb8411…`，31,703,313 B）：`nand.sh` 已修（去 `-j`、补 `-p`、回读校验），但**第二次刷挂仍发生**（`mtd write -` 写坏 kernel + `rootfs_data` 删不掉导致卷建不回来）。

三者的 rootfs 里都**没有** v13 那套 `zte_g7615av5_do_upgrade` 补丁，所以：

- ❌ 绝对不要在运行系统里 `sysupgrade` 它们（本板必砖，见 `docs/04`）；
- ✅ 只能在 initramfs 里用 `scripts/flash-g7615av5.sh` 整段重写；
- 三个版本的 `initramfs.itb` **未归档**，救砖需要 initramfs 时直接用 `firmware/v8/` 里那份（与版本无关，只负责进 RAM 系统）。

刷机请一律用 `firmware/v13`（见下节）。

## 快速开始（下次刷机，4 步）

1. PC 侧起 TFTP（放 `initramfs.itb`）与 HTTP（放 `*-sysupgrade.bin` 与 `flash-g7615av5.sh`）
2. 设备断电上电，1 秒内连打回车进 u-boot：
   ```
   setenv serverip <PC-IP>
   tftpboot 0x88000000 initramfs.itb
   bootm 0x88000000
   ```
3. 进 initramfs 后一条命令：
   ```sh
   cd /tmp && wget -O flash.sh http://<PC-IP>:8080/flash-g7615av5.sh
   setsid sh flash.sh http://<PC-IP>:8080/v8.bin <sha256> > /tmp/flash.log 2>&1 < /dev/null &
   ```
   脚本会做 board / FIT magic / UBI 容量校验，写 kernel 后**整段回读 sha256 比对**（失败重试 3 次），再重建 UBI，最后打印 `DONE`。
4. 断电重启，按 `docs/01` 第五节 5 条验收。

> 千万不要在跑起来的系统里 `sysupgrade`：本板必炸（见 `docs/04`）。

## 本次实测结果（v8，干净刷 + 断上电首启，零手工配置）

| 检查 | 结果 |
|---|---|
| 启动 | 无 `Wrong Image Format`；`mini-OLT GPON (1.244G US) SerDes PLL locked` @32.8s；`BaBacOS is ready!` |
| 版本 | `BaBacOS-6.0.3` / 内核 `7.3.10` |
| Web | `/babacos/` 200，`/` 302 → `/babacos/`，`/ferro/?a=1` 301 → `/babacos/?a=1` |
| WiFi | 开箱即 `phy0-ap0` ch1/HE20、`phy1-ap0` ch36/HE160，SSID `OpenWrt` |
| FTTR | `enabled=1 onu_mask=0x00000003 learned=6`，`FHTTC1DD1505`、`ZTEGD4D4E181` 均 O5 + OMCI 预配置 |

产物校验（`SHA256SUMS.txt`）：

```
f471846a83f85ef68525edd88a48f30ee15c33f5eb22a39bb38c1e0a4ba227cd  ...-squashfs-sysupgrade.bin
28860a5192c22608ecea7173eafedc4e6cdfc979f25bfbbb52dc9b8895266ad2  ...-initramfs.itb
```

## 说明

- 版本标签：`v8-BaBacOS-6.0.3`（即本文档对应的验收版本）。
- **Release 下载**：<https://github.com/DORW-CHEN/g7615av5-babacos/releases/tag/v8-BaBacOS-6.0.3> —— 含 sysupgrade bin（31,703,313 B）、initramfs itb（29,389,760 B）、manifest、`SHA256SUMS.txt`、`flash-g7615av5.sh`、`backup-g7615av5.sh`，六项资产的 sha256 均由 GitHub 服务端复算并与本地一致。
- 固件同时也放在仓库 `firmware/v8/` 内（便于直接 clone 取用），刷前务必校验。
- 上游：`FerroOS`（OpenWrt 6.0.3 基线）与 `Heroicus/ZWRT-G100S-17N3`；本仓库只记录**本机型**的适配、修复与刷机方法。
- 刷机有变砖风险，一切写入操作请先备份 `u-boot` / `parameter tags` / `wlan` 三个分区（设备唯一数据，见 `docs/09`），并保留 TFTP + 串口救砖能力。
