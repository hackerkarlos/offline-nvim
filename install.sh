#!/usr/bin/env bash
# install.sh — Installs the airgapped Neovim bundle on Ubuntu 24.04
#
# Handles existing Neovim installations gracefully:
#   - Detects apt-installed nvim, previously bundled installs, and existing configs
#   - Offers to backup existing config/data before overwriting
#   - Installs the latest Neovim to /opt/ (bypasses the old apt version)
#
# Usage:
#   bash install.sh                                    # auto-detect bundle in same dir
#   bash install.sh /path/to/nvim-airgapped-bundle.tar.gz

set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; RESET='\033[0m'
info()    { echo -e "${BLUE}[INFO]${RESET}  $*"; }
ok()      { echo -e "${GREEN}[ OK ]${RESET}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
die()     { echo -e "${RED}[ERR ]${RESET}  $*" >&2; exit 1; }
step()    { echo -e "\n${BOLD}── $* ──${RESET}"; }
ask()     { echo -e "${YELLOW}[?]${RESET}    $*"; }

# ─── Configuration (module-level constants) ────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE_NAME="nvim-airgapped-bundle"

# ─── Library functions ────────────────────────────────────────────────────────

# _sed_escape_lhs <string>
# Escapes characters special in sed's search (LHS) pattern when delimiter is '|'.
_sed_escape_lhs() { printf '%s' "$1" | sed 's/[|[\.*^$]/\\&/g'; }

# _sed_escape_rhs <string>
# Escapes characters special in sed's replacement (RHS): '&', '\', and '|'.
_sed_escape_rhs() { printf '%s' "$1" | sed 's/[|&\\/]/\\&/g'; }

# parse_manifest_field <manifest_file> <key>
# Prints the trimmed value for the given key from a manifest.txt file.
# Outputs an empty string (and exits 0) if the key is absent or the file
# does not exist.
# Uses awk with literal string matching — no regex interpretation of the key.
parse_manifest_field() {
  local manifest_file="$1"
  local key="$2"
  if [[ ! -f "${manifest_file}" ]]; then
    echo ""
    return 0
  fi
  # awk index() does literal (non-regex) prefix matching — safe for any key value
  local raw
  raw="$(awk -v k="${key}:" 'index($0, k) == 1 { print substr($0, length(k)+1); exit }' \
    "${manifest_file}" 2>/dev/null || true)"
  # xargs trims leading/trailing whitespace without word-splitting issues
  echo "${raw}" | xargs 2>/dev/null || echo ""
}

# find_bundle_file <explicit_path>
# If explicit_path is non-empty and the file exists, prints it and returns 0.
# Otherwise searches: SCRIPT_DIR first, then CWD (as an absolute path).
# Returns non-zero and prints nothing when no bundle is found.
find_bundle_file() {
  local explicit="$1"

  if [[ -n "${explicit}" ]]; then
    if [[ -f "${explicit}" ]]; then
      echo "${explicit}"
      return 0
    else
      return 1
    fi
  fi

  # Auto-detect — use absolute paths so CWD is unambiguous
  local candidate
  for candidate in \
    "${SCRIPT_DIR}/${BUNDLE_NAME}.tar.gz" \
    "${PWD}/${BUNDLE_NAME}.tar.gz"; do
    if [[ -f "${candidate}" ]]; then
      echo "${candidate}"
      return 0
    fi
  done
  return 1
}

# rewrite_paths_in_text_files <old> <new> <root>
# Rewrites every occurrence of <old> to <new> in files under <root> that are
# both text and contain <old>. Uses `grep -rlIF` (I = skip binaries) to find
# candidates in one pass — much faster than walking every file with `file`.
# Prints the count of files modified.
rewrite_paths_in_text_files() {
  local old="$1"
  local new="$2"
  local root="$3"
  local count=0

  [[ -d "${root}" ]] || { echo "0"; return 0; }

  local escaped_old escaped_new
  escaped_old="$(_sed_escape_lhs "${old}")"
  escaped_new="$(_sed_escape_rhs "${new}")"

  local f
  while IFS= read -r f; do
    # Skip symlinks — retarget_mason_symlinks owns them.
    [[ -L "${f}" ]] && continue
    # grep -I rules out most binaries, but files with no null byte in line 1 and
    # an ELF-ish magic (e.g. gopls stripped binaries embedding paths) slip past.
    # Second check with `file` rejects anything not reported as text.
    file "${f}" 2>/dev/null | grep -q "text" || continue
    sed -i "s|${escaped_old}|${escaped_new}|g" "${f}"
    count=$((count + 1))
  done < <(grep -rlIF --null "${old}" "${root}" 2>/dev/null | tr '\0' '\n')

  echo "${count}"
  return 0
}

# fix_mason_paths <old_data_path> <new_data_path> <mason_bin_dir>
# Back-compat shim — rewrites paths in mason/bin/ only. Tests cover this name.
fix_mason_paths() {
  rewrite_paths_in_text_files "$1" "$2" "$3"
}

# retarget_mason_symlinks <old_data_path> <new_data_path> <mason_root>
# Mason bin/* are symlinks to scripts inside packages/; targets are absolute
# paths rooted at the source user's home. Rewrite every absolute symlink whose
# target lived inside the old mason tree so it points at the new tree.
# Prints the count of symlinks retargeted.
retarget_mason_symlinks() {
  local old_data_path="$1"
  local new_data_path="$2"
  local mason_root="$3"
  local count=0
  local old_mason="${old_data_path}/mason"
  local new_mason="${new_data_path}/mason"

  [[ -d "${mason_root}" ]] || { echo "0"; return 0; }

  local link target new_target
  while IFS= read -r link; do
    target="$(readlink "${link}")"
    # Only retarget absolute paths that lived under the old mason tree.
    # Relative links survive the move as-is; external absolute links (e.g. to
    # /usr/bin/python3) are left alone because they resolve on the target too.
    [[ "${target}" = "${old_mason}/"* ]] || continue
    new_target="${new_mason}/${target#${old_mason}/}"
    ln -sfn "${new_target}" "${link}"
    count=$((count + 1))
  done < <(find "${mason_root}" -type l 2>/dev/null)

  echo "${count}"
  return 0
}

# create_registry_link <mason_dir>
# Creates mason_dir/registry pointing to the downloaded registry snapshot.
# Falls back to an empty stub directory when no snapshot is present.
# Does nothing if the path already exists.
# mason_dir MUST be an absolute path (resolved via realpath before passing).
create_registry_link() {
  # Resolve to absolute path so the symlink target is always valid regardless
  # of the caller's working directory.
  local mason_dir
  mason_dir="$(realpath "${1}" 2>/dev/null)" || mason_dir="$1"
  local registry_link="${mason_dir}/registry"
  local registries_dir="${mason_dir}/registries"

  # Already exists — honour it and do nothing
  if [[ -e "${registry_link}" ]]; then
    return 0
  fi

  if [[ -d "${registries_dir}" ]]; then
    local actual_registry
    actual_registry="$(find "${registries_dir}" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | head -1)"
    if [[ -n "${actual_registry}" ]]; then
      ln -sf "${actual_registry}" "${registry_link}"
      return 0
    fi
  fi

  # No registry snapshot found — create empty stub so Mason doesn't error
  mkdir -p "${registry_link}/packages"
  return 0
}

# ─── Main execution guard ─────────────────────────────────────────────────────
# When sourced for testing, none of the code below runs.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then

  BUNDLE_FILE="${1:-}"
  XDG_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
  XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
  NVIM_CONFIG_DIR="${XDG_CONFIG}/nvim"
  NVIM_DATA_DIR="${XDG_DATA}/nvim"
  NVIM_INSTALL_DIR="/opt/nvim-linux-x86_64"
  NVIM_BIN="/usr/local/bin/nvim"
  TIMESTAMP=$(date +"%Y%m%d_%H%M%S")

  # ─── Banner ─────────────────────────────────────────────────────────────────
  echo -e "${BOLD}"
  echo "╔══════════════════════════════════════════════╗"
  echo "║   Neovim Airgapped Installer                 ║"
  echo "║   Target: Ubuntu 24.04 x86_64                ║"
  echo "╚══════════════════════════════════════════════╝"
  echo -e "${RESET}"

  # ─── Find the bundle ──────────────────────────────────────────────────────
  step "Locating bundle"

  BUNDLE_FILE="$(find_bundle_file "${BUNDLE_FILE}")" || \
    die "Bundle not found. Pass the path explicitly:\n    bash install.sh /path/to/${BUNDLE_NAME}.tar.gz"

  BUNDLE_FILE="$(realpath "${BUNDLE_FILE}")"
  BUNDLE_SIZE=$(du -sh "${BUNDLE_FILE}" | cut -f1)
  ok "Found bundle: ${BUNDLE_FILE} (${BUNDLE_SIZE})"

  # ─── Verify checksum ────────────────────────────────────────────────────
  # If a .sha256 sidecar is present, verify the bundle before extracting.
  # This catches transfer corruption and tampering. Absent sidecar is a
  # warning, not a hard failure, so older bundles still install.
  step "Verifying bundle integrity"
  SHA_FILE="${BUNDLE_FILE}.sha256"
  if [[ -f "${SHA_FILE}" ]]; then
    # sha256sum -c expects paths relative to CWD — run from the bundle's dir so
    # the basename recorded by bundle.sh resolves correctly.
    if (cd "$(dirname "${BUNDLE_FILE}")" && sha256sum -c --status "${SHA_FILE}"); then
      ok "SHA256 verified"
    else
      die "SHA256 check FAILED — bundle is corrupt or tampered. Re-transfer and retry."
    fi
  else
    warn "No .sha256 sidecar found next to bundle — skipping integrity check"
    warn "Expected: ${SHA_FILE}"
    warn "For airgapped deployments, transfer the .sha256 file alongside the bundle"
  fi

  # ─── Extract bundle to temp dir ─────────────────────────────────────────
  step "Extracting bundle"
  WORK_DIR=$(mktemp -d)
  _install_cleanup() { [[ -n "${WORK_DIR:-}" ]] && rm -rf "${WORK_DIR}"; }
  trap '_install_cleanup' EXIT INT TERM

  info "Extracting ${BUNDLE_FILE} ..."
  # --no-same-owner / --no-same-permissions: prevents setuid bits or root-owned
  # files being restored from a potentially tampered bundle.
  tar --no-same-owner --no-same-permissions -xzf "${BUNDLE_FILE}" -C "${WORK_DIR}"

  EXTRACT_DIR="${WORK_DIR}/${BUNDLE_NAME}"
  [[ -d "${EXTRACT_DIR}" ]] || die "Bundle structure unexpected — missing '${BUNDLE_NAME}/' directory inside tarball"
  ok "Extracted to ${EXTRACT_DIR}"

  # Read manifest
  MANIFEST_FILE="${EXTRACT_DIR}/manifest.txt"
  BUNDLED_NVIM="$(parse_manifest_field "${MANIFEST_FILE}" "Neovim bundled" || echo "unknown")"
  SOURCE_HOME="$(parse_manifest_field "${MANIFEST_FILE}" "Source user home" || echo "")"
  [[ -n "${BUNDLED_NVIM}" ]] || BUNDLED_NVIM="unknown"
  info "Bundled Neovim version:  ${BUNDLED_NVIM}"
  info "Bundle was created from: ${SOURCE_HOME:-unknown}"

  # ─── Detect existing Neovim installations ───────────────────────────────
  step "Detecting existing Neovim installations"

  HAS_APT_NVIM=false
  HAS_OPT_NVIM=false
  HAS_CONFIG=false
  HAS_DATA=false

  if command -v nvim &>/dev/null; then
    EXISTING_NVIM_VERSION=$(nvim --version | head -1)
    EXISTING_NVIM_PATH=$(command -v nvim)
    info "Found existing Neovim: ${EXISTING_NVIM_VERSION} (${EXISTING_NVIM_PATH})"
    if dpkg -l neovim &>/dev/null; then
      HAS_APT_NVIM=true
      warn "Neovim is installed via apt (likely old version) — will be superseded by /usr/local/bin/nvim"
    fi
  fi

  if [[ -d "${NVIM_INSTALL_DIR}" ]]; then
    HAS_OPT_NVIM=true
    EXISTING_OPT_VER=$("${NVIM_INSTALL_DIR}/bin/nvim" --version 2>/dev/null | head -1 || echo "unknown")
    info "Found existing bundle install: ${NVIM_INSTALL_DIR} (${EXISTING_OPT_VER})"
  fi

  if [[ -d "${NVIM_CONFIG_DIR}" ]]; then
    HAS_CONFIG=true
    CONFIG_SIZE=$(du -sh "${NVIM_CONFIG_DIR}" | cut -f1)
    info "Found existing Neovim config: ${NVIM_CONFIG_DIR} (${CONFIG_SIZE})"
  fi

  if [[ -d "${NVIM_DATA_DIR}" ]]; then
    HAS_DATA=true
    DATA_SIZE=$(du -sh "${NVIM_DATA_DIR}" | cut -f1)
    info "Found existing Neovim data: ${NVIM_DATA_DIR} (${DATA_SIZE})"
  fi

  # ─── Ask user about backup / overwrite ─────────────────────────────────
  DO_BACKUP=false
  if [[ "${HAS_CONFIG}" == true || "${HAS_DATA}" == true || "${HAS_OPT_NVIM}" == true ]]; then
    echo ""
    echo -e "  ${BOLD}Existing installation detected.${RESET}"
    echo "  Choose how to handle it:"
    echo "    [1] Backup existing config/data, then install  (recommended)"
    echo "    [2] Overwrite existing config/data (destructive — no backup)"
    echo "    [3] Abort"
    echo ""
    while true; do
      ask "Your choice [1/2/3]:"
      read -r CHOICE
      case "${CHOICE}" in
        1) DO_BACKUP=true;  break ;;
        2) DO_BACKUP=false; break ;;
        3) echo "Aborted."; exit 0 ;;
        *) echo "  Please enter 1, 2, or 3." ;;
      esac
    done
  fi

  # Perform backups
  if [[ "${DO_BACKUP}" == true ]]; then
    step "Backing up existing installation"
    if [[ "${HAS_CONFIG}" == true ]]; then
      BACKUP_CONFIG="${NVIM_CONFIG_DIR}.backup.${TIMESTAMP}"
      mv "${NVIM_CONFIG_DIR}" "${BACKUP_CONFIG}"
      ok "Config backed up to: ${BACKUP_CONFIG}"
    fi
    if [[ "${HAS_DATA}" == true ]]; then
      BACKUP_DATA="${NVIM_DATA_DIR}.backup.${TIMESTAMP}"
      mv "${NVIM_DATA_DIR}" "${BACKUP_DATA}"
      ok "Data backed up to:   ${BACKUP_DATA}"
    fi
    if [[ "${HAS_OPT_NVIM}" == true ]]; then
      BACKUP_OPT="${NVIM_INSTALL_DIR}.backup.${TIMESTAMP}"
      sudo mv "${NVIM_INSTALL_DIR}" "${BACKUP_OPT}"
      ok "Neovim install backed up to: ${BACKUP_OPT}"
    fi
  else
    if [[ "${HAS_CONFIG}" == true ]]; then
      rm -rf "${NVIM_CONFIG_DIR}"
      info "Removed existing config"
    fi
    if [[ "${HAS_DATA}" == true ]]; then
      rm -rf "${NVIM_DATA_DIR}"
      info "Removed existing data"
    fi
    if [[ "${HAS_OPT_NVIM}" == true ]]; then
      sudo rm -rf "${NVIM_INSTALL_DIR}"
      info "Removed existing Neovim install from /opt"
    fi
  fi

  # ─── Install system dependencies ────────────────────────────────────────
  step "Installing system dependencies"
  info "Using local apt repositories only..."

  APT_PACKAGES=(
    git make unzip gcc ripgrep xclip nodejs npm
    python3 python3-pip golang-go
  )

  PKGS_TO_INSTALL=()
  for pkg in "${APT_PACKAGES[@]}"; do
    # dpkg-query checks for "install ok installed" — more reliable than
    # 'dpkg -l' which returns 0 even for 'rc' (removed but config-remaining) state.
    if dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null | grep -q "^install ok installed"; then
      info "Already installed: ${pkg}"
    else
      PKGS_TO_INSTALL+=("${pkg}")
    fi
  done

  if [[ ${#PKGS_TO_INSTALL[@]} -gt 0 ]]; then
    info "Installing: ${PKGS_TO_INSTALL[*]}"
    sudo apt-get install -y "${PKGS_TO_INSTALL[@]}" || {
      warn "Some packages failed to install. Check your local apt mirror."
      warn "Missing packages: ${PKGS_TO_INSTALL[*]}"
      echo -n "Continue anyway? [y/N] "
      read -r CONT
      [[ "${CONT,,}" == "y" ]] || exit 1
    }
  else
    ok "All system packages already installed"
  fi

  # ─── Install Neovim ─────────────────────────────────────────────────────
  step "Installing Neovim"
  NVIM_TARBALL="${EXTRACT_DIR}/neovim/nvim-linux-x86_64.tar.gz"

  [[ -f "${NVIM_TARBALL}" ]] || die "Neovim tarball not found in bundle at: ${NVIM_TARBALL}"

  # Read the tarball listing once into a variable — avoids reading it twice and
  # eliminates SIGPIPE: 'tar | head -1' causes tar to receive SIGPIPE when head
  # exits after one line, which pipefail turns into a fatal exit 141.
  info "Validating Neovim tarball contents..."
  TARBALL_LISTING=$(tar -tzf "${NVIM_TARBALL}" 2>/dev/null) || \
    die "Cannot read Neovim tarball — file may be corrupt"

  # Use here-strings (<<<) instead of echo|cmd pipes — echo on a large variable
  # piped to a command that exits early (head, grep with no matches) causes
  # SIGPIPE on the echo side, which pipefail turns into a fatal exit 141.
  BAD_ENTRIES=$(grep -v '^nvim-linux' <<< "${TARBALL_LISTING}" || true)
  if [[ -n "${BAD_ENTRIES}" ]]; then
    die "Neovim tarball contains unexpected paths — bundle may be tampered:\n${BAD_ENTRIES}"
  fi

  # awk here-string: reads from a temp fd, no pipe, no SIGPIPE possible
  INSTALLED_NVIM_DIR=$(awk -F/ 'NR==1{print $1; exit}' <<< "${TARBALL_LISTING}")
  [[ "${INSTALLED_NVIM_DIR}" =~ ^nvim-linux ]] || \
    die "Unexpected root directory in Neovim tarball: ${INSTALLED_NVIM_DIR}"

  info "Extracting Neovim to /opt/ ..."
  # --no-same-owner --no-same-permissions: prevents privilege escalation via
  # setuid bits or root-owned files in a crafted tarball.
  sudo tar --no-same-owner --no-same-permissions -xzf "${NVIM_TARBALL}" -C /opt/
  # Only rename if the extracted dir doesn't already match the target name
  # (standard Neovim releases extract to nvim-linux-x86_64 which is already correct)
  if [[ "/opt/${INSTALLED_NVIM_DIR}" != "${NVIM_INSTALL_DIR}" ]]; then
    sudo mv "/opt/${INSTALLED_NVIM_DIR}" "${NVIM_INSTALL_DIR}"
  fi
  ok "Neovim extracted to: ${NVIM_INSTALL_DIR}"

  sudo ln -sf "${NVIM_INSTALL_DIR}/bin/nvim" "${NVIM_BIN}"
  ok "Symlink created: ${NVIM_BIN} -> ${NVIM_INSTALL_DIR}/bin/nvim"

  NEW_NVIM_VERSION=$("${NVIM_BIN}" --version | head -1)
  ok "Neovim installed: ${NEW_NVIM_VERSION}"

  if [[ "${HAS_APT_NVIM}" == true ]]; then
    APT_NVIM_PATH=$(dpkg -L neovim 2>/dev/null | grep '/bin/nvim$' || true)
    if [[ "${APT_NVIM_PATH}" == "/usr/bin/nvim" ]]; then
      warn "/usr/bin/nvim (apt) still exists alongside /usr/local/bin/nvim"
      warn "/usr/local/bin takes priority in PATH on Ubuntu — this is fine."
      warn "To remove the apt version: sudo apt-get remove --purge neovim"
    fi
  fi

  # ─── Install Neovim config ───────────────────────────────────────────────
  step "Installing Neovim config"
  CONFIG_SRC="${EXTRACT_DIR}/config"
  [[ -d "${CONFIG_SRC}" ]] || die "Config directory not found in bundle"

  mkdir -p "${NVIM_CONFIG_DIR}"
  cp -r "${CONFIG_SRC}/." "${NVIM_CONFIG_DIR}/"
  ok "Config installed to: ${NVIM_CONFIG_DIR}"

  # ─── Install plugins and Mason data ─────────────────────────────────────
  step "Installing plugins and Mason packages"
  mkdir -p "${NVIM_DATA_DIR}"

  LAZY_SRC="${EXTRACT_DIR}/data/lazy"
  MASON_SRC="${EXTRACT_DIR}/data/mason"

  [[ -d "${LAZY_SRC}" ]]  || die "Lazy plugins directory not found in bundle"
  [[ -d "${MASON_SRC}" ]] || die "Mason directory not found in bundle"

  info "Copying lazy plugins..."
  cp -r "${LAZY_SRC}" "${NVIM_DATA_DIR}/lazy"
  LAZY_COUNT=$(find "${NVIM_DATA_DIR}/lazy" -maxdepth 1 -mindepth 1 -type d | wc -l)
  ok "Installed ${LAZY_COUNT} plugins"

  info "Copying Mason packages..."
  cp -r "${MASON_SRC}" "${NVIM_DATA_DIR}/mason"
  ok "Mason packages installed"

  # Newer nvim-treesitter installs parsers to site/parser (not lazy dir).
  # Use nullglob so the glob expands to nothing (not a literal '*.so') when the
  # source dir has no .so files — otherwise cp would error under set -e.
  SITE_PARSER_SRC="${EXTRACT_DIR}/data/site-parser"
  if [[ -d "${SITE_PARSER_SRC}" ]]; then
    shopt -s nullglob
    site_parsers=("${SITE_PARSER_SRC}"/*.so)
    shopt -u nullglob
    if [[ ${#site_parsers[@]} -gt 0 ]]; then
      mkdir -p "${NVIM_DATA_DIR}/site/parser"
      cp "${site_parsers[@]}" "${NVIM_DATA_DIR}/site/parser/"
      SITE_PARSER_COUNT=$(find "${NVIM_DATA_DIR}/site/parser" -name "*.so" | wc -l)
      ok "Installed ${SITE_PARSER_COUNT} Treesitter site parsers"
    fi
  fi

  # ─── Fix Mason wrapper paths and symlinks ───────────────────────────────
  step "Fixing Mason paths and symlinks"
  MASON_ROOT="${NVIM_DATA_DIR}/mason"
  MASON_BIN_DIR="${MASON_ROOT}/bin"

  if [[ -n "${SOURCE_HOME}" ]] && [[ "${SOURCE_HOME}" != "${HOME}" ]]; then
    OLD_DATA_PATH="${SOURCE_HOME}/.local/share/nvim"
    NEW_DATA_PATH="${NVIM_DATA_DIR}"
    # Guard against an empty new path — would delete every occurrence of the old path
    [[ -n "${NEW_DATA_PATH}" ]] || die "Target data path is empty — cannot rewrite Mason wrappers"
    info "Rewriting paths: ${OLD_DATA_PATH} → ${NEW_DATA_PATH}"

    # 1. Retarget absolute symlinks (mason/bin/* → packages/*, Python venv bin/* → python)
    RELINKED="$(retarget_mason_symlinks "${OLD_DATA_PATH}" "${NEW_DATA_PATH}" "${MASON_ROOT}")"
    info "Retargeted ${RELINKED} symlinks"

    # 2. Rewrite absolute paths embedded in text files (shell wrappers, Python
    #    venv shebangs, Node launchers, etc.) across the whole mason tree.
    FIXED_COUNT="$(rewrite_paths_in_text_files "${OLD_DATA_PATH}" "${NEW_DATA_PATH}" "${MASON_ROOT}")"
    ok "Fixed ${FIXED_COUNT} text files; retargeted ${RELINKED} symlinks"
  else
    ok "Source and target home match — no path rewriting needed"
  fi

  # Make Mason bin files executable — only text (shell/Node wrappers) and ELF binaries.
  # Avoids blindly chmod-ing data files (.json, .lock, etc.) that land in mason/bin.
  while IFS= read -r f; do
    if file "${f}" 2>/dev/null | grep -qE 'text|ELF'; then
      chmod +x "${f}" 2>/dev/null || true
    fi
  done < <(find "${MASON_BIN_DIR}" -maxdepth 1 -type f 2>/dev/null)

  # ─── Fix Mason registry path ─────────────────────────────────────────────
  step "Configuring Mason registry"
  create_registry_link "${NVIM_DATA_DIR}/mason"
  ok "Mason registry configured"

  # ─── Set airgapped flag ──────────────────────────────────────────────────
  step "Setting airgapped flag"
  touch "${NVIM_DATA_DIR}/.airgapped"
  ok "Airgapped flag set: ${NVIM_DATA_DIR}/.airgapped"

  # ─── Add Mason bin to PATH ───────────────────────────────────────────────
  step "Configuring PATH"
  MASON_BIN_PATH="${NVIM_DATA_DIR}/mason/bin"
  # Validate the path before writing it into shell RC files.
  # A $HOME with shell metacharacters (backticks, $(), quotes) would otherwise
  # inject code that executes on every shell startup.
  [[ "${MASON_BIN_PATH}" =~ ^[a-zA-Z0-9/_.-]+$ ]] || \
    die "mason/bin path contains unexpected characters — refusing to write to shell RC: ${MASON_BIN_PATH}"
  PATH_LINE="export PATH=\"\$PATH:${MASON_BIN_PATH}\""

  for SHELL_RC in "${HOME}/.bashrc" "${HOME}/.profile" "${HOME}/.bash_profile"; do
    if [[ -f "${SHELL_RC}" ]]; then
      if ! grep -qF "${MASON_BIN_PATH}" "${SHELL_RC}" 2>/dev/null; then
        echo "" >> "${SHELL_RC}"
        echo "# Neovim Mason tools (added by nvim airgapped installer)" >> "${SHELL_RC}"
        echo "${PATH_LINE}" >> "${SHELL_RC}"
        ok "Added Mason bin to PATH in ${SHELL_RC}"
      else
        info "Mason bin already in ${SHELL_RC}"
      fi
    fi
  done

  export PATH="$PATH:${MASON_BIN_PATH}"

  # ─── Initialize Neovim ──────────────────────────────────────────────────
  step "Initializing Neovim (headless)"
  info "Running headless Neovim to finalize plugin loading..."
  info "This can take 30–60 seconds..."

  NVIM_AIRGAPPED=1 timeout 120 "${NVIM_BIN}" --headless \
    --cmd 'set rtp+=' \
    "+lua vim.g.is_airgapped = true" \
    "+qa" 2>&1 | head -20 || true

  ok "Neovim initialization complete"

  # ─── Summary ────────────────────────────────────────────────────────────
  step "Installation summary"
  echo ""
  echo -e "  ${BOLD}Neovim:${RESET}   $("${NVIM_BIN}" --version | head -1)"
  echo -e "  ${BOLD}Binary:${RESET}   ${NVIM_BIN}"
  echo -e "  ${BOLD}Config:${RESET}   ${NVIM_CONFIG_DIR}"
  echo -e "  ${BOLD}Data:${RESET}     ${NVIM_DATA_DIR}"
  echo -e "  ${BOLD}Plugins:${RESET}  $(find "${NVIM_DATA_DIR}/lazy" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l) installed"
  echo -e "  ${BOLD}Mason:${RESET}    $(ls "${NVIM_DATA_DIR}/mason/bin" 2>/dev/null | wc -l) tools in bin/"
  echo -e "  ${BOLD}Parsers:${RESET}  $(find "${NVIM_DATA_DIR}/site/parser" "${NVIM_DATA_DIR}/lazy/nvim-treesitter/parser" -name "*.so" 2>/dev/null | wc -l) Treesitter parsers"
  echo ""
  echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════════╗${RESET}"
  echo -e "${GREEN}${BOLD}║   Installation complete!                     ║${RESET}"
  echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════╝${RESET}"
  echo ""
  echo "  Next steps:"
  echo "    1. Open a new terminal (to pick up PATH changes)"
  echo "    2. Run:  nvim"
  echo "    3. Run:  bash verify.sh   (to check everything works)"
  echo ""
  echo -e "  ${YELLOW}Note:${RESET} If LSPs don't start, check: :LspInfo  and  :Mason"

fi
