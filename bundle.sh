#!/usr/bin/env bash
# bundle.sh — Captures your Neovim environment for airgapped deployment
#
# Run this on your ONLINE machine AFTER:
#   1. :Lazy sync      (all plugins installed)
#   2. :MasonInstall   (all LSPs, formatters, linters installed)
#   3. :TSInstall      (all treesitter parsers installed)
#
# Output: nvim-airgapped-bundle.tar.gz  (~500 MB – 2 GB uncompressed)
#
# Usage: ./bundle.sh [output-directory]
#        ./bundle.sh ~/transfers/

set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; RESET='\033[0m'
info()  { echo -e "${BLUE}[INFO]${RESET}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${RESET}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
die()   { echo -e "${RED}[ERR ]${RESET}  $*" >&2; exit 1; }
step()  { echo -e "\n${BOLD}── $* ──${RESET}"; }

# ─── Configuration ────────────────────────────────────────────────────────────
BUNDLE_NAME="nvim-airgapped-bundle"
ARCHIVE_NAME="${BUNDLE_NAME}.tar.gz"
NVIM_RELEASE_URL="https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz"

# Mason binary names for the configured LSPs and tools
# (Mason package name != binary name in several cases)
EXPECTED_MASON_BINS=(
  # LSP servers
  "lua-language-server"
  "pyright"
  "typescript-language-server"
  "gopls"
  "vscode-json-language-server"
  "ansible-language-server"
  # Formatters / linters
  "stylua"
  "black"
  "isort"
  "pylint"
  "prettierd"
  "shfmt"
  "yamllint"
  "jsonlint"
  "ansible-lint"
  # Note: 'dlv' (Delve) is excluded — kickstart.plugins.debug is commented out
)

# ─── Library functions ────────────────────────────────────────────────────────

# check_expected_mason_bins <mason_bin_dir>
# Prints the name of each missing binary (one per line).
# Returns 0 when all expected binaries are present, 1 otherwise.
check_expected_mason_bins() {
  local mason_bin_dir="$1"
  local missing=()

  for bin in "${EXPECTED_MASON_BINS[@]}"; do
    if [[ ! -f "${mason_bin_dir}/${bin}" && ! -L "${mason_bin_dir}/${bin}" ]]; then
      missing+=("${bin}")
    fi
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    for m in "${missing[@]}"; do
      echo "${m}"
    done
    return 1
  fi
  return 0
}

# ─── Main execution guard ─────────────────────────────────────────────────────
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then

  OUTPUT_DIR="${1:-.}"
  XDG_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
  XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
  NVIM_CONFIG_DIR="${XDG_CONFIG}/nvim"
  NVIM_DATA_DIR="${XDG_DATA}/nvim"
  LAZY_DIR="${NVIM_DATA_DIR}/lazy"
  MASON_DIR="${NVIM_DATA_DIR}/mason"

  # ─── Banner ─────────────────────────────────────────────────────────────────
  echo -e "${BOLD}"
  echo "╔══════════════════════════════════════════════╗"
  echo "║   Neovim Airgapped Bundle Creator            ║"
  echo "╚══════════════════════════════════════════════╝"
  echo -e "${RESET}"

  # ─── Preflight checks ───────────────────────────────────────────────────────
  step "Preflight checks"

  command -v nvim  &>/dev/null || die "nvim not found — install Neovim first"
  command -v curl  &>/dev/null || die "curl not found"
  command -v tar   &>/dev/null || die "tar not found"
  command -v git   &>/dev/null || die "git not found"

  NVIM_VERSION=$(nvim --version | head -1)
  info "Neovim (current): ${NVIM_VERSION}"

  [[ -d "${NVIM_CONFIG_DIR}" ]]  || die "Config not found at ${NVIM_CONFIG_DIR} — is Neovim configured?"
  [[ -d "${LAZY_DIR}" ]]         || die "Lazy plugins not found at ${LAZY_DIR} — run :Lazy sync first"
  [[ -d "${MASON_DIR}" ]]        || die "Mason directory not found at ${MASON_DIR} — run :Mason first"

  PLUGIN_COUNT=$(find "${LAZY_DIR}" -maxdepth 1 -mindepth 1 -type d | wc -l)
  ok "Found ${PLUGIN_COUNT} lazy plugins"

  MASON_BIN_DIR="${MASON_DIR}/bin"
  MISSING_TOOLS_OUTPUT="$(check_expected_mason_bins "${MASON_BIN_DIR}" || true)"

  if [[ -n "${MISSING_TOOLS_OUTPUT}" ]]; then
    warn "The following Mason tools were NOT found in ${MASON_BIN_DIR}:"
    while IFS= read -r tool; do
      echo "    - ${tool}"
    done <<< "${MISSING_TOOLS_OUTPUT}"
    warn "Open Neovim, run :Mason, and install missing tools before bundling."
    echo -n "Continue anyway? [y/N] "
    read -r answer
    [[ "${answer,,}" == "y" ]] || { echo "Aborted."; exit 1; }
  else
    ok "All expected Mason tools found"
  fi

  PARSER_DIR="${LAZY_DIR}/nvim-treesitter/parser"
  SITE_PARSER_DIR="${NVIM_DATA_DIR}/site/parser"
  PARSER_COUNT=0
  if [[ -d "${PARSER_DIR}" ]]; then
    PARSER_COUNT=$(find "${PARSER_DIR}" -name "*.so" | wc -l)
    ok "Found ${PARSER_COUNT} compiled Treesitter parsers (lazy dir)"
  fi
  SITE_PARSER_COUNT=0
  if [[ -d "${SITE_PARSER_DIR}" ]]; then
    SITE_PARSER_COUNT=$(find "${SITE_PARSER_DIR}" -name "*.so" | wc -l)
    ok "Found ${SITE_PARSER_COUNT} compiled Treesitter parsers (site dir)"
  fi
  if [[ ${PARSER_COUNT} -eq 0 && ${SITE_PARSER_COUNT} -eq 0 ]]; then
    warn "No Treesitter parsers found — run :TSInstall first"
  fi

  mkdir -p "${OUTPUT_DIR}" || die "Cannot create output directory: ${OUTPUT_DIR}"

  # ─── Create working directory ────────────────────────────────────────────────
  WORK_DIR=$(mktemp -d)
  BUNDLE_DIR="${WORK_DIR}/${BUNDLE_NAME}"
  # Clean up on exit, Ctrl-C, or SIGTERM
  _bundle_cleanup() { [[ -n "${WORK_DIR:-}" ]] && rm -rf "${WORK_DIR}"; }
  trap '_bundle_cleanup' EXIT INT TERM

  mkdir -p \
    "${BUNDLE_DIR}/neovim" \
    "${BUNDLE_DIR}/config" \
    "${BUNDLE_DIR}/data/lazy" \
    "${BUNDLE_DIR}/data/mason" \
    "${BUNDLE_DIR}/data/site-parser"

  # ─── Download latest Neovim ──────────────────────────────────────────────────
  step "Downloading latest Neovim"
  info "Fetching: ${NVIM_RELEASE_URL}"
  # Use progress bar only when writing to a real terminal; --silent --show-error
  # avoids garbled output when stdout is piped or redirected (CI, tee, logs).
  # -f: fail on HTTP errors (4xx/5xx) instead of writing the error body to disk.
  CURL_PROGRESS="--silent --show-error"
  [[ -t 1 ]] && CURL_PROGRESS="--progress-bar"
  curl -fL ${CURL_PROGRESS} "${NVIM_RELEASE_URL}" -o "${BUNDLE_DIR}/neovim/nvim-linux-x86_64.tar.gz" \
    || die "Failed to download Neovim from ${NVIM_RELEASE_URL}"
  BUNDLED_NVIM_VERSION=$(tar -tzf "${BUNDLE_DIR}/neovim/nvim-linux-x86_64.tar.gz" 2>/dev/null | head -1 | cut -d/ -f1 || echo "unknown")
  ok "Downloaded: ${BUNDLED_NVIM_VERSION}"

  # ─── Copy Neovim config ──────────────────────────────────────────────────────
  step "Copying Neovim config"
  info "Source: ${NVIM_CONFIG_DIR}"
  # rsync -aL resolves symlinks (handles dotfiles-managed configs) and detects
  # symlink cycles — cp -rL does not and will loop infinitely on cycles.
  if command -v rsync &>/dev/null; then
    rsync -aL "${NVIM_CONFIG_DIR}/" "${BUNDLE_DIR}/config/"
  else
    cp -rL "${NVIM_CONFIG_DIR}/." "${BUNDLE_DIR}/config/"
  fi
  CONFIG_SIZE=$(du -sh "${BUNDLE_DIR}/config" | cut -f1)
  ok "Config copied (${CONFIG_SIZE})"

  # ─── Copy lazy plugins (strip .git to save space) ───────────────────────────
  step "Copying lazy plugins"
  info "Stripping .git history (lazy.nvim won't use it in airgapped mode)"
  PLUGIN_COUNT=0
  while IFS= read -r plugin_dir; do
    plugin_name=$(basename "${plugin_dir}")
    dest="${BUNDLE_DIR}/data/lazy/${plugin_name}"
    if command -v rsync &>/dev/null; then
      rsync -a --exclude='.git' "${plugin_dir}/" "${dest}/"
    else
      cp -r "${plugin_dir}" "${dest}"
      rm -rf "${dest}/.git"
    fi
    PLUGIN_COUNT=$((PLUGIN_COUNT + 1))
  done < <(find "${LAZY_DIR}" -maxdepth 1 -mindepth 1 -type d)

  LAZY_SIZE=$(du -sh "${BUNDLE_DIR}/data/lazy" | cut -f1)
  ok "Copied ${PLUGIN_COUNT} plugins (${LAZY_SIZE})"

  # ─── Copy Mason packages ─────────────────────────────────────────────────────
  step "Copying Mason packages"
  info "Source: ${MASON_DIR}"
  # Preserve symlinks (rsync -a, cp -a). Mason's bin/* are symlinks to scripts
  # inside packages/ that use relative require('./dist/...') paths — resolving
  # the symlinks (rsync -aL) flattens the script into bin/ where relative paths
  # no longer resolve. install.sh fixes the absolute symlink targets post-copy.
  if command -v rsync &>/dev/null; then
    rsync -a "${MASON_DIR}/" "${BUNDLE_DIR}/data/mason/"
  else
    cp -a "${MASON_DIR}/." "${BUNDLE_DIR}/data/mason/"
  fi
  MASON_SIZE=$(du -sh "${BUNDLE_DIR}/data/mason" | cut -f1)
  ok "Mason packages copied (${MASON_SIZE})"

  # ─── Copy site parsers (newer nvim-treesitter installs here) ─────────────────
  step "Copying Treesitter site parsers"
  SITE_PARSER_DIR="${NVIM_DATA_DIR}/site/parser"
  if [[ -d "${SITE_PARSER_DIR}" ]]; then
    cp "${SITE_PARSER_DIR}/"*.so "${BUNDLE_DIR}/data/site-parser/" 2>/dev/null || true
    SITE_PARSER_BUNDLED=$(find "${BUNDLE_DIR}/data/site-parser" -name "*.so" | wc -l)
    ok "Copied ${SITE_PARSER_BUNDLED} site parsers"
  else
    info "No site/parser directory found (older nvim-treesitter install style)"
  fi

  # ─── Write manifest ──────────────────────────────────────────────────────────
  step "Writing manifest"
  SOURCE_OS=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME}" || uname -s)
  # Strip newlines from HOME before embedding — a HOME with an embedded newline
  # could inject a spurious manifest field that confuses parse_manifest_field.
  SAFE_HOME="${HOME//$'\n'/ }"
  cat > "${BUNDLE_DIR}/manifest.txt" <<EOF
# Neovim Airgapped Bundle Manifest
# ─────────────────────────────────
Generated:        $(date -u +"%Y-%m-%d %H:%M:%S UTC")
Source machine:   $(uname -srm)
Source OS:        ${SOURCE_OS}
Source user home: ${SAFE_HOME}
Neovim installed: ${NVIM_VERSION}
Neovim bundled:   ${BUNDLED_NVIM_VERSION}

# Sizes
Config:    $(du -sh "${BUNDLE_DIR}/config"       | cut -f1)
Plugins:   $(du -sh "${BUNDLE_DIR}/data/lazy"    | cut -f1)
Mason:     $(du -sh "${BUNDLE_DIR}/data/mason"        | cut -f1)
Parsers:   $(du -sh "${BUNDLE_DIR}/data/site-parser" | cut -f1)
Neovim:    $(du -sh "${BUNDLE_DIR}/neovim"           | cut -f1)

# Plugins (${PLUGIN_COUNT} total)
$(ls "${BUNDLE_DIR}/data/lazy" | sort)

# Mason binaries
$(ls "${BUNDLE_DIR}/data/mason/bin" 2>/dev/null | sort || echo "(none)")

# Treesitter parsers (site)
$(ls "${BUNDLE_DIR}/data/site-parser" 2>/dev/null | sort || echo "(none)")

# Treesitter parsers (lazy)
$(ls "${BUNDLE_DIR}/data/lazy/nvim-treesitter/parser" 2>/dev/null | sort || echo "(none)")
EOF
  ok "manifest.txt written"

  # ─── Create archive ──────────────────────────────────────────────────────────
  step "Creating archive"
  FINAL_ARCHIVE="${OUTPUT_DIR}/${ARCHIVE_NAME}"
  info "Compressing to: ${FINAL_ARCHIVE}"
  info "This may take several minutes for large bundles..."
  tar -czf "${FINAL_ARCHIVE}" -C "${WORK_DIR}" "${BUNDLE_NAME}"
  ARCHIVE_SIZE=$(du -sh "${FINAL_ARCHIVE}" | cut -f1)
  ok "Archive: ${FINAL_ARCHIVE} (${ARCHIVE_SIZE})"

  # ─── Checksum ────────────────────────────────────────────────────────────────
  # Write a sha256sum-compatible sidecar next to the archive. install.sh uses it
  # to detect bundle corruption or tampering before extracting. Transferring the
  # .sha256 via a separate channel (or comparing the printed hash out-of-band)
  # protects against an attacker who modifies both in transit.
  step "Computing checksum"
  SHA_FILE="${FINAL_ARCHIVE}.sha256"
  # Run from the archive directory so the sidecar records a basename (portable
  # when the bundle is moved to another path on the target machine).
  (cd "$(dirname "${FINAL_ARCHIVE}")" && sha256sum "$(basename "${FINAL_ARCHIVE}")" > "${SHA_FILE}")
  SHA256=$(cut -d' ' -f1 < "${SHA_FILE}")
  ok "SHA256: ${SHA256}"
  ok "Checksum: ${SHA_FILE}"

  # ─── Done ────────────────────────────────────────────────────────────────────
  echo ""
  echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════════╗${RESET}"
  echo -e "${GREEN}${BOLD}║   Bundle complete!                           ║${RESET}"
  echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════╝${RESET}"
  echo ""
  echo -e "  File:    ${BOLD}${FINAL_ARCHIVE}${RESET}  (${ARCHIVE_SIZE})"
  echo -e "  SHA256:  ${SHA256}"
  echo ""
  echo "  Transfer these files to the airgapped machine:"
  echo -e "    1. ${BOLD}${ARCHIVE_NAME}${RESET}"
  echo -e "    2. ${BOLD}${ARCHIVE_NAME}.sha256${RESET}  (integrity check — transfer separately)"
  echo -e "    3. ${BOLD}install.sh${RESET}"
  echo -e "    4. ${BOLD}verify.sh${RESET}"
  echo ""
  echo -e "  Then on the airgapped machine:"
  echo -e "    ${BOLD}chmod +x install.sh verify.sh${RESET}"
  echo -e "    ${BOLD}bash install.sh${RESET}"
  echo ""

fi
