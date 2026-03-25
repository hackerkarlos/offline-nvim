#!/usr/bin/env bats
# tests/test_verify.bats — Unit tests for verify.sh functions
#
# Functions under test:
#   check_result_counts    — PASS/WARN/FAIL counters accumulate correctly
#   check_binary_executable — distinguishes missing vs non-executable

bats_require_minimum_version 1.5.0

load 'helpers/common'

# ─── Setup / teardown ────────────────────────────────────────────────────────
setup() {
  make_temp_home
  HOME="${TEST_HOME}" source "${VERIFY_SH}"
}

teardown() {
  cleanup_temp_home
}

# ═════════════════════════════════════════════════════════════════════════════
# check_result_counts
# ═════════════════════════════════════════════════════════════════════════════

@test "check_result_counts: initial counters are zero" {
  # After sourcing, PASS WARN FAIL must all start at 0
  [ "${PASS}" -eq 0 ]
  [ "${WARN}" -eq 0 ]
  [ "${FAIL}" -eq 0 ]
}

@test "check_result_counts: pass() increments PASS" {
  pass "test message"
  [ "${PASS}" -eq 1 ]
  [ "${WARN}" -eq 0 ]
  [ "${FAIL}" -eq 0 ]
}

@test "check_result_counts: fail() increments FAIL" {
  fail "test message"
  [ "${FAIL}" -eq 1 ]
  [ "${PASS}" -eq 0 ]
  [ "${WARN}" -eq 0 ]
}

@test "check_result_counts: warn() increments WARN" {
  warn "test message"
  [ "${WARN}" -eq 1 ]
  [ "${PASS}" -eq 0 ]
  [ "${FAIL}" -eq 0 ]
}

@test "check_result_counts: multiple calls accumulate independently" {
  pass "one"; pass "two"; pass "three"
  warn "alpha"; warn "beta"
  fail "bad"
  [ "${PASS}" -eq 3 ]
  [ "${WARN}" -eq 2 ]
  [ "${FAIL}" -eq 1 ]
}

@test "check_result_counts: counters do not cross-contaminate across functions" {
  pass "p1"
  fail "f1"
  warn "w1"
  pass "p2"
  fail "f2"
  [ "${PASS}" -eq 2 ]
  [ "${WARN}" -eq 1 ]
  [ "${FAIL}" -eq 2 ]
}

# ═════════════════════════════════════════════════════════════════════════════
# check_binary_executable
# ═════════════════════════════════════════════════════════════════════════════

@test "check_binary_executable: passes for existing executable file" {
  local bin_dir="${TEST_HOME}/bin"
  mkdir -p "${bin_dir}"
  touch "${bin_dir}/mytool"
  chmod +x "${bin_dir}/mytool"

  run check_binary_executable "${bin_dir}/mytool" "mytool"
  [ "${status}" -eq 0 ]
  [ "${FAIL}" -eq 0 ]
}

@test "check_binary_executable: fails for missing file" {
  # Call directly (not via `run` and not via command substitution) so that the
  # FAIL counter in the current shell is incremented and visible for assertion.
  # Capture stdout via a temp file to avoid spawning a subshell.
  local tmp_out
  tmp_out="$(mktemp)"
  check_binary_executable "/nonexistent/path/mytool" "mytool" > "${tmp_out}" 2>&1
  local captured
  captured="$(cat "${tmp_out}")"
  rm -f "${tmp_out}"
  [ "${FAIL}" -eq 1 ]
  [[ "${captured}" == *"NOT found"* ]]
}

@test "check_binary_executable: warns for non-executable file and fixes it" {
  local bin_dir="${TEST_HOME}/bin"
  mkdir -p "${bin_dir}"
  touch "${bin_dir}/mytool"
  # Deliberately not executable
  chmod -x "${bin_dir}/mytool"

  run check_binary_executable "${bin_dir}/mytool" "mytool"
  [ "${status}" -eq 0 ]
  [ "${FAIL}" -eq 0 ]
  # Should have been fixed — file must now be executable
  [ -x "${bin_dir}/mytool" ]
}

@test "check_binary_executable: passes for symlink to executable" {
  local bin_dir="${TEST_HOME}/bin"
  local real_bin="${TEST_HOME}/real_tool"
  mkdir -p "${bin_dir}"
  touch "${real_bin}"
  chmod +x "${real_bin}"
  ln -s "${real_bin}" "${bin_dir}/mytool"

  run check_binary_executable "${bin_dir}/mytool" "mytool"
  [ "${status}" -eq 0 ]
  [ "${FAIL}" -eq 0 ]
}

@test "check_binary_executable: fails for broken symlink" {
  local bin_dir="${TEST_HOME}/bin"
  mkdir -p "${bin_dir}"
  # Create a symlink pointing nowhere
  ln -s "/nonexistent/target" "${bin_dir}/mytool"

  # Call directly so FAIL counter is visible in the current shell
  check_binary_executable "${bin_dir}/mytool" "mytool"
  [ "${FAIL}" -eq 1 ]
}

# ═════════════════════════════════════════════════════════════════════════════
# Exit behaviour: script must exit 1 when FAIL > 0
# ═════════════════════════════════════════════════════════════════════════════

@test "verify.sh exits 1 when FAIL counter is greater than zero" {
  # Run via bats `run` so a non-zero exit does not abort the test body.
  # We provide a fake home with no nvim artifacts so FAIL will be > 0.
  local fake_home
  fake_home="$(mktemp -d)"
  # Shadow the system nvim with a stub that returns a very old version string
  # so the version check fails and FAIL increments before the summary exit 1.
  local stub_bin="${fake_home}/stub_bin"
  mkdir -p "${stub_bin}"
  printf '#!/usr/bin/env bash\necho "NVIM v0.9.5"\n' > "${stub_bin}/nvim"
  chmod +x "${stub_bin}/nvim"

  run env \
    HOME="${fake_home}" \
    XDG_DATA_HOME="${fake_home}/.local/share" \
    PATH="${stub_bin}:/usr/bin:/bin" \
    bash "${VERIFY_SH}"

  rm -rf "${fake_home}"
  [ "${status}" -eq 1 ]
}

@test "verify.sh exits 0 when all checks pass (stubbed environment)" {
  # Build a minimal passing environment without a real nvim binary.
  # We create every artifact verify.sh checks so it records only PASSes.
  local fake_home
  fake_home="$(mktemp -d)"
  local fake_data="${fake_home}/.local/share/nvim"

  # Create airgapped flag
  mkdir -p "${fake_data}"
  touch "${fake_data}/.airgapped"

  # Create lazy plugin dirs
  local expected_plugins=(
    lazy.nvim LuaSnip blink.cmp conform.nvim fidget.nvim
    friendly-snippets gitsigns.nvim harpoon indent-blankline.nvim
    lazydev.nvim lazygit.nvim mason.nvim mason-lspconfig.nvim
    mason-tool-installer.nvim mini.nvim neo-tree.nvim nui.nvim
    nvim-autopairs nvim-lint nvim-lspconfig nvim-treesitter
    nvim-ts-autotag nvim-web-devicons plenary.nvim remote-nvim.nvim
    telescope.nvim telescope-fzf-native.nvim telescope-ui-select.nvim
    todo-comments.nvim tokyonight.nvim which-key.nvim
  )
  for p in "${expected_plugins[@]}"; do
    mkdir -p "${fake_data}/lazy/${p}"
  done

  # telescope-fzf-native compiled lib
  mkdir -p "${fake_data}/lazy/telescope-fzf-native.nvim/build"
  touch "${fake_data}/lazy/telescope-fzf-native.nvim/build/libfzf.so"

  # Mason tools
  mkdir -p "${fake_data}/mason/bin"
  for bin in lua-language-server pyright typescript-language-server gopls \
    vscode-json-language-server ansible-language-server stylua black isort \
    pylint prettierd shfmt yamllint jsonlint ansible-lint dlv; do
    touch "${fake_data}/mason/bin/${bin}"
    chmod +x "${fake_data}/mason/bin/${bin}"
  done

  # Treesitter parsers
  mkdir -p "${fake_data}/lazy/nvim-treesitter/parser"
  for parser in bash c lua luadoc vim vimdoc query regex \
    markdown markdown_inline html xml json jsonc yaml toml \
    javascript typescript tsx jsdoc css python go rust \
    diff gitignore dockerfile ssh_config tmux; do
    touch "${fake_data}/lazy/nvim-treesitter/parser/${parser}.so"
  done

  # Mason registry
  mkdir -p "${fake_data}/mason/registry/packages"

  # Fake nvim binary on PATH
  local fake_bin_dir="${fake_home}/bin"
  mkdir -p "${fake_bin_dir}"
  cat > "${fake_bin_dir}/nvim" <<'NVIM_STUB'
#!/usr/bin/env bash
if [[ "$*" == *"--version"* ]]; then
  echo "NVIM v0.11.0"
fi
NVIM_STUB
  chmod +x "${fake_bin_dir}/nvim"

  # Mason bin also in PATH so the PATH check passes
  local mason_bin="${fake_data}/mason/bin"
  PATH="${fake_bin_dir}:${PATH}:${mason_bin}" \
    HOME="${fake_home}" \
    XDG_DATA_HOME="${fake_home}/.local/share" \
    bash "${VERIFY_SH}" > /dev/null 2>&1
  local exit_code=$?
  rm -rf "${fake_home}"
  [ "${exit_code}" -eq 0 ]
}
