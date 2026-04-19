#!/usr/bin/env bats
# tests/test_bundle.bats — Unit tests for bundle.sh functions
#
# Function under test:
#   check_expected_mason_bins — preflight check collects missing tools

bats_require_minimum_version 1.5.0

load 'helpers/common'

# ─── Setup / teardown ────────────────────────────────────────────────────────
setup() {
  make_temp_home
  HOME="${TEST_HOME}" source "${BUNDLE_SH}"
}

teardown() {
  cleanup_temp_home
}

# ═════════════════════════════════════════════════════════════════════════════
# check_expected_mason_bins
# ═════════════════════════════════════════════════════════════════════════════

@test "check_expected_mason_bins: returns empty list when all bins present" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"

  # Create every expected binary
  for bin in lua-language-server pyright typescript-language-server gopls \
    vscode-json-language-server ansible-language-server stylua black isort \
    pylint prettierd shfmt yamllint jsonlint ansible-lint dlv; do
    touch "${mason_bin}/${bin}"
    chmod +x "${mason_bin}/${bin}"
  done

  run check_expected_mason_bins "${mason_bin}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "check_expected_mason_bins: reports single missing binary" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"

  # Provide all bins EXCEPT pyright
  for bin in lua-language-server typescript-language-server gopls \
    vscode-json-language-server ansible-language-server stylua black isort \
    pylint prettierd shfmt yamllint jsonlint ansible-lint dlv; do
    touch "${mason_bin}/${bin}"
  done

  run check_expected_mason_bins "${mason_bin}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"pyright"* ]]
}

@test "check_expected_mason_bins: reports all missing binaries" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"
  # Empty bin directory — everything is missing

  run check_expected_mason_bins "${mason_bin}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"lua-language-server"* ]]
  [[ "${output}" == *"pyright"* ]]
  [[ "${output}" == *"ansible-lint"* ]]
}

@test "check_expected_mason_bins: counts symlinks as present" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  local real_bin_dir="${TEST_HOME}/real_bins"
  mkdir -p "${mason_bin}" "${real_bin_dir}"

  # Create all binaries as symlinks to a stub executable
  local stub="${real_bin_dir}/stub"
  touch "${stub}"; chmod +x "${stub}"
  for bin in lua-language-server pyright typescript-language-server gopls \
    vscode-json-language-server ansible-language-server stylua black isort \
    pylint prettierd shfmt yamllint jsonlint ansible-lint dlv; do
    ln -s "${stub}" "${mason_bin}/${bin}"
  done

  run check_expected_mason_bins "${mason_bin}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "check_expected_mason_bins: handles non-existent mason/bin directory" {
  run check_expected_mason_bins "/nonexistent/mason/bin"
  [ "${status}" -eq 1 ]
  # All tools should be listed as missing
  [[ "${output}" == *"lua-language-server"* ]]
}

@test "check_expected_mason_bins: missing count matches number of absent tools" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"

  # Provide only 3 of the expected binaries; the rest are missing
  touch "${mason_bin}/stylua"
  touch "${mason_bin}/black"
  touch "${mason_bin}/shfmt"

  run check_expected_mason_bins "${mason_bin}"
  [ "${status}" -eq 1 ]

  # Count lines in output — each missing tool should appear on its own line.
  # Derive expected count dynamically so this test survives changes to EXPECTED_MASON_BINS.
  local line_count expected_missing
  line_count="$(echo "${output}" | wc -l)"
  expected_missing=$(( ${#EXPECTED_MASON_BINS[@]} - 3 ))
  [ "${line_count}" -eq "${expected_missing}" ]
}
