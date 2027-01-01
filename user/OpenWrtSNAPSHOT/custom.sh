
#!/bin/bash
set -Eeuo pipefail

# ==========================================================
# OpenWrt SNAPSHOT Custom Script
# Run from OpenWrt source root
# ==========================================================

TOPDIR="${TOPDIR:-$PWD}"
cd "$TOPDIR"

CONFIG_GENERATE="package/base-files/files/bin/config_generate"
UCI_DEFAULTS_DIR="package/base-files/files/etc/uci-defaults"

LAN_IP="10.10.10.10"
LAN_DNS="10.10.10.10"

echo "=================================================="
echo " OpenWrt SNAPSHOT Custom Configuration"
echo "=================================================="

# ----------------------------------------------------------
# 1. Check OpenWrt source directory
# ----------------------------------------------------------

echo
echo "========== Check OpenWrt Source =========="

if [[ ! -f "include/toplevel.mk" ]]; then
    echo "[ERROR] Not in OpenWrt source directory"
    exit 1
fi

echo "[OK] OpenWrt source directory: $TOPDIR"


# ----------------------------------------------------------
# 2. Configure LAN IP
# ----------------------------------------------------------

echo
echo "========== Configure LAN IP =========="

if [[ -f "$CONFIG_GENERATE" ]]; then
    python3 - "$CONFIG_GENERATE" "$LAN_IP" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
lan_ip = sys.argv[2]

content = path.read_text()

old = "192.168.1.1"
if old in content:
    content = content.replace(old, lan_ip)
    path.write_text(content)
    print(f"[OK] LAN IP changed to {lan_ip}")
elif lan_ip in content:
    print(f"[OK] LAN IP already configured: {lan_ip}")
else:
    print("[WARN] Default LAN IP pattern not found; no change made")
PY
else
    echo "[WARN] config_generate not found: $CONFIG_GENERATE"
fi


# ----------------------------------------------------------
# 3. Configure LAN DNS
# ----------------------------------------------------------

echo
echo "========== Configure LAN DNS =========="

mkdir -p "$UCI_DEFAULTS_DIR"

cat > "$UCI_DEFAULTS_DIR/99-custom-network" <<EOF
#!/bin/sh

uci -q set network.lan.ipaddr='$LAN_IP'
uci -q set network.lan.dns='$LAN_DNS'
uci -q commit network

exit 0
EOF

chmod +x "$UCI_DEFAULTS_DIR/99-custom-network"

echo "[OK] LAN IP:  $LAN_IP"
echo "[OK] LAN DNS: $LAN_DNS"
echo "[OK] Created first-boot UCI defaults"


# ----------------------------------------------------------
# 4. Install LuCI Chinese language package
# ----------------------------------------------------------

echo
echo "========== LuCI Chinese Language =========="

if [[ -x "./scripts/feeds" ]]; then
    echo "[INFO] Updating LuCI feed"

    ./scripts/feeds update luci

    echo "[INFO] Installing luci-i18n-base-zh-cn"

    if ./scripts/feeds install luci-i18n-base-zh-cn; then
        echo "[OK] LuCI Chinese language package installed"
    else
        echo "[WARN] Failed to install luci-i18n-base-zh-cn"
    fi
else
    echo "[WARN] scripts/feeds not found"
fi


# ----------------------------------------------------------
# 5. Set LuCI default language
# ----------------------------------------------------------

echo
echo "========== Set LuCI Default Language =========="

cat > "$UCI_DEFAULTS_DIR/99-custom-luci-language" <<'EOF'
#!/bin/sh

uci -q set luci.main.lang='zh_cn'
uci -q commit luci

exit 0
EOF

chmod +x "$UCI_DEFAULTS_DIR/99-custom-luci-language"

echo "[OK] LuCI default language: zh_cn"


# ----------------------------------------------------------
# 6. Rust Cargo vendor patches
# ----------------------------------------------------------

echo
echo "========== Rust Cargo Vendor Patches =========="

# Both packages are compiled with --offline --locked, while their release
# archives may not contain all crates required by Cargo.lock. Vendor all
# dependencies during Build/Prepare while the runner has network access.
patch_rust_vendor() {
    local name="$1"
    local makefile="$2"
    local marker="# ${name} Cargo Vendor Patch"

    if [[ ! -f "$makefile" ]]; then
        echo "[WARN] $name Makefile not found: $makefile"
        return 0
    fi

    if grep -Fq "$marker" "$makefile"; then
        echo "[INFO] $name Cargo vendor patch already present"
        return 0
    fi

    sed -i "/^include .*rust-package\\.mk$/a\\
\\
$marker\\
define Build/Prepare\\
\t\$(call Build/Prepare/Default)\\
	if [ -d vendor ] || { [ -f .cargo/config.toml ] \&\& grep -q vendor .cargo/config.toml; }; then echo 'Cargo vendor already provided; skipping'; elif command -v cargo >/dev/null 2>&1; then if CARGO_HOME=\$(STAGING_DIR_HOSTPKG)/cargo cargo metadata --locked --offline --format-version 1 >/dev/null 2>&1; then echo 'Cargo dependencies available offline; skipping vendor'; else mkdir -p .cargo \&\& touch .cargo/config.toml \&\& CARGO_HOME=\$(STAGING_DIR_HOSTPKG)/cargo cargo vendor --locked vendor >> .cargo/config.toml; fi; elif [ -x \$(STAGING_DIR_HOSTPKG)/bin/cargo ]; then if CARGO_HOME=\$(STAGING_DIR_HOSTPKG)/cargo \$(STAGING_DIR_HOSTPKG)/bin/cargo metadata --locked --offline --format-version 1 >/dev/null 2>&1; then echo 'Cargo dependencies available offline; skipping vendor'; else mkdir -p .cargo \&\& touch .cargo/config.toml \&\& CARGO_HOME=\$(STAGING_DIR_HOSTPKG)/cargo \$(STAGING_DIR_HOSTPKG)/bin/cargo vendor --locked vendor >> .cargo/config.toml; fi; else echo 'ERROR: cargo not found in PATH or STAGING_DIR_HOSTPKG/bin'; exit 127; fi\\
endef" "$makefile"

    echo "[OK] Added Cargo vendor preparation for $name"
}

patch_rust_vendor "ShadowTLS" "package/passwall-packages/shadow-tls/Makefile"
patch_rust_vendor "Shadowsocks-Rust" "package/passwall-packages/shadowsocks-rust/Makefile"


# ----------------------------------------------------------
# 7. Rust build environment diagnostics
# ----------------------------------------------------------

echo
echo "========== Rust Build Diagnostics =========="

for pkg in \
    "package/passwall-packages/shadow-tls/Makefile" \
    "package/passwall-packages/shadowsocks-rust/Makefile"
do
    if [[ -f "$pkg" ]]; then
        echo
        echo "-------- $pkg --------"
        grep -nE \
            'PKG_VERSION|PKG_SOURCE|PKG_HASH|PKG_SOURCE_PROTO|PKG_VENDOR_HASH|cargo-vendor' \
            "$pkg" || true
    else
        echo "[WARN] Package Makefile not found: $pkg"
    fi
done

echo
echo "[INFO] Rust vendor configuration check completed."
echo "[INFO] Rust package Makefiles were patched for Cargo vendoring when present."


# ----------------------------------------------------------
# 8. Finish
# ----------------------------------------------------------

echo
echo "=================================================="
echo " Custom configuration completed"
echo "=================================================="

exit 0
