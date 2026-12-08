#!/bin/bash
# ==============================================================================
# 脚本名称：Handles.sh
# 作用说明：在 feeds 安装与自定义包拉取完成后、make defconfig 之前执行源码级修补（当前目录：./wrt/）
# 涵盖内容：
#   - 100% 继承母版 15 项通用修补（IPK 冲突修复、Tailscale 防断流、Argon 美化、重启一级菜单等）
#   - 新增华思飞 WH3000 Pro 专属 4 项修补：PWM 温控风扇移至系统菜单并默认启用、QModem 板级通配符修复、
#     移远 GPS 快捷 AT 指令注入、GPoint 跨品牌通用串口解锁与全套简体中文汉化
# ==============================================================================

FEEDS_PATH="./feeds"
PACKAGE_PATH="./package"

# 通用修补包装函数：FIX <修补项名称> <守卫文件或目录路径> <修补命令...>
# 当守卫路径存在时才执行修补；若个别修补失败仅打印提示，不中断整体固件编译流程
FIX() {
	local NAME=$1
	local GUARD=$2
	shift 2

	[ -d "$GUARD" ] || [ -f "$GUARD" ] || return 0

	echo " "
	if "$@"; then
		echo "$NAME has been fixed!"
	else
		echo "$NAME fix failed; continuing!"
	fi
}

# 1. 修复上游 owrt 分支中 kmod-nft-bridge 与 kmod-nf-conntrack-bridge 重复打包 nf_conntrack_bridge.ko 的问题
# 背景：上游将 nf_conntrack_bridge.ko 拆分为独立的 kmod-nf-conntrack-bridge，但未同步移除 include/netfilter.mk 中 NFT_BRIDGE 的旧条目，
#       导致 IPK (opkg) 安装根文件系统时触发 check_data_file_clashes 文件归属冲突报错。
# 方案：移除 NFT_BRIDGE 中的重复模块条目，并让 kmod-nft-bridge 显式依赖 +kmod-nf-conntrack-bridge，兼顾无冲突打包与完整功能。
FIX_NFT_BRIDGE_CLASH() {
	local INC_NF_MK="./include/netfilter.mk"
	local PKG_NF_MK="./package/kernel/linux/modules/netfilter.mk"

	sed -i '/call nf_add,NFT_BRIDGE,CONFIG_NF_CONNTRACK_BRIDGE,/d' "$INC_NF_MK"
	sed -i '/^define KernelPackage\/nft-bridge$/,/^endef$/s/^[[:space:]]*DEPENDS:=+kmod-nft-core$/  DEPENDS:=+kmod-nft-core +kmod-nf-conntrack-bridge/' "$PKG_NF_MK"

	! grep -Fq "call nf_add,NFT_BRIDGE,CONFIG_NF_CONNTRACK_BRIDGE," "$INC_NF_MK" && \
		grep -A 6 "^define KernelPackage/nft-bridge$" "$PKG_NF_MK" | grep -Fq "+kmod-nf-conntrack-bridge"
}
if [ -f "./package/kernel/linux/modules/netfilter.mk" ] && grep -Fq "define KernelPackage/nf-conntrack-bridge" "./package/kernel/linux/modules/netfilter.mk"; then
	FIX "nft-bridge-clash" "./include/netfilter.mk" FIX_NFT_BRIDGE_CLASH
fi

# 2. 关闭 GnuTLS 的 TPM2 自动探测，避免宿主环境检测到 TSS2 库而引入未声明依赖导致编译失败
GNUTLS_FILE="$FEEDS_PATH/packages/libs/gnutls/Makefile"
if [ -f "$GNUTLS_FILE" ] && ! grep -Fq -- '--without-tpm2' "$GNUTLS_FILE"; then
	FIX "gnutls" "$GNUTLS_FILE" sed -i '/package.mk/a CONFIGURE_ARGS += --without-tpm2' "$GNUTLS_FILE"
fi

# 3. 保持 Argon 主题原生默认蓝紫色 (#5e72e4)，仅将默认登录背景图替换为自带的纯透明/空白背景
ARGON_BG_FILE=$(find "$PACKAGE_PATH" -type f -path "*/luci-theme-argon/htdocs/luci-static/argon/img/bg.webp" | head -1)
if [ -n "$ARGON_BG_FILE" ] && [ -f "$ARGON_BG_FILE" ]; then
	ARGON_DIR=$(dirname "$ARGON_BG_FILE")
	if [ -f "$ARGON_DIR/blank.png" ]; then
		FIX "theme-argon-bg" "$ARGON_BG_FILE" cp -f "$ARGON_DIR/blank.png" "$ARGON_BG_FILE"
	fi
fi

# 4. 将 WOL Ultra 从独立的“管控(control)”一级菜单移回“服务(services)”菜单下
# 目的：保持左侧一级导航栏整洁，避免多余一级菜单
WOLULTRA_MENU=$(find "$PACKAGE_PATH" -type f -path "*/luci-app-wolultra/root/usr/share/luci/menu.d/luci-app-wolultra.json" | head -1)
FIX_WOLULTRA_MENU() {
	jq 'del(."admin/control") | ."admin/services/wolultra" = ."admin/control/wolultra" | del(."admin/control/wolultra")' \
		"$WOLULTRA_MENU" > "${WOLULTRA_MENU}.tmp" && mv -f "${WOLULTRA_MENU}.tmp" "$WOLULTRA_MENU"
	jq -e 'has("admin/services/wolultra") and (has("admin/control") | not)' "$WOLULTRA_MENU" >/dev/null
}
if [ -n "$WOLULTRA_MENU" ]; then
	FIX "wolultra-menu" "$WOLULTRA_MENU" FIX_WOLULTRA_MENU
fi

# 5. 修改 natmapt 菜单位置：从“网络(network)”移至“服务(services)”（同步上游 VIKINGYFY 规范）
NATMAPT_FILE="$PACKAGE_PATH/luci-app-natmapt/root/usr/share/luci/menu.d/luci-app-natmap.json"
FIX "natmapt" "$NATMAPT_FILE" sed -i "s/network/services/g" "$NATMAPT_FILE"

# 6. 修复 Tailscale 与透明代理/科学上网共存的两项兼容性问题：
#   (1) 避免 Tailscale 启动时强行设置 net.ipv4.conf.all.src_valid_mark=1 导致局域网分流失效（tailscale#19860）
#   (2) 默认启用 disable_fw_config='1'（对应 LuCI“禁用防火墙配置”/--netfilter-mode=off），避免运营商大内网 CGNAT（100.64.0.0/10）下
#       Tailscale 的 ts-input 规则误拦截路由器本机经 HomeProxy / sing-box 透明代理重定向的流量
FIX_TAILSCALE_SRC_VALID_MARK() {
	local TS_INIT="$FEEDS_PATH/packages/net/tailscale/files/tailscale.init"
	local TS_CONF="$FEEDS_PATH/packages/net/tailscale/files/tailscale.conf"

	if [ -f "$TS_CONF" ]; then
		if ! grep -Fq "disable_src_valid_mark" "$TS_CONF"; then
			printf "\n\toption disable_src_valid_mark '1'\n" >> "$TS_CONF"
		fi
		if ! grep -Fq "disable_fw_config" "$TS_CONF"; then
			printf "\toption disable_fw_config '1'\n" >> "$TS_CONF"
		fi
	fi

	if [ -f "$TS_INIT" ] && ! grep -Fq "TS_DEBUG_DISABLE_SRC_VALID_MARK" "$TS_INIT"; then
		sed -i '/config_get fw_mode/a \  local disable_src_valid_mark\n  config_get_bool disable_src_valid_mark "settings" disable_src_valid_mark 1' "$TS_INIT"
		sed -i '/procd_append_param env TS_NO_LOGS_NO_SUPPORT=true/a \  [ "$disable_src_valid_mark" = "1" ] \&\& procd_append_param env TS_DEBUG_DISABLE_SRC_VALID_MARK=1' "$TS_INIT"
	fi
	sh -n "$TS_INIT"
}
FIX "tailscale-src-valid-mark" "$FEEDS_PATH/packages/net/tailscale/files/tailscale.init" FIX_TAILSCALE_SRC_VALID_MARK

# 7. 修复 LuCI DDNS 概览页面日志文本框无法纵向滚动查看的问题
DDNS_OVERVIEW_FILE=$(find "$PACKAGE_PATH" "$FEEDS_PATH/luci/" -type f -path "*/luci-app-ddns/htdocs/luci-static/resources/view/ddns/overview.js" 2>/dev/null | head -1)
if [ -n "$DDNS_OVERVIEW_FILE" ]; then
	FIX "ddns-log-scroll" "$DDNS_OVERVIEW_FILE" sed -i "s/'textarea', { 'style': 'width:100%;/'textarea', { 'style': 'width:100%; overflow-y:auto;/" "$DDNS_OVERVIEW_FILE"
fi

# 8. 将“重启(Reboot)”从“系统”子菜单提级至左侧一级主菜单，并排在“退出(order:999)”正上方(order:990)
# 同时为 Argon 主题侧栏补齐一级菜单项 Reboot 的图标样式，且标记 firstchild_ineligible 防止默认跳转至重启页
SYS_MENU_FILE="$FEEDS_PATH/luci/modules/luci-mod-system/root/usr/share/luci/menu.d/luci-mod-system.json"
FIX_REBOOT_MENU() {
	jq '."admin/reboot" = (."admin/system/reboot" + {"order": 990, "firstchild_ineligible": true}) | del(."admin/system/reboot")' \
		"$SYS_MENU_FILE" > "${SYS_MENU_FILE}.tmp" && mv -f "${SYS_MENU_FILE}.tmp" "$SYS_MENU_FILE"
	jq -e 'has("admin/reboot") and (has("admin/system/reboot") | not)' "$SYS_MENU_FILE" >/dev/null

	local ARGON_CSS
	ARGON_CSS=$(find "$PACKAGE_PATH" -type f -path "*/luci-theme-argon/htdocs/luci-static/argon/css/cascade.css" 2>/dev/null | head -1)
	if [ -n "$ARGON_CSS" ] && ! grep -Fq 'data-title="Reboot"' "$ARGON_CSS"; then
		cat << 'EOF' >> "$ARGON_CSS"

/* 一级主菜单“重启”项专属图标与醒目配色 */
.main .main-left .nav li a[data-title="Reboot"]::before,
.main .main-left .nav li .food[data-title="Reboot"]::before {
  content: "\e912";
  color: #f5365c;
}
EOF
	fi
}
FIX "reboot-top-menu" "$SYS_MENU_FILE" FIX_REBOOT_MENU

# 9. 将“系统 -> 终端 (ttyd)”默认设为不启动（option enable '0'），按需在网页勾选启用，提升安全性
TTYD_CONF="$FEEDS_PATH/packages/utils/ttyd/files/ttyd.config"
FIX_TTYD_DISABLE() {
	if ! grep -Eq "option[[:space:]]+enable" "$TTYD_CONF"; then
		sed -i "/^config ttyd/a \\\toption enable '0'" "$TTYD_CONF"
	else
		sed -i "s/option enable.*/option enable '0'/" "$TTYD_CONF"
	fi
	grep -Eq "option enable '0'" "$TTYD_CONF"
}
FIX "ttyd-default-disable" "$TTYD_CONF" FIX_TTYD_DISABLE

# 9.1 修复 ttyd 1.7.7 搭配 libwebsockets 5.1.0 启动绑定端口后立即退出的上游 Bug（openwrt/packages#31418 / tsl0922/ttyd#1589）
# 原理：libwebsockets 5.1 对外部 libuv 循环执行 lws_service() 仅跑一轮即返回，改为直接调用 uv_run(server->loop, UV_RUN_DEFAULT) 恢复阻塞监听
# 守卫：仅当 ttyd 版本为 1.7.7 且上游 patches 目录尚未包含 uv_run 修复补丁时才注入，避免未来上游合入修复后冲突
TTYD_PKG_DIR="$FEEDS_PATH/packages/utils/ttyd"
FIX_TTYD_LWS51() {
	local TTYD_MK="$TTYD_PKG_DIR/Makefile"
	local TTYD_PATCH_DIR="$TTYD_PKG_DIR/patches"
	local TTYD_PATCH="$TTYD_PATCH_DIR/101-fix-libwebsockets-5.1-event-loop.patch"

	grep -Fq "PKG_VERSION:=1.7.7" "$TTYD_MK" || return 0
	if [ -d "$TTYD_PATCH_DIR" ] && grep -Rqs "uv_run(server->loop, UV_RUN_DEFAULT)" "$TTYD_PATCH_DIR"; then
		return 0
	fi

	mkdir -p "$TTYD_PATCH_DIR"
	cat << 'EOF' > "$TTYD_PATCH"
--- a/src/server.c
+++ b/src/server.c
@@ -610,7 +610,7 @@ int main(int argc, char **argv) {
     uv_signal_start(&signals[i], signal_cb, sig_nums[i]);
   }
 
-  lws_service(context, 0);
+  uv_run(server->loop, UV_RUN_DEFAULT);
 
   for (int i = 0; i < sig_count; i++) {
     uv_signal_stop(&signals[i]);
EOF
	[ -s "$TTYD_PATCH" ]
}
FIX "ttyd-lws-5.1-loop" "$TTYD_PKG_DIR/Makefile" FIX_TTYD_LWS51

# 10. 优化 HomeProxy“服务状态”页连通性测试：
#   (1) 精简测试列表，仅保留“百度”和“Google”两项
#   (2) 为后端检测命令 curl 强制加上 -4，避免开启 IPv6 支持（供本机 DDNS 使用）但代理节点仅支持 IPv4 出口时页面误报失败
HP_STATUS_JS=$(find "$PACKAGE_PATH" -type f -path "*/luci-app-homeproxy/htdocs/luci-static/resources/view/homeproxy/status.js" 2>/dev/null | head -1)
HP_RPCD_UC=$(find "$PACKAGE_PATH" -type f -path "*/luci-app-homeproxy/root/usr/share/rpcd/ucode/luci.homeproxy" 2>/dev/null | head -1)
FIX_HOMEPROXY_TEST_SITES() {
	sed -i "/type: 'bilibili'/d; /type: 'jd'/d; /type: 'github'/d; /type: 'youtube'/d" "$HP_STATUS_JS"
	if [ -n "$HP_RPCD_UC" ] && [ -f "$HP_RPCD_UC" ]; then
		sed -i 's|/usr/bin/curl --location|/usr/bin/curl -4 --location|g' "$HP_RPCD_UC"
		grep -Fq '/usr/bin/curl -4 --location' "$HP_RPCD_UC"
	fi
	grep -Fq "type: 'baidu'" "$HP_STATUS_JS" && grep -Fq "type: 'google'" "$HP_STATUS_JS" && ! grep -Fq "type: 'bilibili'" "$HP_STATUS_JS"
}
if [ -n "$HP_STATUS_JS" ]; then
	FIX "homeproxy-test-sites" "$HP_STATUS_JS" FIX_HOMEPROXY_TEST_SITES
fi

# 11. 默认取消勾选 DNS“重绑定保护”(rebind_protection=0)，避免解析企业/内网私网 IP 域名时被丢弃
DHCP_CONF="./package/network/services/dnsmasq/files/dhcp.conf"
FIX "dns-rebind-off" "$DHCP_CONF" sed -i "s/option rebind_protection[[:space:]]\+1/option rebind_protection 0/" "$DHCP_CONF"

# 12. 将“网络 -> 网络诊断”中的默认测试地址（Ping / 路由追踪 / DNS 查询）统一改为 www.baidu.com
# 说明：diagnostics.js 会优先读取 UCI 配置 luci.diag.{dns,ping,route}，而该配置由 50_luci-mod-admin-full 在首次开机从 /etc/os-release 写入，
#       因此需同时修补 uci-defaults 初始化脚本与前端兜底值
DIAG_JS="$FEEDS_PATH/luci/modules/luci-mod-network/htdocs/luci-static/resources/view/network/diagnostics.js"
DIAG_UCI_DEF="$FEEDS_PATH/luci/modules/luci-mod-network/root/etc/uci-defaults/50_luci-mod-admin-full"
FIX_NETWORK_DIAG_BAIDU() {
	sed -i "s/'openwrt\.org'/'www.baidu.com'/g" "$DIAG_JS"
	if [ -f "$DIAG_UCI_DEF" ]; then
		sed -i "s/\${host:-openwrt\.org}/www.baidu.com/g" "$DIAG_UCI_DEF"
		grep -Fq "set luci.diag.ping='www.baidu.com'" "$DIAG_UCI_DEF"
	fi
	grep -Fq "'www.baidu.com'" "$DIAG_JS"
}
FIX "network-diag-baidu" "$DIAG_JS" FIX_NETWORK_DIAG_BAIDU

# 13. 默认启用 UPnP IGD & PCP/NAT-PMP 服务，并将通告上下行速率置 0（自动读取真实 WAN 速率），一套配置通吃公网与大内网拨号
UPNP_CONF=$(find "$PACKAGE_PATH" "$FEEDS_PATH/packages/" -type f -path "*/miniupnpd/files/upnpd.config" 2>/dev/null | head -1)
FIX_UPNP_DEFAULTS() {
	sed -i \
		-e 's/option enabled[[:space:]]\+0/option enabled\t\t1/' \
		-e 's/option download[[:space:]]\+[0-9]\+/option download\t\t0/' \
		-e 's/option upload[[:space:]]\+[0-9]\+/option upload\t\t0/' \
		"$UPNP_CONF"
	grep -Eq 'option enabled[[:space:]]+1' "$UPNP_CONF" && grep -Eq 'option download[[:space:]]+0' "$UPNP_CONF"
}
if [ -n "$UPNP_CONF" ]; then
	FIX "upnp-defaults" "$UPNP_CONF" FIX_UPNP_DEFAULTS
fi

# 14. 优化 frpc 菜单中英文名称：英文界面显示“frp Client”，中文界面显示“frp客户端”
FRPC_MENU="$FEEDS_PATH/luci/applications/luci-app-frpc/root/usr/share/luci/menu.d/luci-app-frpc.json"
FRPC_PO="$FEEDS_PATH/luci/applications/luci-app-frpc/po/zh_Hans/frpc.po"
FIX_FRPC_MENU_NAME() {
	jq '."admin/services/frp".title = "frp Client"' "$FRPC_MENU" > "${FRPC_MENU}.tmp" && mv -f "${FRPC_MENU}.tmp" "$FRPC_MENU"
	jq -e '."admin/services/frp".title == "frp Client"' "$FRPC_MENU" >/dev/null
	if [ -f "$FRPC_PO" ] && ! grep -Fq 'msgid "frp Client"' "$FRPC_PO"; then
		printf '\nmsgid "frp Client"\nmsgstr "frp客户端"\n' >> "$FRPC_PO"
	fi
}
FIX "frpc-menu-name" "$FRPC_MENU" FIX_FRPC_MENU_NAME

# 15. 将 WOL Ultra 菜单的中文翻译由“超级网络唤醒”改为“网络唤醒”（英文 WOL Ultra 保持不变）
WOLULTRA_PO=$(find "$PACKAGE_PATH" -type f -path "*/luci-app-wolultra/po/zh_Hans/wolultra.po" 2>/dev/null | head -1)
if [ -n "$WOLULTRA_PO" ]; then
	FIX "wolultra-zh-name" "$WOLULTRA_PO" sed -i 's/msgstr "超级网络唤醒"/msgstr "网络唤醒"/g' "$WOLULTRA_PO"
fi

# 16. 华思飞 WH3000 Pro 硬件 PWM 线性温控风扇定制：
#     - 将 luci-app-fancontrol 菜单从“服务”移至“系统 -> 风扇控制 (admin/system/fancontrol)”
#     - 在 fancontrol 打包安装阶段默认开启 option enabled '1'（沿用上游 45°C 起转、85°C 满速、自动探测 pwmfan 参数）
FAN_MENU="$FEEDS_PATH/luci/applications/luci-app-fancontrol/root/usr/share/luci/menu.d/luci-app-fancontrol.json"
FAN_MAKEFILE="$FEEDS_PATH/packages/utils/fancontrol/Makefile"
FIX_FANCONTROL() {
	if [ -f "$FAN_MENU" ] && jq -e 'has("admin/services/fancontrol")' "$FAN_MENU" >/dev/null; then
		jq '."admin/system/fancontrol" = ."admin/services/fancontrol" | del(."admin/services/fancontrol")' \
			"$FAN_MENU" > "${FAN_MENU}.tmp" && mv -f "${FAN_MENU}.tmp" "$FAN_MENU"
	fi
	jq -e 'has("admin/system/fancontrol") and (has("admin/services/fancontrol") | not)' "$FAN_MENU" >/dev/null

	if [ -f "$FAN_MAKEFILE" ] && ! grep -Fq "option enabled '1'" "$FAN_MAKEFILE"; then
		# shellcheck disable=SC2016
		sed -i '/fancontrol\.config \$(1)\/etc\/config\/fancontrol/a \\tsed -i "s/option enabled '\''0'\''/option enabled '\''1'\''/" $(1)/etc/config/fancontrol' "$FAN_MAKEFILE"
	fi
}
FIX "fancontrol-system-menu" "$FAN_MENU" FIX_FANCONTROL

# 17. 修复 QModem 板级文件 03_qmodem 未匹配 OpenWrt 25.12 新板名 huasifei,wh3000-pro-emmc 的问题
# 目的：开机自动绑定内部 M.2 USB 3.0 槽位 (2-1.4) 与硬件断电复位脚 (gpio modem_power)，支持任意品牌 5G 模组网页一键硬重启
QMODEM_BOARD=$(find "$PACKAGE_PATH" -type f -path "*/qmodem/files/etc/board.d/03_qmodem" 2>/dev/null | head -1)
if [ -n "$QMODEM_BOARD" ]; then
	FIX "qmodem-wh3000-pro-board" "$QMODEM_BOARD" sed -i 's/^huasifei,wh3000-pro)$/huasifei,wh3000-pro*)/' "$QMODEM_BOARD"
fi

# 18. 为 QModem 中文快捷 AT 指令库补充移远 5G 模组 GPS 卫星定位控制指令（支持开启、关闭与上电自动启动 GPS）
QMODEM_AT_ZH=$(find "$PACKAGE_PATH" -type f -path "*/qmodem/files/usr/share/qmodem/at_commands_zh.json" 2>/dev/null | head -1)
FIX_QMODEM_GPS_AT() {
	jq '
		def gps_cmds: [
			{"开启GPS定位 > AT+QGPS=1": "AT+QGPS=1"},
			{"开启上电自动GPS（断电记忆） > AT+QGPSCFG=\"autogps\",1": "AT+QGPSCFG=\"autogps\",1"},
			{"查询上电自动GPS状态 > AT+QGPSCFG=\"autogps\"": "AT+QGPSCFG=\"autogps\""},
			{"关闭GPS定位 > AT+QGPSEND": "AT+QGPSEND"}
		];
		if (.quectel.qualcomm | map(values[]) | index("AT+QGPS=1")) == null then
			.quectel.qualcomm += gps_cmds
		else . end |
		if (.quectel.general | map(values[]) | index("AT+QGPS=1")) == null then
			.quectel.general += gps_cmds
		else . end
	' "$QMODEM_AT_ZH" > "${QMODEM_AT_ZH}.tmp" && mv -f "${QMODEM_AT_ZH}.tmp" "$QMODEM_AT_ZH"
	jq -e '.quectel.qualcomm | map(values[]) | index("AT+QGPS=1") != null' "$QMODEM_AT_ZH" >/dev/null
}
if [ -n "$QMODEM_AT_ZH" ]; then
	FIX "qmodem-quectel-gps-at" "$QMODEM_AT_ZH" FIX_QMODEM_GPS_AT
fi

# 19. 深度优化 GPoint GPS 卫星定位插件：
#     - 解除 VID:PID 硬编码白名单并补齐展锐/广和通常见 5G 模组，永久开放“通用 NMEA / GPSD 设备”与全串口列表，适配未来更换任意 5G 模组
#     - 默认时区设为东八区 ("8"，对应 GPoint 内部 unix + tz*3600 算法)，并将 OpenLayers 地图静态资源切换为国内更稳定的 unpkg 源
#     - 修复 OpenWrt 25.12 新版 gpsd (list devices) 联动、gpsd.lua Socket 复用报错、gpsd 3.26.1 多行 POLL 解析与空值崩溃
#     - 内置完整简体中文翻译包，菜单显示为“服务 -> GPS 定位”
GPOINT_DIR=$(find "$PACKAGE_PATH" -maxdepth 3 -type d -name "luci-app-gpoint" 2>/dev/null | head -1)
FIX_GPOINT_ENHANCE() {
	local CBI_FILE="$GPOINT_DIR/luasrc/model/cbi/gpoint/gpoint.lua"
	local CFG_FILE="$GPOINT_DIR/root/usr/share/gpoint/lib/config.lua"
	local MAIN_FILE="$GPOINT_DIR/root/usr/share/gpoint/gpoint"
	local GPSD_LUA="$GPOINT_DIR/root/usr/share/gpoint/lib/gpsd.lua"
	local VIEW_FILE="$GPOINT_DIR/luasrc/view/gpoint/overview.htm"
	local PO_DIR="$GPOINT_DIR/po/zh_Hans"

	# 19.1 扩展 CBI 模组列表、永久允许选择任意可用串口、默认解析模式设为 GPSD、默认东八区 ("8") 与 /dev/ttyUSB1
	if [ -f "$CBI_FILE" ]; then
		python3 - "$CBI_FILE" << 'PYEOF'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

# 补充移远 RM500U 与广和通 Fibocom 常见 5G 模组 USB ID
if '2c7c:0900' not in text:
    text = text.replace(
        '["2c7c:0801"] = "RM520N",',
        '["2c7c:0801"] = "RM520N",\n        ["2c7c:0900"] = "RM500U",'
    )
if '["Fibocom"]' not in text:
    text = text.replace(
        '["USB-UART"] = {',
        '["Fibocom"] = {\n        ["2cb7:0a05"] = "FM650",\n        ["2cb7:0104"] = "FM150",\n        ["0e8d:7127"] = "FM350"\n    },\n    ["USB-UART"] = {'
    )

# 解析模式默认改为 GPSD
text = text.replace('o.default = "nmea"', 'o.default = "gpsd"')

# 默认时区设为东八区 ("8" 对应 GPoint 内部 unix + timeZone * 3600 的 UTC+8 偏移)
if 'o.default = "8"' not in text:
    text = text.replace(
        'for _, zone in pairs(timezone) do\n    o:value(zone[2], zone[1])\nend',
        'for _, zone in pairs(timezone) do\n    o:value(zone[2], zone[1])\nend\no.default = "8"'
    )

# 永久追加通用 NMEA/GPSD 设备选项，并始终枚举 /dev/tty* 串口（默认指向 /dev/ttyUSB1）
old_modem_block = '''if no_device then
    o:value('mnf', translate("-- Modems not found --"))
end

o = s:option(ListValue, "port", translate("Modem port:"), translate("Select the NMEA port of the device."))
if no_device then'''

new_modem_block = '''o:value('Generic_NMEA', translate("Generic NMEA / GPSD"))
no_device = false

if no_device then
    o:value('mnf', translate("-- Modems not found --"))
end

o = s:option(ListValue, "port", translate("Modem port:"), translate("Select the NMEA port of the device."))
o.default = "/dev/ttyUSB1"
if no_device then'''

if 'Generic_NMEA' not in text and old_modem_block in text:
    text = text.replace(old_modem_block, new_modem_block, 1)

# 补全下拉项文本翻译包裹（速度单位、是否监听局域网、围栏触发时机）
text = text.replace('o:value(0, "Kilometers per hour")', 'o:value(0, translate("Kilometers per hour"))')
text = text.replace('o:value(1, "Meters per second")', 'o:value(1, translate("Meters per second"))')
text = text.replace('o:value(0, "No")', 'o:value(0, translate("No"))')
text = text.replace('o:value(1, "Yes")', 'o:value(1, translate("Yes"))')
text = text.replace('o:value("All", "All")', 'o:value("All", translate("All"))')
text = text.replace('o:value("Coming", "Coming")', 'o:value("Coming", translate("Coming"))')
text = text.replace('o:value("Leaving", "Leaving")', 'o:value("Leaving", translate("Leaving"))')

with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PYEOF
	fi

	# 19.2 预设 /etc/config/gpoint 首次开机默认参数（GPSD 模式、东八区、/dev/ttyUSB1、127.0.0.1:2947）
	local GPOINT_UCI_DEF="$GPOINT_DIR/root/etc/uci-defaults/61_luci-app-gpoint"
	if [ -f "$GPOINT_UCI_DEF" ] && ! grep -Fq "gpoint.modem_settings.mode" "$GPOINT_UCI_DEF"; then
		cat << 'UCIEOF' > "$GPOINT_UCI_DEF"
#!/bin/sh

if [ "$PKG_UPGRADE" != "1" ]; then
	touch /etc/config/gpoint
	uci set gpoint.modem_settings=modem_settings
	uci set gpoint.modem_settings.mode='gpsd'
	uci set gpoint.modem_settings.timezone='8'
	uci set gpoint.modem_settings.port='/dev/ttyUSB1'
	uci set gpoint.modem_settings.gpsd_ip='127.0.0.1'
	uci set gpoint.modem_settings.gpsd_port='2947'
	uci set gpoint.modem_settings.gpsd_speed='0'
	uci set gpoint.modem_settings.listen_globally='0'
	uci set gpoint.server_settings=server_settings
	uci set gpoint.service_settings=service_settings
	uci commit gpoint
fi
UCIEOF
		chmod +x "$GPOINT_UCI_DEF"
	fi

	# 19.3 在 config.lua 中为广和通与通用 NMEA 设备补充无冲突启动参数
	if [ -f "$CFG_FILE" ] && ! grep -Fq "Generic_NMEA" "$CFG_FILE"; then
		python3 - "$CFG_FILE" << 'PYEOF'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

if 'GENERIC = {' not in text:
    text = text.replace(
        '    USB_UART = {',
        '    GENERIC = {\n        START = {"-"},\n        STOP = {"-"}\n    },\n    USB_UART = {'
    )
if 'Generic_NMEA' not in text:
    text = text.replace(
        '        elseif string.find(CFG.modem_settings.modem, "USB-UART") then',
        '        elseif string.find(CFG.modem_settings.modem, "Generic_NMEA") or string.find(CFG.modem_settings.modem, "Fibocom") then\n            modem.start = MODEM.GENERIC.START\n            modem.stop = MODEM.GENERIC.STOP\n        elseif string.find(CFG.modem_settings.modem, "USB-UART") then'
    )

with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PYEOF
	fi

	# 19.4 修复 gpoint 主程序适配 OpenWrt 25.12 新版 /etc/config/gpsd 的 list devices 字段
	if [ -f "$MAIN_FILE" ]; then
		sed -i 's/or gpsd\.core\.device ~= modemConfig\.gpsd_device/or (type(gpsd.core.devices) == "table" and gpsd.core.devices[1] or gpsd.core.devices) ~= modemConfig.gpsd_device/' "$MAIN_FILE"
		sed -i 's/uci:set("gpsd", "core", "device", modemConfig\.gpsd_device)/uci:delete("gpsd", "core", "device"); uci:set("gpsd", "core", "devices", { modemConfig.gpsd_device })/' "$MAIN_FILE"
	fi

	# 19.5 重写 lib/gpsd.lua：修复全局 Socket 复用报错、gpsd 3.26.1 多行 POLL 解析与静止/未定星字段空值崩溃
	if [ -f "$GPSD_LUA" ]; then
		cat << 'GPSDEOF' > "$GPSD_LUA"
-------------------------------------------------------------
-- luci-app-gpoint. Gnss information dashboard for 3G/LTE dongle.
-------------------------------------------------------------
-- Copyright 2021-2025 Vladislav Kadulin <spanky@yandex.ru>
-- Licensed to the GNU General Public License v3.0

local socket = require("socket")
local json = require("luci.jsonc")
local uci = require("luci.model.uci")
local nixio = require("nixio.fs")
local serial = require("serial")

gpsd = {}

local function createGnssForm()
    return { warning = { app = { true, "" }, gga = { true, "" }, rmc = { true, "" }, vtg = { true, "" },
                         gsa = { true, "not use" }, gp = { true, "" }, gns = { true, "not use" },
                         server = { true, "" }, locator = { true, "" } },
             gp = { hdop = '-', utc = '-', date = '-', spkm = '-', altitude = '-', unix = '-',
                    longitude = '-', latitude = '-', cog = '-', nsat = '-' },
             gga = { latitude = '-', longitude = '-', alt = '-', sat = '-' },
             vtg = { speed = '-', course_t = '-' },
             rmc = { date = '-', utc = '-' },
             gns = { longitude = '-', latitude = '-' } }
end

local function addZero(val)
    return tonumber(val) > 9 and tostring(val) or '0' .. tostring(val)
end

local function findTimeZone(time, date)
    local datetime = { year, month, day, hour, min, sec }
    local timeZone = uci:get("gpoint", "modem_settings", "timezone")

    if timeZone == nil or timeZone == "auto" then
        timeZone = 0
    end

    datetime.hour, datetime.min, datetime.sec = string.match(time, "(%d%d)(%d%d)(%d%d)")
    datetime.day, datetime.month, datetime.year = string.match(date, "(%d%d)(%d%d)(%d%d)")
    datetime.year = "20" .. datetime.year

    local unix = os.time(datetime)
    unix = unix + ((math.floor(tonumber(timeZone) * 100)) % 100) * 36
    return unix + math.floor(tonumber(timeZone)) * 3600
end

local function degreesToNmea(coord)
    local degrees = math.floor(coord)
    coord = math.abs(coord) - degrees
    local sign = coord < 0 and "-" or ""
    return sign .. string.format("%02i%02.5f", degrees, coord * 60.00)
end

local function connectToGspd(ip, port)
    local tcp = assert(socket.tcp())
    tcp:settimeout(1.0)
    local ok, e = tcp:connect(ip, port)
    if not ok then
        tcp:close()
        return { true, "GPSD connect failed: " .. tostring(e) }, nil
    end

    tcp:send('?WATCH={"enable":true,"json":true};\r\n')
    tcp:settimeout(0.4)
    for _ = 1, 6 do
        local line = tcp:receive('*l')
        if not line or string.find(line, '"class":"WATCH"') then
            break
        end
    end

    tcp:send("?POLL;\r\n")
    local poll_line = nil
    for _ = 1, 8 do
        local line = tcp:receive('*l')
        if not line then
            break
        end
        if string.find(line, '"class":"POLL"') then
            poll_line = line
            break
        end
    end
    tcp:close()

    if not poll_line then
        return { true, "GPSD poll timeout" }, nil
    end
    return { false, "OK" }, poll_line
end

function gpsd.getAllData(modemConfig)
    local GnssData = createGnssForm()
    local gnssReq
    GnssData.warning.app, gnssReq = connectToGspd(modemConfig.gpsd_ip, tonumber(modemConfig.gpsd_port))
    if GnssData.warning.app[1] then
        return GnssData
    end

    gnssReq = json.parse(gnssReq)
    local tpv = gnssReq and gnssReq.tpv and gnssReq.tpv[1] or nil
    local sky = gnssReq and gnssReq.sky and gnssReq.sky[1] or nil

    if not tpv or not tpv.mode or tonumber(tpv.mode) < 2 or not tpv.lat or not tpv.lon then
        local msg = "Waiting for GPS fix (mode " .. tostring(tpv and tpv.mode or 0) .. ")"
        for _, i in pairs(GnssData.warning) do
            i[2] = msg
        end
        return GnssData
    end

    -- FOR GP --
    GnssData.gp.hdop = (sky and sky.hdop) and string.format("%0.2f", tonumber(sky.hdop)) or '-'
    local raw_speed = tonumber(tpv.speed) or 0
    GnssData.gp.spkm = string.format("%0.1f", modemConfig.gpsd_speed == '0' and (raw_speed * 3.6) or raw_speed)
    local raw_alt = tonumber(tpv.alt or tpv.altMSL or tpv.altHAE)
    GnssData.gp.altitude = raw_alt and string.format("%0.1f", raw_alt) or '-'
    GnssData.gp.longitude = string.format("%0.6f", tonumber(tpv.lon))
    GnssData.gp.latitude = string.format("%0.6f", tonumber(tpv.lat))
    GnssData.gp.cog = tpv.track and string.format("%0.1f", tonumber(tpv.track)) or '-'
    GnssData.gp.nsat = (sky and (sky.uSat or sky.nSat)) and tostring(sky.uSat or sky.nSat) or '-'

    if tpv.time and string.find(tpv.time, 'T') then
        local tpos = string.find(tpv.time, 'T')
        local dstr = string.gsub(string.sub(tpv.time, 1, tpos - 1), '-', '')
        local tstr = string.gsub(string.sub(tpv.time, tpos + 1, tpos + 8), ':', '')
        GnssData.gp.date = string.sub(dstr, 7, 8) .. string.sub(dstr, 5, 6) .. string.sub(dstr, 3, 4)
        GnssData.gp.unix = tstr
    end

    -- FOR GGA --
    GnssData.gga.latitude = degreesToNmea(tonumber(tpv.lat))
    GnssData.gga.longitude = degreesToNmea(tonumber(tpv.lon))
    GnssData.gga.alt = GnssData.gp.altitude
    GnssData.gga.sat = GnssData.gp.nsat

    -- FOR VTG --
    GnssData.vtg.speed = GnssData.gp.spkm
    GnssData.vtg.course_t = GnssData.gp.cog

    -- FOR RMC --
    GnssData.rmc.date = GnssData.gp.date
    GnssData.rmc.utc = GnssData.gp.unix

    if GnssData.gp.unix ~= '-' and GnssData.gp.date ~= '-' then
        local unixTime = findTimeZone(GnssData.gp.unix, GnssData.gp.date)
        local dateTime = os.date("*t", unixTime)
        GnssData.gp.utc = string.format("%s:%s", addZero(dateTime.hour), addZero(dateTime.min))
        GnssData.gp.date = string.format("%s.%s.%d", addZero(dateTime.day), addZero(dateTime.month), dateTime.year)
        GnssData.gp.unix = unixTime
    end

    for _, i in pairs(GnssData.warning) do
        i[1] = false
        i[2] = "OK"
    end
    return GnssData
end

local function sendModemATCommand(port, commands, msg)
    local p = tonumber(string.sub(port, #port))
    p = p > 2 and p - 1 or p + 1
    p = string.gsub(port, '%d', tostring(p))
    local error, resp = true, {
        warning = {
            app = { true, "Port is unavailable. Check the modem connections!" },
            locator = {},
            server = {}
        }
    }

    if type(commands) == "string" then
        commands = {commands}
    end

    if commands[1] ~= '-' then
        local fport = nixio.glob("/dev/tty[A-Z][A-Z]*")
        for name in fport do
            if string.find(name, p) then
                for i, command in ipairs(commands) do
                    if command ~= '-' then
                        error, resp = serial.write(p, command)
                        if i < #commands then
                            socket.sleep(0.5)
                        end
                    end
                end
            end
        end
    else
        error, resp = false, { warning = { app = { false, msg or "Command not required" }, locator = {}, server = {} } }
    end
    return error, resp
end

function gpsd.startGNSS(port, commands)
    local msg = "GOOD!"
    return sendModemATCommand(port, commands, msg)
end

function gpsd.stopGNSS(port, commands)
    local msg = "Stop command not required"
    return sendModemATCommand(port, commands, msg)
end

return gpsd
GPSDEOF
	fi

	# 19.6 将 OpenLayers 地图库 CDN 替换为国内移动网络访问更稳定的 unpkg 源，并汉化视图硬编码标题
	if [ -f "$VIEW_FILE" ]; then
		sed -i \
			-e 's|https://cdn\.jsdelivr\.net/npm/ol@v10\.6\.0/|https://unpkg.com/ol@10.6.0/|g' \
			-e 's/GPoint: Router Location/<%:GPoint: Router Location%>/g' \
			"$VIEW_FILE"
	fi
	local STATUS_VIEW="$GPOINT_DIR/luasrc/view/gpoint/service_status.htm"
	if [ -f "$STATUS_VIEW" ]; then
		sed -i 's/<h3>Service control<\/h3>/<h3><%:Service control%><\/h3>/g' "$STATUS_VIEW"
	fi

	# 19.7 生成完整简体中文翻译包（覆盖菜单、实时定位、参数设置、远程上报及 4 个高级标签页全部条目）
	mkdir -p "$PO_DIR"
	cat << 'EOF' > "$PO_DIR/gpoint.po"
msgid ""
msgstr ""
"Content-Type: text/plain; charset=UTF-8\n"
"Language: zh_Hans\n"

msgid "GPoint"
msgstr "GPS 定位"

msgid "GPoint: Router Location"
msgstr "GPS 定位：路由器实时位置"

msgid "Overview"
msgstr "实时定位"

msgid "Settings"
msgstr "参数设置"

msgid "Service"
msgstr "服务控制"

msgid "Service control"
msgstr "运行状态"

msgid "Start"
msgstr "启动"

msgid "Reload"
msgstr "重新加载"

msgid "Stop"
msgstr "停止"

msgid "Enable"
msgstr "启用"

msgid "Disable"
msgstr "禁用"

msgid "Application settings"
msgstr "模组与定位设置"

msgid "Select mode and modem(s) to find location"
msgstr "选择定位解析模式与 5G 模组 NMEA 串口（移远 RM500Q/RM520N 通常为 /dev/ttyUSB1）"

msgid "Parser mode:"
msgstr "解析模式："

msgid "Timezone:"
msgstr "时区："

msgid "Modem(s):"
msgstr "定位模组："

msgid "Generic NMEA / GPSD"
msgstr "通用 NMEA / GPSD 设备（不限品牌）"

msgid "-- Modems not found --"
msgstr "-- 未检测到定位模组 --"

msgid "-- disable --"
msgstr "-- 已禁用 --"

msgid "-- Wifi not found --"
msgstr "-- 未检测到无线接口 --"

msgid "Modem port:"
msgstr "NMEA 串口："

msgid "Select the NMEA port of the device."
msgstr "选择模组输出 NMEA 定位数据的串口（如 /dev/ttyUSB1 或 /dev/ttyACM*）"

msgid "Address:"
msgstr "服务器地址："

msgid "Port:"
msgstr "端口："

msgid "Speed over ground:"
msgstr "车速单位："

msgid "Kilometers per hour"
msgstr "公里/小时 (km/h)"

msgid "Meters per second"
msgstr "米/秒 (m/s)"

msgid "Listen globally:"
msgstr "允许局域网访问 GPSD："

msgid "Yes"
msgstr "是"

msgid "No"
msgstr "否"

msgid "Remote server"
msgstr "远程轨迹上报"

msgid "Configuration of the remote navigation server"
msgstr "配置 Traccar / Wialon 远程位置上报服务器"

msgid "Enable server:"
msgstr "启用远程上报："

msgid "Enabling Remote Server service"
msgstr "开启向远程服务器定时上报车辆经纬度与车速"

msgid "Navigation data transmission protocol"
msgstr "定位数据上报协议"

msgid "Frequency:"
msgstr "上报间隔（秒）："

msgid "Frequency of sending data to the Remote Server"
msgstr "向远程服务器上报定位数据的时间间隔"

msgid "Login:"
msgstr "设备 ID / 账号："

msgid "Password:"
msgstr "密码："

msgid "If you don't use Password, leave the field empty"
msgstr "如服务器无需密码验证，请留空"

msgid "BlackBox enable:"
msgstr "启用黑匣子离线缓存："

msgid "Blackbox makes it possible to record and store data even in the absence of a cellular signal"
msgstr "在无蜂窝网络信号时本地缓存轨迹点，恢复联网后自动补传"

msgid "BlackBox cycle:"
msgstr "黑匣子循环覆盖："

msgid "Cyclic overwriting of data stored in the BlackBox"
msgstr "缓存写满后自动覆盖最早的轨迹记录"

msgid "BlackBox size:"
msgstr "黑匣子最大条数："

msgid "Number of sentences in the BlackBox"
msgstr "离线黑匣子最多可缓存的定位记录条数"

msgid "Clear BlackBox"
msgstr "清空黑匣子缓存"

msgid "Warning! After clearing the BlackBox, GNSS data will be destroyed!"
msgstr "警告：清空黑匣子将永久删除所有本地离线轨迹数据！"

msgid "Yandex Locator"
msgstr "Yandex 基站/WiFi 辅助定位"

msgid "GeoHash Filter"
msgstr "静态防漂移滤波 (GeoHash)"

msgid "Kalman Filter"
msgstr "卡尔曼平滑滤波"

msgid "Geofence"
msgstr "电子围栏"

msgid "Enable:"
msgstr "启用："

msgid "Enabling the Yandex locator"
msgstr "启用 Yandex WiFi/基站无星辅助定位"

msgid "Interface:"
msgstr "无线接口："

msgid "Select the Wi-Fi interface for Yandex locator"
msgstr "选择用于扫描周边热点的无线接口"

msgid "API Key:"
msgstr "API 密钥："

msgid "To work with the Yandex locator must use an API key"
msgstr "使用 Yandex 辅助定位需填写有效的 API Key"

msgid "Enabling GpointFilter"
msgstr "启用 GeoHash 静态防漂移过滤"

msgid "Above the specified speed, the filter will be disabled"
msgstr "当车速高于此阈值时自动关闭防漂移过滤"

msgid "Jump:"
msgstr "防抖次数："

msgid "Enabling KalmanFilter"
msgstr "启用卡尔曼运动轨迹平滑滤波"

msgid "Noise:"
msgstr "噪声系数："

msgid "Enabling geofencing"
msgstr "启用电子围栏区域监测"

msgid "Getting information about the entry or exit of the router from the selected zone"
msgstr "监测车辆/设备是否进入或离开设定的地理围栏区域"

msgid "Area:"
msgstr "围栏半径："

msgid "Range of the geofence"
msgstr "设定电子围栏覆盖范围"

msgid "Enable script:"
msgstr "启用触发脚本："

msgid "Execute the script in case of hitting or exiting the router from the geofence"
msgstr "当设备进入或离开围栏区域时自动执行自定义脚本"

msgid "Script PATH:"
msgstr "脚本路径："

msgid "When:"
msgstr "触发时机："

msgid "In which case to execute the script"
msgstr "选择在进入、离开或双向均触发脚本"

msgid "All"
msgstr "进入或离开均触发"

msgid "Coming"
msgstr "仅进入围栏时触发"

msgid "Leaving"
msgstr "仅离开围栏时触发"

msgid "Details:"
msgstr "卫星定位详情："

msgid "Longitude:"
msgstr "经度："

msgid "Latitude:"
msgstr "纬度："

msgid "Altitude:"
msgstr "海拔："

msgid "Time (UTC):"
msgstr "时间："

msgid "Date:"
msgstr "日期："

msgid "Satellites:"
msgstr "卫星数："

msgid "Hdop:"
msgstr "精度因子 (HDOP)："

msgid "Course:"
msgstr "航向："

msgid "Speed:"
msgstr "车速："
EOF
	[ -f "$PO_DIR/gpoint.po" ]
}
if [ -n "$GPOINT_DIR" ]; then
	FIX "gpoint-enhancements" "$GPOINT_DIR" FIX_GPOINT_ENHANCE
fi

# 20. 将 gpsd 默认串口由 /dev/ttyUSB0 改为 /dev/ttyUSB1（精准匹配移远 RM500Q/RM520N NMEA 定位口）
GPSD_CONF="$FEEDS_PATH/packages/utils/gpsd/files/gpsd.config"
if [ -f "$GPSD_CONF" ]; then
	FIX "gpsd-default-ttyusb1" "$GPSD_CONF" sed -i "s|/dev/ttyUSB0|/dev/ttyUSB1|g" "$GPSD_CONF"
fi
