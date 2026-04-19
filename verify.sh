#!/usr/bin/env bash
# verify.sh — Post-install health check for airgapped Neovim
#
# Checks that all expected components are in place:
#   - Neovim binary (correct version)
#   - All Mason tool binaries
#   - All Treesitter parser .so files
#   - All LSP server binaries
#   - Airgapped flag set
#   - Mason bin is in PATH
#
# Usage: bash verify.sh

set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; RESET='\033[0m'

# ─── Counters (module-level so functions can increment them) ──────────────────
PASS=0; WARN=0; FAIL=0

pass()    { echo -e "  ${GREEN}[PASS]${RESET} $*"; PASS=$((PASS+1)); }
fail()    { echo -e "  ${RED}[FAIL]${RESET} $*"; FAIL=$((FAIL+1)); }
warn()    { echo -e "  ${YELLOW}[WARN]${RESET} $*"; WARN=$((WARN+1)); }
info()    { echo -e "  ${BLUE}[INFO]${RESET} $*"; }
section() { echo -e "\n${BOLD}── $* ──${RESET}"; }

# ─── Library functions ────────────────────────────────────────────────────────

# check_binary_executable <bin_path> <display_name>
# Records PASS when the file exists and is executable.
# Records WARN (and attempts chmod +x) when the file exists but is not executable.
# Records FAIL when the file or symlink is absent or is a broken symlink.
check_binary_executable() {
  local bin_path="$1"
  local display_name="$2"

  if [[ -f "${bin_path}" || -L "${bin_path}" ]]; then
    # Check that the symlink target actually exists (guard against broken links)
    if [[ ! -e "${bin_path}" ]]; then
      fail "${display_name} symlink is broken (target missing): ${bin_path}"
      return 0
    fi
    if [[ -x "${bin_path}" ]]; then
      pass "${display_name} (in mason/bin/)"
    else
      warn "${display_name} found but not executable — fixing..."
      chmod +x "${bin_path}" 2>/dev/null && pass "${display_name} (fixed permissions)" \
        || fail "${display_name} not executable"
    fi
  else
    fail "${display_name} NOT found (expected at ${bin_path})"
  fi
  return 0
}

# ─── Paths ────────────────────────────────────────────────────────────────────
XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
NVIM_DATA_DIR="${XDG_DATA}/nvim"
MASON_BIN="${NVIM_DATA_DIR}/mason/bin"
MASON_PKGS="${NVIM_DATA_DIR}/mason/packages"
LAZY_DIR="${NVIM_DATA_DIR}/lazy"
# Newer nvim-treesitter installs to site/parser; fall back to lazy dir
PARSER_DIR="${NVIM_DATA_DIR}/site/parser"
[[ -d "${PARSER_DIR}" ]] || PARSER_DIR="${LAZY_DIR}/nvim-treesitter/parser"

# Neovim 0.10+ ships 7 parsers in its own runtime (c, lua, vim, vimdoc, etc).
# Resolve the real nvim binary path so we can check both parser locations.
_nvim_builtin_parser_dir() {
  local nvim_real
  nvim_real="$(readlink -f "$(command -v nvim 2>/dev/null)" 2>/dev/null)" || return 1
  echo "$(dirname "$(dirname "${nvim_real}")")/lib/nvim/parser"
}

# ─── Main execution guard ─────────────────────────────────────────────────────
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then

  # ─── Banner ─────────────────────────────────────────────────────────────────
  echo -e "${BOLD}"
  echo "╔══════════════════════════════════════════════╗"
  echo "║   Neovim Airgapped — Post-Install Verify     ║"
  echo "╚══════════════════════════════════════════════╝"
  echo -e "${RESET}"

  # ─── 1. Neovim binary ───────────────────────────────────────────────────────
  section "Neovim Binary"

  if command -v nvim &>/dev/null; then
    NVIM_VERSION=$(nvim --version | head -1)
    NVIM_PATH=$(command -v nvim)
    pass "nvim found: ${NVIM_PATH}"
    info "Version:    ${NVIM_VERSION}"

    if [[ "${NVIM_PATH}" == "/usr/bin/nvim" ]]; then
      warn "/usr/bin/nvim is active — this is the apt version (likely old)"
      warn "Expected: /usr/local/bin/nvim (from bundle)"
      warn "Fix: ensure /usr/local/bin is before /usr/bin in PATH"
    fi

    # Use -oE (ERE) instead of -oP (PCRE) for portability — PCRE is not compiled
    # into grep on all Linux distributions (busybox, some minimal Ubuntu images).
    NVIM_VERSION_STR=$(nvim --version | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    NVIM_MAJOR=$(echo "${NVIM_VERSION_STR}" | cut -d. -f1)
    NVIM_MINOR=$(echo "${NVIM_VERSION_STR}" | cut -d. -f2)
    if [[ "${NVIM_MAJOR:-0}" -ge 1 ]] || [[ "${NVIM_MAJOR:-0}" -eq 0 && "${NVIM_MINOR:-0}" -ge 10 ]]; then
      pass "Version >= 0.10.0 ✓"
    else
      fail "Version too old (need >= 0.10.0): ${NVIM_VERSION}"
    fi
  else
    fail "nvim not found in PATH"
  fi

  # ─── 2. Airgapped flag ──────────────────────────────────────────────────────
  section "Airgapped Mode"

  AIRGAPPED_FLAG="${NVIM_DATA_DIR}/.airgapped"
  if [[ -f "${AIRGAPPED_FLAG}" ]]; then
    pass "Airgapped flag present: ${AIRGAPPED_FLAG}"
  else
    fail "Airgapped flag missing: ${AIRGAPPED_FLAG}"
    echo "       Fix: touch ${AIRGAPPED_FLAG}"
  fi

  # ─── 3. Lazy plugins ────────────────────────────────────────────────────────
  section "Lazy Plugins"

  EXPECTED_PLUGINS=(
    "lazy.nvim"
    "LuaSnip"
    "blink.cmp"
    "conform.nvim"
    "fidget.nvim"
    "friendly-snippets"
    "gitsigns.nvim"
    "harpoon"
    "indent-blankline.nvim"
    "lazydev.nvim"
    "lazygit.nvim"
    "mason.nvim"
    "mason-lspconfig.nvim"
    "mason-tool-installer.nvim"
    "mini.nvim"
    "neo-tree.nvim"
    "nui.nvim"
    "nvim-autopairs"
    "nvim-lint"
    "nvim-lspconfig"
    "nvim-treesitter"
    "nvim-ts-autotag"
    "nvim-web-devicons"
    "plenary.nvim"
    "remote-nvim.nvim"
    "telescope.nvim"
    "telescope-fzf-native.nvim"
    "telescope-ui-select.nvim"
    "todo-comments.nvim"
    "tokyonight.nvim"
    "which-key.nvim"
  )

  PLUGINS_MISSING=()
  for plugin in "${EXPECTED_PLUGINS[@]}"; do
    if [[ ! -d "${LAZY_DIR}/${plugin}" ]]; then
      PLUGINS_MISSING+=("${plugin}")
    fi
  done

  PLUGIN_TOTAL=$(find "${LAZY_DIR}" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l)
  if [[ ${#PLUGINS_MISSING[@]} -eq 0 ]]; then
    pass "All ${#EXPECTED_PLUGINS[@]} expected plugins present (${PLUGIN_TOTAL} total in lazy/)"
  else
    fail "${#PLUGINS_MISSING[@]} plugins missing:"
    for p in "${PLUGINS_MISSING[@]}"; do echo "       - ${p}"; done
  fi

  FZF_LIB="${LAZY_DIR}/telescope-fzf-native.nvim/build/libfzf.so"
  if [[ -f "${FZF_LIB}" ]]; then
    pass "telescope-fzf-native.nvim native lib compiled"
  else
    warn "telescope-fzf-native.nvim build/libfzf.so missing"
    warn "Fix: cd ${LAZY_DIR}/telescope-fzf-native.nvim && make"
  fi

  # ─── 4. Mason tools ─────────────────────────────────────────────────────────
  section "Mason Tool Binaries"

  declare -A MASON_TOOL_MAP
  MASON_TOOL_MAP["lua-language-server"]="lua-language-server"
  MASON_TOOL_MAP["pyright"]="pyright"
  MASON_TOOL_MAP["typescript-language-server"]="typescript-language-server"
  MASON_TOOL_MAP["gopls"]="gopls"
  MASON_TOOL_MAP["vscode-langservers-extracted"]="vscode-json-language-server"
  MASON_TOOL_MAP["ansible-language-server"]="ansible-language-server"
  MASON_TOOL_MAP["stylua"]="stylua"
  MASON_TOOL_MAP["black"]="black"
  MASON_TOOL_MAP["isort"]="isort"
  MASON_TOOL_MAP["pylint"]="pylint"
  MASON_TOOL_MAP["prettierd"]="prettierd"
  MASON_TOOL_MAP["shfmt"]="shfmt"
  MASON_TOOL_MAP["yamllint"]="yamllint"
  MASON_TOOL_MAP["jsonlint"]="jsonlint"
  MASON_TOOL_MAP["ansible-lint"]="ansible-lint"

  for pkg in "${!MASON_TOOL_MAP[@]}"; do
    bin="${MASON_TOOL_MAP[${pkg}]}"
    bin_path="${MASON_BIN}/${bin}"
    check_binary_executable "${bin_path}" "${bin}"
  done

  # ─── 5. Treesitter parsers ───────────────────────────────────────────────────
  section "Treesitter Parsers"

  EXPECTED_PARSERS=(
    bash c lua luadoc vim vimdoc query regex
    markdown markdown_inline html xml json jsonc yaml toml
    javascript typescript tsx jsdoc css
    python go rust
    diff gitignore
    dockerfile ssh_config tmux
  )

  # Parsers merged into another parser in newer nvim-treesitter versions.
  # If the parent parser is installed, treat the inherited one as satisfied.
  declare -A PARSER_INHERITS=(
    [jsonc]="json"
  )

  NVIM_BUILTIN_PARSER_DIR="$(_nvim_builtin_parser_dir 2>/dev/null || true)"

  _parser_exists() {
    local p="$1"
    [[ -f "${PARSER_DIR}/${p}.so" ]] && return 0
    [[ -n "${NVIM_BUILTIN_PARSER_DIR}" && -f "${NVIM_BUILTIN_PARSER_DIR}/${p}.so" ]] && return 0
    return 1
  }

  PARSERS_MISSING=()
  if [[ -d "${PARSER_DIR}" ]]; then
    for parser in "${EXPECTED_PARSERS[@]}"; do
      if ! _parser_exists "${parser}"; then
        # Fall back to the parser this one inherits from (e.g. jsonc → json)
        parent_parser="${PARSER_INHERITS[${parser}]:-}"
        if [[ -n "${parent_parser}" ]] && _parser_exists "${parent_parser}"; then
          : # covered by inherited parser
        else
          PARSERS_MISSING+=("${parser}")
        fi
      fi
    done

    PARSER_COUNT=$(find "${PARSER_DIR}" -name "*.so" | wc -l)
    BUILTIN_COUNT=0
    [[ -d "${NVIM_BUILTIN_PARSER_DIR}" ]] && BUILTIN_COUNT=$(find "${NVIM_BUILTIN_PARSER_DIR}" -name "*.so" | wc -l)

    if [[ ${#PARSERS_MISSING[@]} -eq 0 ]]; then
      pass "All ${#EXPECTED_PARSERS[@]} expected parsers present (${PARSER_COUNT} installed, ${BUILTIN_COUNT} built-in)"
    else
      fail "${#PARSERS_MISSING[@]} parsers missing: ${PARSERS_MISSING[*]}"
    fi
  else
    fail "Parser directory not found: ${PARSER_DIR}"
  fi

  # ─── 6. PATH check ──────────────────────────────────────────────────────────
  section "PATH Configuration"

  if echo "${PATH}" | grep -q "${NVIM_DATA_DIR}/mason/bin"; then
    pass "mason/bin is in PATH"
  else
    warn "mason/bin NOT in current PATH"
    warn "LSPs won't be found by system until you open a new terminal or run:"
    warn "  export PATH=\"\$PATH:${MASON_BIN}\""
    warn "(This is normal immediately after install — open a new terminal)"
  fi

  # ─── 7. Mason registry ──────────────────────────────────────────────────────
  section "Mason Registry"

  REGISTRY_PATH="${NVIM_DATA_DIR}/mason/registry"
  if [[ -d "${REGISTRY_PATH}" ]] || [[ -L "${REGISTRY_PATH}" ]]; then
    pass "Mason registry path exists: ${REGISTRY_PATH}"
  else
    warn "Mason registry path missing: ${REGISTRY_PATH}"
    warn "Mason will work for existing tools but can't display package metadata"
    warn "Fix: mkdir -p ${REGISTRY_PATH}/packages"
  fi

  # ─── Summary ────────────────────────────────────────────────────────────────
  TOTAL=$((PASS + WARN + FAIL))
  echo ""
  echo -e "${BOLD}── Results ──${RESET}"
  echo -e "  ${GREEN}PASS: ${PASS}${RESET}  ${YELLOW}WARN: ${WARN}${RESET}  ${RED}FAIL: ${FAIL}${RESET}  (of ${TOTAL} checks)"
  echo ""

  if [[ ${FAIL} -eq 0 && ${WARN} -eq 0 ]]; then
    echo -e "${GREEN}${BOLD}All checks passed — Neovim airgapped install looks good!${RESET}"
  elif [[ ${FAIL} -eq 0 ]]; then
    echo -e "${YELLOW}${BOLD}Install looks functional but has warnings. Review above.${RESET}"
  else
    echo -e "${RED}${BOLD}${FAIL} check(s) failed. See above for details.${RESET}"
    exit 1
  fi
  echo ""

fi
