# BaBacOS Web 入口路径改名记录（/ferro/ → /babacos/）

日期：2026-12-26
设备：ZTE G7615AV5（zte,g7615av5）
系统：BaBacOS-6.0.3（FerroOS-5.0.10 基线 + 本仓库修复），内核 7.3.10 aarch64

## 目标
管理页访问地址由 `http://192.168.1.1/ferro/` 改为 `http://192.168.1.1/babacos/`。

## 为什么不是简单改目录名
Web 静态服务不在 uhttpd，而在 Rust 守护进程 `ferro-apid`（多调用二进制 `/usr/sbin/zte-core`）：
`serve_static_www()` 里把挂载点硬编码为 `/ferro/`，并 `canonicalize(www_root + "ferro")` 作静态根。
所以只 `mv /www/ferro /www/babacos` 会直接 404 —— 必须同时改守护进程。

## 改动清单（源码）
1. `package/zte/ferro-web/Makefile`：安装目录 `$(1)/www/ferro` → `$(1)/www/babacos`。
2. `package/zte/ferro-web/files/www-root-index.html`：根跳转 `/ferro/` → `/babacos/`，标题去掉版本残留。
3. `package/zte/ferro-web/src/styles/app.css` 与 `dist/styles/app.css`：品牌图 `url(/ferro/assets/…)` → `/babacos/assets/…`。
4. `package/zte/zte-rs/crates/ferro-apid/src/server.rs`：
   - 静态挂载点 `/babacos/`，静态根 `<www_root>/babacos`；
   - 根路径 `/`、`/index.html`、`/babacos` 302 → `/babacos/`；
   - **旧 `/ferro/…` 一律 301 → `/babacos/…`（保留查询串）**，老书签不失效。
5. `package/zte/zte-rs/crates/ferro-migrate/src/steps.rs`：迁移步骤创建/检测的目录改为 `/www/babacos`（原先会在全新刷机上生成一个空 `/www/ferro`）。

未改动（属运行时品牌名而非 URL，动了会牵动 IPC 与升级保留逻辑）：`/etc/ferro/` 配置目录、`/run/ferro/apid.sock`、包名/crate 名 `ferro-apid` 等、`uhttpd proxy_prefix /api=unix:/run/ferro/apid.sock`。

## 验证（真机，热更新后在跑）
| 请求 | 结果 |
| --- | --- |
| `GET /babacos/` | 200，页面渲染正常（品牌图、路由器照片、侧栏图标全部加载） |
| `GET /babacos/styles/app.css` | 200，内含 `/babacos/assets/brand-lockup*.png` |
| `GET /babacos/assets/brand-lockup-ink.png` | 200 |
| `GET /` | 302 → `/babacos/` |
| `GET /ferro/` | 301 → `/babacos/`；`GET /ferro/?a=1` → `/babacos/?a=1` |
| `GET /api/v2/healthz` | 200（API 通道不受影响） |

热更新方式：`/usr/sbin/zte-core` 备份为 `/root/zte-core.previous`，换入新二进制后 `/etc/init.d/ferro-apid restart`；`/www/ferro` 目录已改名为 `/www/babacos`。

## 产物
`babacos-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin`（31,631,633 B，sha256 `8440cb204338abe486155c0afa84ed03c7311eeb1d87148892dca3402ca36efa`）
`babacos-zte-zx279133-zte_g7615av5-initramfs.itb`（sha256 `d5e5b3c5f24f11c842d9fcc3754e929a0b21296552d42628ab1cdcbe08fb01ba`）
两者均包含：FTTR 下行 native 1.244G 驱动修复（`zx279201.ko`，含 `GPON (1.244G US)` 路径）+ `/babacos/` 新挂载点。

## 已知遗留
- 侧栏与登录页仍显示 `BaBacOS 5.0.10`（前端静态版本串，非本次范围）。
