#!/bin/sh
# flash-g7615av5.sh —— ZTE G7615AV5（ZX279133 + ZX279201）一键刷机脚本
#
# 只在「initramfs 恢复系统」里执行（u-boot 里 tftpboot initramfs.itb 后 bootm 进来）。
# 不要在已跑起来的正式系统里执行：运行中的 rootfs_data 会让 ubidetach 失败。
#
# 用法：
#   ./flash-g7615av5.sh http://192.168.1.114:8080/v7.bin
#   ./flash-g7615av5.sh http://192.168.1.114:8080/v7.bin <期望的sha256>
#
# 脚本行为：写 kernel(mtd6) → 重建 UBI(rootfs + rootfs_data) → 回读校验。
# 任何一步失败都会立刻停下并打印 FAILED，不会静默留下空 kernel。

set -u

IMG_URL="${1:-}"
WANT_SHA="${2:-}"
[ -n "$IMG_URL" ] || { echo "usage: $0 <image-url-or-path> [sha256]"; exit 1; }

KERNEL_MTD=6
UBI_MTD=7
WORK=/tmp/babacos-flash

log() { echo "[flash] $*"; }
die() { echo "[flash] FAILED: $*"; exit 1; }

mkdir -p "$WORK" || die "mkdir $WORK"

# ---------- 1. 取镜像 ----------
case "$IMG_URL" in
	http://*|https://*) log "download $IMG_URL"; wget -O "$WORK/fw.bin" "$IMG_URL" || die "download";;
	*) [ "$IMG_URL" = "$WORK/fw.bin" ] || cp "$IMG_URL" "$WORK/fw.bin" || die "copy image";;
esac

GOT_SHA="$(sha256sum "$WORK/fw.bin" | cut -d' ' -f1)"
log "image sha256 = $GOT_SHA"
if [ -n "$WANT_SHA" ] && [ "$GOT_SHA" != "$WANT_SHA" ]; then
	die "sha256 mismatch (want $WANT_SHA)"
fi

# ---------- 2. 解包并自检 ----------
tar -xf "$WORK/fw.bin" -C "$WORK" || die "untar"
DIR="$WORK/sysupgrade-zte_g7615av5"
[ -f "$DIR/CONTROL" ] || die "CONTROL missing"
grep -qi "board=zte_g7615av5" "$DIR/CONTROL" || die "wrong board: $(cat "$DIR/CONTROL")"
[ -f "$DIR/kernel" ] && [ -f "$DIR/root" ] || die "kernel/root missing"

KMAGIC="$(head -c 4 "$DIR/kernel" | hexdump -v -e '4/1 "%02x"')"
[ "$KMAGIC" = "d00dfeed" ] || die "kernel is not a FIT image (magic $KMAGIC)"
KLEN="$(wc -c < "$DIR/kernel")"
RLEN="$(wc -c < "$DIR/root")"
log "kernel $KLEN bytes, root $RLEN bytes"

# root 必须装得进 UBI 可用 LEB（本机 1690 LEB × 126,976 B = 214,589,440 B），至少留 4 LEB 给 rootfs_data
UBI_AVAIL_LEB=1690
LEB=126976
RLEB=$(( (RLEN + LEB - 1) / LEB ))
[ "$RLEB" -le $(( UBI_AVAIL_LEB - 4 )) ] || die "root needs $RLEB LEB, too big for this UBI layout"
log "root occupies $RLEB LEB, rootfs_data gets $(( UBI_AVAIL_LEB - RLEB )) LEB"

# ---------- 3. 写 kernel（关键：不带 -j，必须 -p，写完回读比对） ----------
KSHA="$(sha256sum "$DIR/kernel" | cut -d' ' -f1)"
TRY=0
KOK=0
while [ "$TRY" -lt 3 ]; do
	TRY=$((TRY + 1))
	log "erase+write kernel to mtd$KERNEL_MTD (try $TRY)"
	flash_erase "/dev/mtd$KERNEL_MTD" 0 0 >/dev/null 2>&1 || { log "flash_erase failed"; continue; }
	nandwrite -p "/dev/mtd$KERNEL_MTD" "$DIR/kernel" >/dev/null 2>&1 || { log "nandwrite failed"; continue; }
	sync
	GOTK="$(head -c "$KLEN" "/dev/mtd$KERNEL_MTD" | sha256sum | cut -d' ' -f1)"
	if [ "$GOTK" = "$KSHA" ]; then KOK=1; break; fi
	log "readback mismatch: $GOTK"
done
[ "$KOK" = 1 ] || die "kernel readback verification failed after 3 tries"
log "kernel verified ok ($KSHA)"

# ---------- 4. 重建 UBI ----------
log "detach ubi (mtd$UBI_MTD)"
ubidetach -a >/dev/null 2>&1
ubidetach -m "$UBI_MTD" >/dev/null 2>&1
log "ubiformat (约 2~4 分钟)"
ubiformat "/dev/mtd$UBI_MTD" -y >/dev/null 2>&1 || die "ubiformat"
ubiattach -m "$UBI_MTD" >/dev/null 2>&1 || die "ubiattach"

log "create rootfs ($RLEB LEB)"
ubimkvol /dev/ubi0 -N rootfs -s "$RLEN" >/dev/null 2>&1 || die "ubimkvol rootfs"
log "write rootfs (约 1~2 分钟)"
ubiupdatevol /dev/ubi0_0 "$DIR/root" || die "ubiupdatevol rootfs"
ubimkvol /dev/ubi0 -N rootfs_data -m >/dev/null 2>&1 || die "ubimkvol rootfs_data"
sync

# ---------- 5. 结果 ----------
log "final state:"
ubinfo /dev/ubi0 | grep -E "Volumes count|available" || true
ubinfo /dev/ubi0 | grep -E "Volume ID" || true
head -c 4 "/dev/mtd$KERNEL_MTD" | hexdump -C

cat <<'EOF'
[flash] ===================== DONE =====================
[flash] kernel 已写入并校验一致，UBI 已重建。
[flash] 现在可以断电重启（或 reboot）。
[flash] 首次启动会自动执行 94-g7615av5-defaults：
[flash]   - 2.4G / 5G 双频 AP 默认开启（SSID OpenWrt，无密码）
[flash]   - zte_fttr.global.enabled=1、zwrt-olt.main.enabled=1，zte-fttrd 开机自启
[flash] 若这两项不是你想要的默认值，开机后自行改 uci 即可。
[flash] =================================================
EOF
