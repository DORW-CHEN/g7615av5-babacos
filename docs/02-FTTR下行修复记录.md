# G7615AV5 · BaBacOS 6.0.3 · FTTR 下行修复记录

日期：2026-12-26
设备：ZTE G7615AV5（`zte,g7615av5`，product_vid=104，ZX279133 + ZX279201，DRAM 512M / SPI NAND 256M）
固件：BaBacOS 25.12.6 / BaBacOS-6.0.3（DISTRIB_REVISION `r0-ac4beb8`，内核 7.3.10）

## 一、现象

刷入 6.0.3 后 FTTR 下行不可用。设备侧证据：

```
/usr/sbin/zte-fttrd: FTTR_BOARD_UNSUPPORTED: running DTB (zte,g7615av5)
lacks zte,companion-fttr/zte,companion-miniolt and fttr0; refusing start
```

内核侧只有 XMAC0/XMAC3 配置日志，**没有** mini-OLT SerDes 锁定日志；`ip link` 里没有 `fttr0` / `mini-olt`。

## 二、根因（两处，都在 6.0.3 合并上游时丢失/未覆盖）

### 1. DTS 丢了 4 段 FTTR 节点

对比 5.0.10（已验证可跑 FTTR）与 6.0.3 的
`target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g7615av5.dts`，
6.0.3 少了：

| 位置 | 缺失内容 | 作用 |
|---|---|---|
| `&pwm_pins` | `pins = "p0-13";` | 把 CPU `vcc0v8_a53` 调压 PWM 从 p0-9 挪到 p0-13，腾出 p0-9 |
| `&pinctrl` | `fttr_i2c_pins`（p0-8/p0-9，function=gpio） | BOB 管理 I2C 引脚复用 |
| `&{/}` | `i2c-fttr-bob`（i2c-gpio，SDA gpio0.10 / SCL gpio0.9） | UX3326S 管理通道 |
| `&zx279201` | `zte,miniolt-enable; gpio-controller; #gpio-cells; ux3326-reset-gpios = <&zx279201 6 ...>; zte,fttr-i2c` | 驱动暴露 `/dev/peripheral`、GPIO6 控 UX3326S RST_N |
| `&eth0` | `zte,companion-miniolt; zte,companion-fttr;` | 让 `zx279133-main.c` 创建 `mini-olt(0x0701)` / `fttr0(0x0702)` netdev |

两份 DTS 除上述内容外完全一致，故直接用 5.0.10 版本覆盖回 6.0.3 源码树。

### 2. UI 能力矩阵硬编码白名单没有 g7615av5

`package/zte/zte-rs/crates/zte-npu-ctl/src/fttr.rs` 的 `FttrBoardId` 只有
`g100s-17n3 / g100p-17n3-256m / g100p-17n6`，`zte,g7615av5` 落到
`Unknown` → `supported=false`，页面显示“当前机型未启用或未配备 FTTR 下行光口”。

补丁：新增 `FttrBoardId::G7615av5`（VID 104），
`from_compatible_str` 识别 `g7615av5`，
`for_board` 与 `probe_fttr_capabilities_with` 走 `build_17n3(..., 104, dt_fttr)`，
即与 G100 系列同等的 `ExperimentalUni56` 能力矩阵（同一 ZX279201 GPIO6 复位、
同一 `i2c-fttr-bob` 上 `@0x60` 的 UX3326S、同一 `mtd3 bob_ux3326s.bin` 标定）。

## 三、编译陷阱

- OpenWrt 用 stamp 判断内核是否需要重编，只改源码树 `dts` 不会触发重编。
- `cp -a` 会保留备份文件的旧 mtime，dtb 反而比 dts 新 → 必须 `touch` dts 并删掉旧 dtb，再 `make world`。

## 四、刷机：必须从 initramfs 刷

在**运行中的系统**里执行 stage2 会失败：

```
Writing from <stdin> to kernel ...
ubiblock: error!: cannot remove block device
          error 16 (Resource busy)
sysupgrade failed
```

原因是 `/` 与 `/overlay` 仍在 `ubi0_0`/`ubi0_1` 上，`nand_detach_ubi` 无法 detach；
且这次失败发生在内核卷写入中途，直接又把内核分区写坏（u-boot 报
`Wrong Image Format for bootm command` → `zxboot kernel1` Synchronous Abort → 复位循环）。

可靠流程（本次即按此恢复并刷入成功）：

1. 串口连发 `\r` 打断 u-boot autoboot，拿到 `=>`；
2. `setenv serverip 192.168.1.114`，`tftpboot 0x88000000 initramfs.itb`，`bootm 0x88000000`；
3. initramfs 里 `/` 是 tmpfs → `ubidetach` 成功；
4. 用**跳过杀进程**的 stage2（注释掉 `killall -9 telnetd/dropbear/ash` 与
   `kill_remaining TERM|KILL`，否则 procd 被杀后 30s 看门狗硬复位），
   `IMAGE=/tmp/xxx.bin SAVE_CONFIG=0 sh /tmp/s2 /tmp/xxx.bin /lib/upgrade/do_stage2`；
5. 出现 `sysupgrade successful` 后自动重启，正常进系统。

## 五、验证结果

内核日志：

```
i2c-gpio i2c-fttr-bob: using lines 522 (SDA) and 521 (SCL)
zx279133-eth: fttr0: companion FTTR downlink port registered (UNI56, 0x0702/SDT0x0c, ZFP 11316..11327)
zx279201: mini-OLT GPON-SYM (2.488G US) SerDes PLL locked (on-demand)
br-lan: port 5(fttr0) entered forwarding state
```

守护进程：

```
zte-fttrd: zx201 OLT init OK (chip_id=0xffffffff link=0x1)
zte-fttrd: upstream RX 1.244G, 2x oversampled
zte-fttrd: ux3326 loaded cal from /dev/mtdblock2 (bob_ux3326.bin) crc32=0x5d27ef98
zte-fttrd: ux3326 programmed 0x00..0x27 on /dev/i2c-1
```

`ubus call zte.fttr status`：

| 项 | 值 |
|---|---|
| hw_ready | true |
| laser_on | true（laser_guard=armed，laser_lease_ms=5000） |
| olt_tx_dbm | −2.49 dBm |
| olt_bias_ma / olt_temp_c / olt_vcc_v | 19.0 mA / 30.2 ℃ / 3.24 V |
| calibrated | true（cal_crc32=1562898328） |
| bip_errors | 0 |
| online_count | 0（暂无子光猫接入） |

页面 `#wireless/fttr` 已从“当前机型未启用…”变为完整功能面板：
下行发射 −2.49 dBm、配置开/运行中/激光已开启、在线 0/0 台、
光模块 UX3326S 已标定、BIP 0。

## 六、现场注意

- 刷机时用了 `SAVE_CONFIG=0`，配置被重置，FTTR 开关默认关闭，需要：
  `uci set zwrt-olt.main.enabled=1; uci set zte_fttr.global.enabled=1; uci commit; /etc/init.d/zte-fttrd restart`
  （本次已设置并 `commit`，落于 overlay，重启保持）。
- 待验证：接上分光器与 FTTR 从光猫后，点“重新发现从光猫”，看是否上线。
- `zte-core` 已热替换进 overlay（`/usr/sbin/zte-core`，sha256 `13a3a979…2948a8`），
  本目录 `zte-core-g7615av5-fttr` 为同一文件；下面 sysupgrade 镜像已包含该补丁。

## 七、产物

| 文件 | 说明 | sha256 |
|---|---|---|
| `babacos-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin` | 31,590,673 B，含 DTS 修复 + 板型白名单 | `6e2f555e…6757e34a` |
| `zte-core-g7615av5-fttr` | 4,792,400 B，含 g7615av5 能力矩阵的 apid | `13a3a979…5ac9948a8` |
