# 11 · 彻底去掉 TTL：sysupgrade 一条命令重刷（v13）

本篇记录「刷机全程只插网线，不用串口」的实现方式、踩过的坑，以及已在实机验证的一次过流程。

- 适用：中兴 G7615AV5（ZX279133，板型 `zte,zte_g7615av5`），已运行 BaBacOS
- 结论：`sysupgrade -v <镜像>` 即可完成 kernel + rootfs 更新，**overlay（配置、密码）不丢**，重启后自动进新系统
- 已验证镜像：`firmware/v13/babacos-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin`
  - SHA256 `95f8bbff35131bb7a77470bb190939a4d106f92f7e767dd69b1b86b686ec9d92`
  - 大小 31,047,680 B；kernel 9,719,124 B，root(squashfs) 21,319,680 B（168 LEB）

> **拔掉串口实测**：把 CH340（COM3）从光猫上拔下、系统中已无该串口设备后，仅用网线（SSH 上传 + `sysupgrade`）完成整次刷机，88 秒后设备自己回到 SSH/HTTP 正常状态，无需任何按键或串口干预。

## 1. 为什么原厂 sysupgrade 会刷挂

BaBacOS 自带的 `/lib/upgrade/platform.sh` 对 `zte,zx279133-*` 走的是 `nand_do_upgrade` 的通用分支：

- **kernel 分区**：`mtd write - "$CI_KERNPART"` 流式写入。本板 SPI-NAND 有 cleanmarker / 页对齐要求，写出来的 kernel 不是可被 u-boot 识别的裸 FIT，重启即
  `Reading 16777216 byte(s) at offset 0x01700000` → `Wrong Image Format for bootm command`。
- **rootfs 分区**：先 `ubidetach` 再重建 UBI 卷，在 stage2 的 ramfs 环境里必然失败
  `cannot re-attach ubi on mtd7`；即使跳过，写进去的 rootfs 也会出现
  `No filesystem could mount root, tried: squashfs` → `Kernel panic - not syncing: VFS`。

所以「用出厂 sysupgrade 直刷」在本板是确定性失败，实测两次都挂。

## 2. 补丁做的事（`lib/upgrade/platform.sh`）

在 `platform_do_upgrade` 的 case 中新增 `zte,g7615av5)` 分支，调用 `zte_g7615av5_do_upgrade`：

1. 从镜像 tar 解出 `kernel`、`root`，校验 kernel 是裸 FIT（magic `d00dfeed`）。
2. kernel：`flash_erase` + `nandwrite -p` 写 mtd6，然后 `head -c <klen> | sha256sum` 回读校验，最多 3 次。
3. rootfs：**不整体 detach UBI**，只 `ubiblock -r` 摘掉 `/dev/ubiblock*` 影子设备，
   然后 `ubirmvol` + `ubimkvol -s <root 长度>` + `ubiupdatevol` 原地替换 rootfs 卷。
4. `rootfs_data`（即 `/overlay`）完全不动 → 配置、密码、本补丁自身都不会丢。
5. 写完用 `dd` 读前 4 字节确认 squashfs 头 `68737173`（ASCII `hsqs`）。

补丁全文见 `scripts/pc/platform.sh.patched`（31,281 B，`sh -n` 通过）。

## 3. 三个真实的坑（都已在实机复现并修掉）

### 坑 1：分支插到了 `platform_check_image` 里
`zte,zx279133-sr1010)` 在文件里出现两次，第一版用 `replace(..., 1)` 命中了 `platform_check_image` 的 case，
结果变成「一检查镜像就开始刷机」。修正办法：用 `return 74` 作为上下文锚点，只在 `platform_do_upgrade` 里插入。

### 坑 2：`ubidetach -a` 之后立刻 `ubiattach -m 7` 必失败
日志：`g7615av5: cannot re-attach ubi on mtd7`。stage2 环境下重新 attach 不可靠。
修正办法：不 detach，只删 ubiblock 影子设备，然后原地换卷。

### 坑 3：镜像大 1 个 LEB，`ubimkvol` 报 -28，而 rootfs 已经被删了
- 重打包的 squashfs 比原厂大 160 KB（21,974,016 → 22,134,784），正好从 174 LEB 变成 175 LEB。
- UBI 剩余空间只有约 174 LEB，`ubi_create_volume: cannot create volume 0, error -28`（ENOSPC）。
- 而补丁当时是「先删 rootfs 再建」，删完没建成 → **设备 NAND 里没有 rootfs，只能 TTL 救机**。

修正措施（v4 版补丁）：

| 问题 | 修正 |
| --- | --- |
| 不先算空间就删卷 | 先算 `projected = avail + 旧 rootfs 占用 LEB`，只有 `projected < need` 才考虑腾空间（同尺寸重刷时 `projected == need`，直接放行，不再误判） |
| stage2 里没有 `ubinfo` | 几何信息全部改读 `/sys/class/ubi/ubi0/eraseblock_size`、`avail_eraseblocks`、`/sys/class/ubi/ubi0_1/reserved_ebs`（`stage2` 的 ramfs 白名单确实不含 `ubinfo`，含 `ubirsvol`） |
| 想靠 `ubirsvol` 缩 overlay | 对**已有数据**的 ubifs 卷，内核拒绝缩小（`cannot shrink rootfs_data`），只允许增大 → 不能指望这条路，必须让镜像本身装得下 |
| 创建失败没有兜底 | 失败时尝试用原尺寸重建卷，并打印 `rootfs untouched` 之类的明确信息，不再留下空 NAND |

最终能一次过，靠的是把镜像压到 **≤ 旧 rootfs 释放的 LEB 数**（168 LEB < 174 LEB）。

## 4. 镜像重打包（关键参数）

```bash
# 1) 拆出原镜像
tar -xf v8.bin
unsquashfs -d rootfs sysupgrade-zte_g7615av5/root

# 2) 放入打好补丁的 platform.sh
cp platform.sh.patched rootfs/lib/upgrade/platform.sh
chmod 755 rootfs/lib/upgrade/platform.sh

# 3) 重压 squashfs —— 块大小必须放大到 1M 才够小
mksquashfs rootfs root.new -comp xz -b 1048576 -no-xattrs -noappend -all-root

# 4) 重新打 tar（保持 sysupgrade-zte_g7615av5/{kernel,root,CONTROL} 结构）
tar -cf v13.bin sysupgrade-zte_g7615av5
```

实测各块大小对应体积：

| 块大小 | root 体积 | 占 LEB | 能否原地换卷 |
| --- | --- | --- | --- |
| 262144（原厂） | 21,974,016 | 174 | 可以（刚好用满） |
| 262144 + 补丁 | 22,134,784 | 175 | **不行（-28）** |
| 524288 | 21,684,224 | 171 | 可以 |
| 1048576 | 21,319,680 | 168 | 可以（推荐，余量最大） |

512K / 1M 块大小都已在设备上 `mount -t squashfs` 实测可挂载。

## 5. 一次过的操作步骤（全程只用网线）

PC 侧（Windows）：

```powershell
# 支持 Range 的静态文件服务，避免 31MB 镜像被截断
python scripts\pc\range_server.py
```

设备侧（SSH，root 密码按你的设定）：

```sh
# 1) 拉镜像并校验
curl -sS -C - -m 150 -o /tmp/v13.bin http://<PC 的 IP>:8080/v13.bin
sha256sum /tmp/v13.bin        # 95f8bbff35131bb7a77470bb190939a4d106f92f7e767dd69b1b86b686ec9d92

# 2) 一条命令刷机
sysupgrade -v /tmp/v13.bin
```

串口里应看到（不需要任何按键干预）：

```
g7615av5: writing kernel to mtd6 (try 1)
g7615av5: kernel verified (3a28d543…)
g7615av5: root 21319680 bytes = 168 LEB, free 0 LEB, old rootfs 174 LEB
g7615av5: creating rootfs volume (21319680 bytes)
g7615av5: writing rootfs to /dev/ubi0_0
g7615av5: rootfs squashfs header ok
g7615av5: kernel + rootfs written, overlay kept
g7615av5: Upgrade completed
```

## 6. 验收清单（重启后逐项核对）

| 项目 | 期望值 |
| --- | --- |
| `curl -o /dev/null -w '%{http_code}' http://192.168.1.1/babacos/` | `200` |
| `ssh root@192.168.1.1`（原密码） | 能登，说明 overlay 没丢 |
| `head -c 9719124 /dev/mtd6 \| sha256sum` | `3a28d543025eedd5e6bcc49971974a448a1d172960f4903bac77074d9bb407ab` |
| `ubinfo -a \| grep -E 'Name\|State'` | rootfs / rootfs_data 都是 `OK` |
| `df -h /overlay` | 仍是 ~167 MB 可用 |
| `grep -c 'projected" -lt "$need' /rom/lib/upgrade/platform.sh` | ≥ 1，说明补丁已经固化在新 rootfs 里 |
| `cat /etc/openwrt_release` | `BaBacOS 25.12.6 r0-ac4beb8` |

## 7. 变砖兜底（只在真刷挂时用）

如果设备完全没有 rootfs（例如误删卷），`sysupgrade` 无法自救，只能用串口 + TFTP：

1. 连发 `\r` 打断 u-boot（`bootdelay` 设为 10 更稳），`setenv ipaddr/serverip` 后 `tftpboot 0x88000000 <官方 initramfs.itb>`、`bootm 0x88000000`。
2. 进 RAM 系统后 `ubimkvol /dev/ubi0 -N rootfs -s <原 root 长度>`，再从镜像里 `tar -xf` 出 `root` 并 `ubiupdatevol /dev/ubi0_0` 写入。
3. 断电上电，回到正常系统。

注意：PC 的网卡需要同时有 `169.254.x` 与光猫网段地址时，u-boot 侧 ARP 才稳；u-boot 的 `ipaddr`/`serverip` 每次 reset 都会丢，需要重设。
