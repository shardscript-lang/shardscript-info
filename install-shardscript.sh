#!/usr/bin/env bash
set -euo pipefail

# ShardScript Linux installer
# Installs the latest ShardScript toolchain (interpreter, core library, framework
# libraries, and headers) and, when a release is available, the LSP server.
#
# Release assets are expected to follow the repository naming convention:
#   toolchain: shardscript-<tag>-<target>.tar.gz
#   LSP:       shardscript-lsp-<tag>-<target>.tar.gz
# The generic shardscript-lsp-<tag>.tar.gz name is accepted as a fallback.
#
# Installed layout:
#   $INSTALL_DIR/shard                  interpreter
#   $INSTALL_DIR/libShardScript.so      core runtime library
#   $INSTALL_DIR/system/                framework libraries
#   $INSTALL_DIR/include/               C++ and C headers
#   $INSTALL_DIR/lsp/                   LSP server and its files
#
# Environment variables written to /etc/profile.d/shardscript.sh:
#   SS_PATH         installation directory
#   SHARDSCRIPT     installation directory
#   LD_LIBRARY_PATH installation directory prepended
#
# Set RELEASE_TAG to install a specific toolchain version, or pass -v/--version.
# Set LSP_RELEASE_TAG to pin the LSP version, or pass --lsp-version.
# Set SKIP_LSP=1 or pass --skip-lsp when the LSP server is not wanted.
#
# Examples:
#   sudo bash install-shardscript.sh
#   sudo RELEASE_TAG=v0.7 bash install-shardscript.sh
#   sudo bash install-shardscript.sh --version v0.7 --skip-lsp

INSTALL_DIR="${INSTALL_DIR:-/opt/shardscript}"
SYMLINK_DIR="${SYMLINK_DIR:-/usr/local/bin}"
TARGET="${TARGET:-linux-x64-itanium}"
PROFILE_FILE="/etc/profile.d/shardscript.sh"
LD_CONFIG_FILE="/etc/ld.so.conf.d/shardscript_libs.conf"
TOOLCHAIN_REPO="shardscript-lang/ShardScript"
LSP_REPO="shardscript-lang/shardscript-lsp"

RELEASE_TAG="${RELEASE_TAG:-}"
LSP_RELEASE_TAG="${LSP_RELEASE_TAG:-}"
SKIP_LSP="${SKIP_LSP:-0}"

log_info() {
    printf '[ShardScript] %s\n' "$1"
}

log_success() {
    printf '[ShardScript] \033[0;32m%s\033[0m\n' "$1"
}

log_warn() {
    printf '[ShardScript] \033[0;33m%s\033[0m\n' "$1" >&2
}

log_error() {
    printf '[ShardScript] \033[0;31m%s\033[0m\n' "$1" >&2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -v|--version)
            RELEASE_TAG="$2"
            shift 2
            ;;
        --lsp-version)
            LSP_RELEASE_TAG="$2"
            shift 2
            ;;
        --skip-lsp)
            SKIP_LSP=1
            shift
            ;;
        -t|--target)
            TARGET="$2"
            shift 2
            ;;
        -h|--help)
            cat <<EOF
Usage: $0 [OPTIONS]

Options:
  -v, --version TAG    Install a specific toolchain release instead of the latest.
      --lsp-version TAG
                       Install a specific LSP release instead of the latest.
      --skip-lsp       Do not install the LSP server.
  -t, --target TARGET  Release target to install (default: linux-x64-itanium).
  -h, --help           Show this help message.

Environment variables:
  INSTALL_DIR          Installation directory (default: /opt/shardscript).
  SYMLINK_DIR          Directory for the 'shard' and LSP symlinks (default: /usr/local/bin).
  TARGET               Release target (alternative to --target).
  RELEASE_TAG          Toolchain release tag (alternative to -v).
  LSP_RELEASE_TAG      LSP release tag (alternative to --lsp-version).
  SKIP_LSP             Set to 1 to skip the LSP server (alternative to --skip-lsp).
EOF
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            exit 1
            ;;
    esac
done

fetch_latest_tag() {
    local repo="$1"
    local api_url="https://api.github.com/repos/${repo}/releases/latest"
    local response
    local tag

    if ! response="$(curl -fsSL "$api_url" 2>/dev/null)"; then
        return 1
    fi

    tag="$(printf '%s\n' "$response" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    if [[ -z "$tag" ]]; then
        return 1
    fi

    printf '%s\n' "$tag"
}

download_asset() {
    local repo="$1"
    local tag="$2"
    local asset="$3"
    local destination="$4"
    local url="https://github.com/${repo}/releases/download/${tag}/${asset}"
    local size

    if ! curl -fsSL "$url" -o "$destination"; then
        return 1
    fi

    size="$(stat -c%s "$destination" 2>/dev/null || stat -f%z "$destination" 2>/dev/null || printf '0')"
    if [[ "$size" -eq 0 ]]; then
        return 1
    fi

    return 0
}

install_lsp() {
    local temp_dir="$1"
    local install_subdir="${INSTALL_DIR}/lsp"
    local asset
    local archive
    local candidate
    local lsp_binary
    local lsp_name

    if [[ -z "$LSP_RELEASE_TAG" ]]; then
        if LSP_RELEASE_TAG="$(fetch_latest_tag "$LSP_REPO")"; then
            log_info "Latest LSP release is ${LSP_RELEASE_TAG}"
        else
            log_warn "No published release found for ${LSP_REPO} yet. Skipping the LSP server."
            return 0
        fi
    else
        log_info "Installing requested LSP release ${LSP_RELEASE_TAG}"
    fi

    # Prefer a target-specific asset; accept a generic asset as a fallback.
    for candidate in \
        "shardscript-lsp-${LSP_RELEASE_TAG}-${TARGET}.tar.gz" \
        "shardscript-lsp-${LSP_RELEASE_TAG}.tar.gz"; do
        asset="$candidate"
        archive="${temp_dir}/${asset}"
        if download_asset "$LSP_REPO" "$LSP_RELEASE_TAG" "$asset" "$archive"; then
            break
        fi
        archive=""
    done

    if [[ -z "${archive:-}" ]]; then
        log_warn "LSP release asset for ${TARGET} was not found in ${LSP_REPO}. Skipping the LSP server."
        return 0
    fi

    rm -rf "$install_subdir"
    mkdir -p "$install_subdir"
    if ! tar -xzf "$archive" -C "$install_subdir"; then
        log_warn "Failed to extract the LSP archive. Skipping the LSP server."
        return 0
    fi

    lsp_binary="$(find "$install_subdir" -type f \( -name 'shardscript-lsp' -o -name 'shard-lsp' \) -print -quit 2>/dev/null || true)"
    if [[ -z "$lsp_binary" ]]; then
        log_warn "The LSP archive did not contain a shardscript-lsp executable."
        return 0
    fi

    chmod +x "$lsp_binary"
    lsp_name="$(basename "$lsp_binary")"

    if [[ -d "$SYMLINK_DIR" ]]; then
        ln -sf "$lsp_binary" "${SYMLINK_DIR}/${lsp_name}"
        log_success "Created symlink: ${SYMLINK_DIR}/${lsp_name} -> ${lsp_binary}"
    else
        log_warn "Symlink directory does not exist: ${SYMLINK_DIR}. The LSP server will not be on PATH."
    fi

    log_success "Installed LSP server at ${lsp_binary}"
}

if [[ "$EUID" -ne 0 ]]; then
    log_error "This installer must run as root. Try: sudo bash install-shardscript.sh"
    exit 1
fi

INSTALL_DIR="${INSTALL_DIR%/}"
if [[ -z "$INSTALL_DIR" || "$INSTALL_DIR" == "/" ]]; then
    log_error "INSTALL_DIR must not be the filesystem root."
    exit 1
fi

if [[ "$INSTALL_DIR" != /* ]]; then
    log_error "INSTALL_DIR must be an absolute path. Got: ${INSTALL_DIR}"
    exit 1
fi

for tool in curl tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        log_error "Required tool '$tool' is not installed. Install it and run the script again."
        exit 1
    fi
done

if [[ -z "$RELEASE_TAG" ]]; then
    if ! RELEASE_TAG="$(fetch_latest_tag "$TOOLCHAIN_REPO")"; then
        log_error "Failed to query the latest ShardScript release from GitHub. Set RELEASE_TAG or use -v to skip this check."
        exit 1
    fi
    log_info "Latest toolchain release is ${RELEASE_TAG}"
else
    log_info "Installing requested toolchain release ${RELEASE_TAG}"
fi

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT

# Target-specific assets are used from v0.7 onward. Older releases published
# platform-only names, which stay available as a fallback for pinned versions.
TOOLCHAIN_ASSETS=(
    "shardscript-${RELEASE_TAG}-${TARGET}.tar.gz"
    "shardscript-${RELEASE_TAG}-linux.tar.gz"
)
TEMP_ARCHIVE=""

for ASSET_NAME in "${TOOLCHAIN_ASSETS[@]}"; do
    TEMP_ARCHIVE="${TEMP_DIR}/${ASSET_NAME}"
    log_info "Downloading ${ASSET_NAME} from GitHub ..."
    if download_asset "$TOOLCHAIN_REPO" "$RELEASE_TAG" "$ASSET_NAME" "$TEMP_ARCHIVE"; then
        break
    fi
    TEMP_ARCHIVE=""
done

if [[ -z "$TEMP_ARCHIVE" ]]; then
    log_error "Failed to download a toolchain archive for release '${RELEASE_TAG}'. Tried: ${TOOLCHAIN_ASSETS[*]}"
    exit 1
fi

TOOLCHAIN_STAGE="${TEMP_DIR}/toolchain"
mkdir -p "$TOOLCHAIN_STAGE"

log_info "Extracting toolchain ..."
if ! tar -xzf "$TEMP_ARCHIVE" -C "$TOOLCHAIN_STAGE"; then
    log_error "Failed to extract the toolchain archive."
    exit 1
fi

if [[ ! -f "${TOOLCHAIN_STAGE}/shard" ]]; then
    log_error "Installation appears incomplete: the archive did not contain 'shard'."
    exit 1
fi

if [[ -d "$INSTALL_DIR" ]]; then
    log_warn "Replacing existing toolchain files in ${INSTALL_DIR}"
else
    mkdir -p "$INSTALL_DIR"
    log_info "Created installation directory: ${INSTALL_DIR}"
fi

# Replace only installer-managed toolchain paths. The lsp directory and any
# unrelated files in the install directory are left in place.
rm -rf "${INSTALL_DIR}/system" "${INSTALL_DIR}/include" "${INSTALL_DIR}/third-party"
rm -f "${INSTALL_DIR}/shard" "${INSTALL_DIR}/libShardScript.so" "${INSTALL_DIR}/license.md"
cp -a "${TOOLCHAIN_STAGE}/." "$INSTALL_DIR/"

SHARD_BINARY="${INSTALL_DIR}/shard"
if [[ ! -f "$SHARD_BINARY" ]]; then
    log_error "Installation appears incomplete: 'shard' was not found at ${SHARD_BINARY}"
    exit 1
fi
chmod +x "$SHARD_BINARY"
log_success "Installed interpreter at ${SHARD_BINARY}"

if [[ -d "$SYMLINK_DIR" ]]; then
    ln -sf "$SHARD_BINARY" "${SYMLINK_DIR}/shard"
    log_success "Created symlink: ${SYMLINK_DIR}/shard -> ${SHARD_BINARY}"
else
    log_warn "Symlink directory does not exist: ${SYMLINK_DIR}. 'shard' will not be on PATH."
fi

if [[ "$SKIP_LSP" != "1" ]]; then
    if ! install_lsp "$TEMP_DIR"; then
        log_warn "LSP installation failed; the toolchain is still installed."
    fi
else
    log_info "Skipping the LSP server because SKIP_LSP is set."
fi

# Persist the environment for every login shell. Variables are expanded when the
# profile is sourced, so LD_LIBRARY_PATH keeps any value the shell already has.
cat > "$PROFILE_FILE" <<EOF
# ShardScript environment variables
export SS_PATH="${INSTALL_DIR}"
export SHARDSCRIPT="\$SS_PATH"
export LD_LIBRARY_PATH="\$SS_PATH\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
EOF

export SS_PATH="$INSTALL_DIR"
export SHARDSCRIPT="$INSTALL_DIR"
export LD_LIBRARY_PATH="${INSTALL_DIR}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"

mkdir -p "$(dirname "$LD_CONFIG_FILE")"
printf '%s\n' "$INSTALL_DIR" > "$LD_CONFIG_FILE"
if command -v ldconfig >/dev/null 2>&1; then
    ldconfig
fi

log_success "Set SS_PATH=${SS_PATH}"
log_success "Set SHARDSCRIPT=${SHARDSCRIPT}"
log_success "Prepended ${INSTALL_DIR} to LD_LIBRARY_PATH"
log_success "ShardScript ${RELEASE_TAG} installed successfully."
log_info "Open a new terminal, or run 'source ${PROFILE_FILE}' to use the updated environment."
log_info "Run 'shard --help' to verify the installation."