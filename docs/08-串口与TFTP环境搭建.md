# 串口 / TFTP / HTTP 环境搭建（Windows 侧）

这台机器的救砖和刷机全靠串口 + 网络引导，环境一次性搭好，后面每次刷机都省事。

## 1. 硬件与地址

| 项 | 值 |
|---|---|
| 串口 | CH340 → **COM3**，115200 8N1，无流控 |
| PC 网口 | 独立网口「以太网 3」= `192.168.1.114/24` |
| 设备 | `br-lan = 192.168.1.1/24`，u-boot `serverip` 已设为 `192.168.1.114` |
| 传输 | u-boot 阶段用 **TFTP**（UDP 69）；Linux/initramfs 阶段用 **HTTP**（8080） |

要点：
- PC 网口与家里的主网**分开**，别和上行 WAN 抢 `192.168.1.0/24`，否则 `192.168.1.1` 会指到别的路由器。
- Windows 防火墙要放行 `python.exe` 的专用网络入站，否则 u-boot `tftpboot` 一直 `T T T T`。

## 2. u-boot 阶段

`bootdelay=1`，只有 1 秒窗口。可靠做法不是"手快"，而是**先起守候进程再上电**：

```powershell
# 循环发回车抢提示符，最多等 5 分钟
.\scripts\pc\ub_prompt.ps1 -Seconds 300
# 成功时输出 GOT_PROMPT=True
```

抢到提示符后：

```
setenv serverip 192.168.1.114
setenv ipaddr 192.168.1.1
tftpboot 0x88000000 initramfs.itb
bootm 0x88000000
```

也可以直接用脚本注入单条命令并抓回显：

```powershell
.\scripts\pc\ub_cmd.ps1 -Cmd "tftpboot 0x88000000 initramfs.itb" -Wait 25
```

## 3. PC 侧两个服务

```powershell
# TFTP（根目录 C:\temp\tftp，UDP 69）—— 给 u-boot 用
python .\scripts\pc\tftpd.py

# HTTP（8080）—— 给 initramfs 里的 wget 用
python -m http.server 8080 --directory C:\temp\tftp
```

注意：`http.server` 起失败（端口被旧实例占用）时会**静默服务别的目录**，表现为「404 假象」。先查一下：

```powershell
Get-NetTCPConnection -LocalPort 8080 -State Listen
```

## 4. 进 initramfs 后

- initramfs 里**没有** `tftp` 客户端，只有 `wget` / `nc`，所以镜像用 HTTP 取。
- busybox **没有** `nohup`，长任务必须用 `setsid`，否则 PC 侧读取进程一断（SIGHUP），设备上的脚本跟着死：

```sh
cd /tmp
wget -O flash.sh http://192.168.1.114:8080/flash-g7615av5.sh
setsid sh flash.sh http://192.168.1.114:8080/v8.bin <sha256> > /tmp/flash.log 2>&1 < /dev/null &
# 之后轮询
tail -f /tmp/flash.log
```

## 5. 抓全程串口日志

```powershell
.\scripts\pc\ttl_capture.ps1 -Port COM3 -Baud 115200 -Minutes 6 -Log C:\temp\boot.log
```

刷完/救砖后留一份日志非常值钱——本次两次刷挂都是靠串口原文定性的。

## 6. 脚本清单

| 脚本 | 作用 |
|---|---|
| `scripts/pc/ub_prompt.ps1` | 循环发 `\r` 抢 u-boot 提示符，输出 `GOT_PROMPT=True/False` |
| `scripts/pc/ub_cmd.ps1` | 串口注入一条命令并抓回显 |
| `scripts/pc/ttl_capture.ps1` | 被动抓串口日志（可选定时注入命令） |
| `scripts/pc/tftpd.py` | 最小 TFTP 服务（给 u-boot 用） |
| `scripts/flash-g7615av5.sh` | **设备侧**一键刷机脚本 |
