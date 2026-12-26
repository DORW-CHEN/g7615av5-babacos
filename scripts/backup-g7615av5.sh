#!/bin/sh
# G7615AV5 关键分区备份（mtd0..mtd5，可选 ubi）
# 用法：sh backup-g7615av5.sh [--with-ubi]
# 说明：u-boot / others / parameter tags / wlan 是设备唯一数据，刷机前必须先备份

set -u
WITH_UBI=0
[ "${1:-}" = "--with-ubi" ] && WITH_UBI=1

OUT=/tmp/backup
mkdir -p "$OUT" || exit 1

LIST="0 1 2 3 4 5"
[ "$WITH_UBI" = "1" ] && LIST="$LIST 7"

fail=0
for i in $LIST; do
    line=$(grep "^mtd$i:" /proc/mtd 2>/dev/null)
    if [ -z "$line" ]; then
        echo "SKIP mtd$i（分区不存在）"
        continue
    fi
    size_hex=$(echo "$line" | awk '{print $2}')
    name=$(echo "$line" | sed 's/.*"\(.*\)".*/\1/')
    size=$((0x$size_hex))
    file="$OUT/mtd$i-$name.bin"

    echo "==> mtd$i  \"$name\"  ${size} bytes"
    dd if="/dev/mtd$i" of="$file" bs=131072 2>/dev/null
    got=$(wc -c < "$file")
    sum=$(sha256sum "$file" | awk '{print $1}')
    if [ "$got" -ne "$size" ]; then
        echo "    FAIL: 读取 ${got} bytes，与分区表 ${size} 不符"
        fail=1
    else
        echo "    OK  sha256=$sum"
    fi
done

if [ $fail -eq 0 ]; then
    STAMP=$(date +%Y%m%d-%H%M)
    tar -czf "/tmp/backup-$STAMP.tar.gz" -C /tmp backup 2>/dev/null
    echo
    echo "备份完成：/tmp/backup-$STAMP.tar.gz"
    echo "注意：/tmp 在重启后丢失，请立刻拷到 PC（wget/scp/串口传输均可）"
else
    echo
    echo "有分区读取失败，不要继续刷机，先换线重试"
    exit 1
fi
