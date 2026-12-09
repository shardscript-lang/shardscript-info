#!/usr/bin/env bash
set -euo pipefail

# ShardScript Linux installer
# Queries the official ShardScript GitHub repository for the latest published release,
# downloads the Linux archive, extracts it into /opt/shardscript, creates the SHARDSCRIPT
# environment variable, and symlinks 'shard' into /usr/local/bin.
#
# Set RELEASE_TAG to install a specific version, or pass -v/--version:
#   RELEASE_TAG=0.5.1 bash install-shardscript.sh
#   bash install-shardscript.sh -v 0.5.1

INSTALL_DIR="${INSTALL_DIR:-/opt/shardscript}"
SYMLINK_DIR="${SYMLINK_DIR:-/usr/local/bin}"
PROFILE_FILE="/etc/profile.d/shardscript.sh"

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

# Allow the user to override the release tag on the command line.
RELEASE_TAG="${RELEASE_TAG:-}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        -v|--version)
            RELEASE_TAG="$2"
            shift 2
            ;;
        -h|--help)
            cat <<EOF
Usage: $0 [OPTIONS]

Options:
  -v, --version TAG   Install a specific release tag instead of the latest.
  -h, --help          Show this help message.

Environment variables:
  INSTALL_DIR         Installation directory (default: /opt/shardscript).
  SYMLINK_DIR         Directory for the 'shard' symlink (default: /usr/local/bin).
  RELEASE_TAG         Release tag to install (alternative to -v).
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
    local api_url="https://api.github.com/repos/shardscript-info//ShardScript/releases/latest"
    local tag
    tag="$(curl -fsSL "$api_url" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    if [[ -z "$tag" ]]; then
        log_error "Failed to query the latest ShardScript release from GitHub. Set RELEASE_TAG or use -v to skip this check."
        exit 1
    fi
    printf '%s\n' "$tag"
}

if [[ -z "$RELEASE_TAG" ]]; then
    RELEASE_TAG="$(fetch_latest_tag)"
    log_info "Latest release is ${RELEASE_TAG}"
else
    log_info "Installing requested release ${RELEASE_TAG}"
fi

ASSET_NAME="shardscript-${RELEASE_TAG}-linux.tar.gz"
DOWNLOAD_URL="https://github.com/shardscript-info//ShardScript/releases/download/${RELEASE_TAG}/${ASSET_NAME}"

# Root privileges are required to write to /opt, /usr/local/bin, and /etc/profile.d.
if [[ "$EUID" -ne 0 ]]; then
    log_error "This installer must run as root. Try: sudo bash install-shardscript.sh"
    exit 1
fi

# Verify required tools are available.
for tool in curl tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        log_error "Required tool '$tool' is not installed. Install it and run the script again."
        exit 1
    fi
done

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT

TEMP_ARCHIVE="${TEMP_DIR}/${ASSET_NAME}"

# Download the release archive.
log_info "Downloading ${ASSET_NAME} from GitHub ..."
if ! curl -fsSL "$DOWNLOAD_URL" -o "$TEMP_ARCHIVE"; then
    log_error "Failed to download ShardScript from ${DOWNLOAD_URL}. Ensure the release tag '${RELEASE_TAG}' exists and you have network access."
    exit 1
fi

ARCHIVE_SIZE="$(stat -c%s "$TEMP_ARCHIVE" 2>/dev/null || stat -f%z "$TEMP_ARCHIVE" 2>/dev/null)"
if [[ "$ARCHIVE_SIZE" -eq 0 ]]; then
    log_error "Downloaded archive is empty."
    exit 1
fi
log_info "Downloaded ${ARCHIVE_SIZE} bytes"

# Prepare the install directory.
if [[ -d "$INSTALL_DIR" ]]; then
    log_warn "Install directory already exists: ${INSTALL_DIR}"
    log_warn "Existing files will be overwritten by the archive contents."
else
    mkdir -p "$INSTALL_DIR"
    log_info "Created installation directory: ${INSTALL_DIR}"
fi

# Extract the archive into the install directory.
log_info "Extracting archive to ${INSTALL_DIR} ..."
tar -xzf "$TEMP_ARCHIVE" -C "$INSTALL_DIR"

# Ensure the interpreter is executable.
SHARD_BINARY="${INSTALL_DIR}/shard"
if [[ ! -f "$SHARD_BINARY" ]]; then
    log_error "Installation appears incomplete: 'shard' was not found at ${SHARD_BINARY}"
    exit 1
fi
chmod +x "$SHARD_BINARY"
log_success "Found interpreter at ${SHARD_BINARY}"

# Create a system-wide symlink so 'shard' is on PATH.
if [[ -d "$SYMLINK_DIR" ]]; then
    ln -sf "$SHARD_BINARY" "${SYMLINK_DIR}/shard"
    log_success "Created symlink: ${SYMLINK_DIR}/shard -> ${SHARD_BINARY}"
else
    log_warn "Symlink directory does not exist: ${SYMLINK_DIR}. 'shard' will not be on PATH."
fi

# Persist the SHARDSCRIPT environment variable for all users.
cat > "$PROFILE_FILE" <<EOF
# ShardScript environment variables
export SHARDSCRIPT="${INSTALL_DIR}"
EOF

# Apply the environment variable to the current shell so the user can verify immediately.
export SHARDSCRIPT="$INSTALL_DIR"
echo "/opt/shardscript/" > /etc/ld.so.conf.d/shardscript_libs.conf
ldconfig

log_success "Set SHARDSCRIPT=${INSTALL_DIR}"
log_success "ShardScript ${RELEASE_TAG} installed successfully."
log_info "Open a new terminal, or run 'source ${PROFILE_FILE}' to use the updated environment."
log_info "Run 'shard --help' to verify the installation."
