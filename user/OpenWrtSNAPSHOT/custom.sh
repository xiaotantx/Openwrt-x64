
#!/bin/bash
set -Eeuo pipefail

# ==========================================
# OpenWrt SNAPSHOT Custom Script
# ==========================================

echo "=========================================="
echo "       OpenWrt SNAPSHOT custom.sh"
echo "=========================================="

# 必须在 OpenWrt 源码根目录执行
TOPDIR="${TOPDIR:-$PWD}"
cd "$TOPDIR"

if [ ! -f "rules.mk" ] || [ ! -d "scripts" ]; then
    echo "[ERROR] 当前目录不是 OpenWrt 源码根目录"
    exit 1
fi

# ==========================================
# 路径及参数
# ==========================================

CONFIG_GENERATE="package/base-files/files/bin/config_generate"

LAN_IP="10.10.10.10"
LAN_DNS="10.10.10.10"

# ==========================================
# 1. 修复 Rust 编译配置
# 禁用 download-ci-llvm
# ==========================================

fix_rust_compile_error() {
    echo
    echo "========== Rust Compile Fix =========="

    local rust_makefile=""

    rust_makefile="$(find feeds package \
        -type f \
        -path '*/lang/rust/Makefile' \
        -print -quit 2>/dev/null || true)"

    if [ -z "$rust_makefile" ] || [ ! -f "$rust_makefile" ]; then
        echo "[WARN] Rust Makefile not found"
        return 0
    fi

    echo "[INFO] Rust Makefile: $rust_makefile"

    if grep -Eq 'download-ci-llvm[[:space:]]*=[[:space:]]*true' "$rust_makefile"; then
        sed -i -E \
            's/(download-ci-llvm[[:space:]]*=[[:space:]]*)true/\1false/g' \
            "$rust_makefile"

        echo "[OK] download-ci-llvm 已修改为 false"

    elif grep -Eq 'download-ci-llvm[[:space:]]*=[[:space:]]*false' "$rust_makefile"; then
        echo "[OK] download-ci-llvm 已经是 false"

    else
        echo "[WARN] 未找到 download-ci-llvm 配置"
    fi

    grep -n 'download-ci-llvm' "$rust_makefile" || true
}

# ==========================================
# 2. 修改默认 LAN 网络配置
# LAN IP: 10.10.10.10
# LAN DNS: 10.10.10.10
# ==========================================

fix_config_generate() {
    echo
    echo "========== LAN Network Fix =========="

    if [ ! -f "$CONFIG_GENERATE" ]; then
        echo "[WARN] config_generate not found"
        return 0
    fi

    # 修改默认 LAN IP
    if grep -q '192\.168\.1\.1' "$CONFIG_GENERATE"; then
        sed -i 's/192\.168\.1\.1/10.10.10.10/g' "$CONFIG_GENERATE"
        echo "[OK] 默认 LAN IP 已修改为 $LAN_IP"

    elif grep -qF "$LAN_IP" "$CONFIG_GENERATE"; then
        echo "[OK] 默认 LAN IP 已经修改"

    else
        echo "[WARN] 未找到默认 LAN IP，请检查 config_generate"
    fi

    # 通过 Python 在文件末尾注入 LAN DNS 设置
    python3 - "$CONFIG_GENERATE" "$LAN_DNS" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
dns = sys.argv[2]

content = path.read_text()
marker = "uci -q set network.lan.dns="

if marker in content:
    print("[OK] LAN DNS 设置已经存在")
else:
    content += (
        "\n# Custom LAN DNS\n"
        f"uci -q set network.lan.dns='{dns}'\n"
    )
    path.write_text(content)
    print(f"[OK] 已注入 LAN DNS: {dns}")
PY

    echo "-------- LAN 配置检查 --------"
    grep -nE '10\.10\.10\.10|192\.168\.1\.1' "$CONFIG_GENERATE" || true
    echo "------------------------------"
}

# ==========================================
# 3. 设置 LuCI 默认语言为简体中文
# ==========================================

set_default_language_zh_cn() {
    echo
    echo "========== LuCI Chinese Language =========="

    # 更新 LuCI feed
    echo "[INFO] 更新 LuCI feed"
    ./scripts/feeds update luci

    # 安装简体中文语言包
    echo "[INFO] 安装 luci-i18n-base-zh-cn"

    if ./scripts/feeds install luci-i18n-base-zh-cn; then
        echo "[OK] 中文语言包安装完成"
    else
        echo "[WARN] 中文语言包安装失败"
    fi

    # 修改 config_generate
    if [ -f "$CONFIG_GENERATE" ]; then
        python3 - "$CONFIG_GENERATE" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
content = path.read_text()

marker = "uci -q set luci.main.lang='zh_cn'"

if marker in content:
    print("[OK] 默认中文语言设置已经存在")
else:
    lines = content.splitlines(keepends=True)
    result = []
    inserted = False

    for line in lines:
        result.append(line)

        # 在系统配置提交后设置 LuCI 语言
        if "uci commit system" in line and not inserted:
            indent = line[:len(line) - len(line.lstrip())]

            result.append(
                indent + "uci -q set luci.main.lang='zh_cn'\n"
            )
            result.append(
                indent + "uci -q commit luci\n"
            )

            inserted = True

    if inserted:
        path.write_text("".join(result))
        print("[OK] 已注入默认简体中文设置")
    else:
        print("[WARN] 未找到 uci commit system，未注入语言设置")
PY
    fi

    # 启用中文语言包
    if [ -f ".config" ]; then
        sed -i \
            '/^CONFIG_PACKAGE_luci-i18n-base-zh-cn=/d' \
            .config

        echo "CONFIG_PACKAGE_luci-i18n-base-zh-cn=y" >> .config

        echo "[OK] 已启用 luci-i18n-base-zh-cn"
    else
        echo "[WARN] .config 尚不存在，跳过语言包配置"
    fi
}

# ==========================================
# 4. 检查 Passwall Rust vendor 配置
# 不自动修改 HASH，避免错误校验值
# ==========================================

check_rust_vendor() {
    echo
    echo "========== Passwall Rust Vendor Check =========="

    local found=0
    local file

    while IFS= read -r file; do
        [ -n "$file" ] || continue

        found=1

        echo
        echo "[INFO] 检查: $file"

        grep -nE \
            'PKG_SOURCE_PROTO|PKG_VENDOR_REPO|PKG_VENDOR_TAG|PKG_VENDOR_HASH|PKG_HASH|PKG_SKIP_DOWNLOAD' \
            "$file" || true

        if ! grep -q 'PKG_VENDOR_HASH' "$file"; then
            echo "[WARN] 未配置 PKG_VENDOR_HASH"
        fi

        if ! grep -q 'cargo-vendor-github' "$file"; then
            echo "[WARN] 未发现 cargo-vendor-github 配置"
        fi

    done < <(
        find feeds package \
            -type f \
            \( -path '*/shadow-tls/Makefile' \
            -o -path '*/shadowsocks-rust/Makefile' \) \
            -print 2>/dev/null
    )

    if [ "$found" -eq 0 ]; then
        echo "[WARN] 未找到 shadow-tls 或 shadowsocks-rust"
    fi

    echo
    echo "[INFO] 检查 Cargo vendor 目录"

    find build_dir/target-x86_64_musl \
        -maxdepth 4 \
        \( -name vendor -o -name config.toml \) \
        -print 2>/dev/null || true

    echo
    echo "[INFO] Rust vendor 检查完成"
    echo "[INFO] 此步骤仅检查，不修改第三方包 Makefile"
}

# ==========================================
# 5. 执行所有配置
# ==========================================

fix_rust_compile_error
fix_config_generate
set_default_language_zh_cn
check_rust_vendor

# ==========================================
# 完成
# ==========================================

echo
echo "=========================================="
echo "       custom.sh completed"
echo "=========================================="
