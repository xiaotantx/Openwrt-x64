
#!/bin/bash
set -Eeuo pipefail

# ==============================
# OpenWrt Custom Script
# ==============================

echo "========================================"
echo "          Apply custom.sh"
echo "========================================"

# 必须从 OpenWrt 源码根目录执行
TOPDIR="${TOPDIR:-$PWD}"

if [ ! -f "$TOPDIR/rules.mk" ] || [ ! -d "$TOPDIR/scripts" ]; then
    echo "[ERROR] 请在 OpenWrt 源码根目录执行 custom.sh"
    exit 1
fi

cd "$TOPDIR"

# ==============================
# 路径定义
# ==============================

RUST_MAKEFILE="feeds/packages/lang/rust/Makefile"
CONFIG_GENERATE="package/base-files/files/bin/config_generate"

LAN_IP="10.10.10.10"
LAN_DNS="10.10.10.10"

# ==============================
# 修复 Rust 编译配置
# 禁用 download-ci-llvm
# ==============================

fix_rust_compile_error() {
    echo
    echo "========== Rust Compile Fix =========="

    if [ ! -f "$RUST_MAKEFILE" ]; then
        echo "[WARN] Rust Makefile not found: $RUST_MAKEFILE"
        return 0
    fi

    if grep -Eq 'download-ci-llvm[[:space:]]*=[[:space:]]*true' "$RUST_MAKEFILE"; then
        sed -i -E \
            's/(download-ci-llvm[[:space:]]*=[[:space:]]*)true/\1false/g' \
            "$RUST_MAKEFILE"

        echo "[OK] 已禁用 download-ci-llvm"
    elif grep -Eq 'download-ci-llvm[[:space:]]*=[[:space:]]*false' "$RUST_MAKEFILE"; then
        echo "[OK] download-ci-llvm 已经是 false"
    else
        echo "[WARN] 未找到 download-ci-llvm 配置"
    fi

    grep -n 'download-ci-llvm' "$RUST_MAKEFILE" || true
}

# ==============================
# 修改默认 LAN 网络配置
# LAN IP: 10.10.10.10
# LAN DNS: 10.10.10.10
# ==============================

fix_config_generate() {
    echo
    echo "========== LAN Network Fix =========="

    if [ ! -f "$CONFIG_GENERATE" ]; then
        echo "[WARN] config_generate not found"
        return 0
    fi

    # 修改默认 LAN 地址
    if grep -q '192\.168\.1\.1' "$CONFIG_GENERATE"; then
        sed -i 's/192\.168\.1\.1/10.10.10.10/g' "$CONFIG_GENERATE"
        echo "[OK] 默认 LAN IP 已修改为 $LAN_IP"
    elif grep -q "$LAN_IP" "$CONFIG_GENERATE"; then
        echo "[OK] 默认 LAN IP 已经修改"
    else
        echo "[WARN] 未找到默认 LAN IP，请检查 config_generate"
    fi

    # 在最终 uci commit 前注入 LAN DNS
    if ! grep -qF "uci -q set network.lan.dns='$LAN_DNS'" "$CONFIG_GENERATE"; then
        sed -i '$i\
# Custom LAN DNS\
uci -q set network.lan.dns='\''10.10.10.10'\''
' "$CONFIG_GENERATE"

        echo "[OK] 已注入 LAN DNS: $LAN_DNS"
    else
        echo "[OK] LAN DNS 设置已经存在"
    fi

    echo "-------- LAN 配置检查 --------"
    grep -nE '10\.10\.10\.10|192\.168\.1\.1' "$CONFIG_GENERATE" || true
    echo "------------------------------"
}

# ==============================
# 设置默认语言为简体中文
# ==============================

set_default_language_zh_cn() {
    echo
    echo "========== LuCI Chinese Language =========="

    # 更新 LuCI feed
    echo "[INFO] 更新 LuCI feed"
    ./scripts/feeds update luci

    # 只安装需要的中文语言包
    echo "[INFO] 安装 LuCI 简体中文语言包"

    if ./scripts/feeds install luci-i18n-base-zh-cn; then
        echo "[OK] 中文语言包安装完成"
    else
        echo "[WARN] 中文语言包安装失败，请检查 LuCI feed"
    fi

    # 在 config_generate 最终提交前设置默认语言
    if [ -f "$CONFIG_GENERATE" ]; then
        if ! grep -qF "uci -q set luci.main.lang='zh_cn'" "$CONFIG_GENERATE"; then
            sed -i '$i\
# Custom LuCI language\
uci -q set luci.main.lang='\''zh_cn'\''
uci -q commit luci
' "$CONFIG_GENERATE"

            echo "[OK] 已注入默认中文语言设置"
        else
            echo "[OK] 中文语言设置已经存在"
        fi
    fi

    # 启用中文语言包
    if [ -f ".config" ]; then
        sed -i '/^CONFIG_PACKAGE_luci-i18n-base-zh-cn=/d' .config
        echo "CONFIG_PACKAGE_luci-i18n-base-zh-cn=y" >> .config
        echo "[OK] 已启用 luci-i18n-base-zh-cn"
    else
        echo "[WARN] .config 不存在，跳过语言包配置"
    fi
}

# ==============================
# 检查 SNAPSHOT Rust vendor 配置
# ==============================

check_rust_vendor() {
    echo
    echo "========== Passwall Rust Vendor Check =========="

    local found=0

    for file in $(find feeds package -type f \
        \( -path '*/shadow-tls/Makefile' \
        -o -path '*/shadowsocks-rust/Makefile' \) \
        2>/dev/null); do

        found=1

        echo
        echo "[INFO] 检查文件: $file"

        grep -nE \
            'PKG_SOURCE_PROTO|PKG_VENDOR_REPO|PKG_VENDOR_TAG|PKG_VENDOR_HASH|PKG_HASH' \
            "$file" || true

        if ! grep -q 'PKG_SOURCE_PROTO.*cargo-vendor-github' "$file"; then
            echo "[WARN] 尚未配置 cargo-vendor-github"
        fi

        if ! grep -q 'PKG_VENDOR_HASH' "$file"; then
            echo "[WARN] 尚未配置 PKG_VENDOR_HASH"
        fi
    done

    if [ "$found" -eq 0 ]; then
        echo "[WARN] 未找到 shadow-tls 或 shadowsocks-rust Makefile"
    fi

    echo
    echo "[INFO] Rust vendor 检查完成"
    echo "[INFO] 暂不自动修改 PKG_HASH，避免错误的 SHA256 导致下载失败"
}

# ==============================
# 执行
# ==============================

fix_rust_compile_error
fix_config_generate
set_default_language_zh_cn
check_rust_vendor

echo
echo "========================================"
echo "          custom.sh completed"
echo "========================================"
