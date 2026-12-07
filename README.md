# ImmortalWrt-OpenWRT-CI (Huasifei WH3000 Pro 8GB eMMC)

专为 **华思飞 WH3000 Pro（MediaTek MT7981B Filogic / 8GB eMMC / 1GB RAM）** 打造的车载与车库 5G/GPS 云编译项目，完整继承母版 [`RE-CS-07-HWRT`](https://github.com/bluehj777/RE-CS-07-HWRT) 的全部通用打磨成果。

本项目参考了 [VIKINGYFY/OpenWRT-CI](https://github.com/VIKINGYFY/OpenWRT-CI)、[FUjr/QModem](https://github.com/FUjr/QModem) 与 [Kodo-kakaku/luci-app-gpoint](https://github.com/Kodo-kakaku/luci-app-gpoint)，针对车载/户外 5G 模组拨号、外接 GPS 卫星定位、硬件 PWM 线性温控风扇与纯 `nftables` (`fw4`) 硬件卸载架构进行了深度定制。

---

## 一、 硬件适配与底层特性

- **目标设备**：`huasifei_wh3000-pro-emmc`（上游已包含 `SUPPORTED_DEVICES += huasifei,wh3000-pro`，支持从旧版固件直接无损升级）
- **上游源码**：`https://github.com/VIKINGYFY/immortalwrt.git`（`owrt` 分支，Linux `6.18` 内核 + OpenSSL `3.5.x`）
- **MT7981B 硬件加速与无线**：
  - **双频 WiFi 6 (`2.4G + 5G`)**：保留 `kmod-mt7915e`、`kmod-mt7981-firmware`、`mt7981-wo-firmware`（WED 无线卸载固件）与 `wpad-openssl`，默认开启 `flow_offloading=1` + `flow_offloading_hw=1`（PPE + WED 硬件卸载）
  - **NAT 与加密加速**：集成 **SONiC FullCone NAT**（`fullconenat-sonic` + `luci-app-fullconenat-sonic`）及联发科 `kmod-cryptodev` + `kmod-tls`
  - **板载硬件 PWM 线性温控风扇**：集成官方原生 JS 版 `luci-app-fancontrol` + `fancontrol`，菜单归入 **「系统 -> 风扇控制」**，默认开启温控（`45°C` 起转、`85°C` 满速，自动适配 `pwmfan`）
- **双包管理格式支持（`PKG_FMT`）**：
  - 手动触发构建时可自由选择输出 **`ipk`（默认，`opkg`）**、**`apk`（`apk-tools`）** 或 **`both`（双机并行同时构建 IPK 与 APK 两套固件及独立缓存）**

---

## 二、 5G 模组全家桶与 GPS 卫星定位（开箱即用 `=y`）

- **现代原生 JS 版 QModem 套件**：
  - 内置 `luci-app-qmodem-next`（首页 SIM 卡信号卡片、短信收发与 `sms-forwarder-next`）+ `luci-app-qmodem-monitor`（断网自愈重拨）+ `luci-app-qmodem-ttlfw4`（`fw4/nftables` 原生改 TTL 防热点检测）；多线均衡 `luci-app-qmodem-uplink` 编译为 `=m` 备用
  - **板级槽位修复**：修补上游 `03_qmodem` 兼容 `huasifei,wh3000-pro-emmc` 新板名，开机自动绑定 M.2 USB 3.0 槽位（`usb 2-1.4`）与硬件断电复位脚（`gpio modem_power`）
  - **跨品牌全驱动通吃**：在完美适配移远 `RM500Q-GL` / `RM520N-GL`（`kmod-qmi_wwan_q` + `quectel-CM-5G-M` + `QFirehose`）的同时，内置广和通（`kmod-qmi_wwan_f`）、芯讯通（`kmod-qmi_wwan_s`）、联发科 `T7xx`、展锐 `ttyACM`/`serial-simple` 及标准 `QMI / MBIM / NCM / ECM / RNDIS` 驱动，日后更换其他品牌 USB 模式 M.2 5G 卡亦可即插即用
- **GPS 卫星定位（GPoint + GPSD）**：
  - 内置 `luci-app-gpoint` + `gpsd` + `gpsd-clients`，补齐完整简体中文汉化（菜单：**「服务 -> GPS 定位」**），默认东八区时区，国内地图静态资源优化
  - 解除原版模组 VID:PID 硬编码锁死，永久开放「通用 NMEA / GPSD 设备」与全串口下拉列表
  - 在 QModem 中文快捷 AT 指令库内置 **移远开启 GPS (`AT+QGPS=1`)** 与 **上电自动开启 GPS (`AT+QGPSCFG="autogps",1`)** 快捷按钮

---

## 三、 系统预设与软件包分层

- **基础管理信息**：
  - 管理地址：`http://192.168.88.1` 或 `https://192.168.88.1`（HTTP 80 / HTTPS 443 双栈监听不强制跳转，RSA 2048 自签名证书，放行私网访问）
  - 主机名 / 密码：`HWRT` / 无初始密码
  - 默认双频 WiFi：**`HWRT-2G`** 与 **`HWRT-5G`**（密码均为 `12345678`，国家码 `CN`）
- **体验与通用打磨（100% 继承母版）**：
  - Argon `openwrt-25.12` 蓝紫主题（空白登录背景 + 清爽登录页脚 + 后台右下角保留 Lua 兼容提示）
  - 「重启」提级至一级主菜单（「退出」正上方）；`ttyd` 默认关闭按需网页开启；UPnP 默认启用+上下行速率置 0；Tailscale 注入 `TS_DEBUG_DISABLE_SRC_VALID_MARK=1` 并默认勾选禁用防火墙配置（`disable_fw_config='1'` / `--netfilter-mode=off`）防局域网与大内网 CGNAT 环境下本机透明代理断流；关闭 DNS 重绑定保护；网络诊断默认 `www.baidu.com`；HomeProxy 连通性测试精简为百度与 Google；菜单规范命名（`frp Client`/`frp客户端`、`WOL Ultra`/`网络唤醒`）
- **外挂存储增强 (`=y`)**：
  - 内置 `Samba4` + `wsdd2`、`automount`、`ntfs3-mount`、`kmod-fs-ntfs3`、`kmod-fs-f2fs`、`f2fsck`、`mkf2fs`、`exfat` 与完整 USB 3.0 存储驱动，适配外接 64GB USB 移动存储
- **自建镜像源隐私保护与官方补充源**：
  - 公开仓库与固件内置占位域名 `https://xxx.xxxx.xxx/mirror/open/Immortalwrt/snapshots`；刷机后在 SSH 执行 **`set-mirror <您的真实域名>`** 即可一键切换（自动兼容 `opkg` 与 `apk`）
  - `APK` 固件自动配置官方稳定版 `packages-25.12` 纯用户态补充源；`IPK` 固件在 `customfeeds.conf` 预置带注释的 `packages-24.10` 补充源备忘

---

## 四、 GitHub Actions 工作流说明（全手动触发）

本项目所有工作流均已关闭 `schedule/cron` 定时计划，统一采用手动按需触发：

| 工作流名称 | 文件路径 | 用途与触发时机 |
| :--- | :--- | :--- |
| **`MTK-ALL`** | `.github/workflows/MTK-ALL.yml` | **主力正式固件编译入口**：手动选择 `ipk` / `apk` / `both` 编译并自动发布 GitHub Releases |
| **`WRT-TEST`** | `.github/workflows/WRT-TEST.yml` | **配置核验与排错入口**：默认勾选 `TEST=true`，约 3~5 分钟快速生成并导出最终 `.config` |
| **`WRT-CORE`** | `.github/workflows/WRT-CORE.yml` | **公用编译核心流水线**：供上述入口内部调用（含宿主 Rust/Go/LLVM 加速与独立缓存世代轮替） |
| **`Auto-Clean`** | `.github/workflows/Auto-Clean.yml` | **旧版本清理**：手动触发清理过期 Releases（保留最新 9 个）与运行日志，完成后联动触发 `MTK-ALL` |
| **`Cache-Clean`** | `.github/workflows/Cache-Clean.yml` | **编译缓存清空**：仅在怀疑缓存污染、需彻底重建交叉编译工具链时手动触发 |
