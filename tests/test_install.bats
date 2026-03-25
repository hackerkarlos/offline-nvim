#!/usr/bin/env bats
# tests/test_install.bats — Unit tests for install.sh functions
#
# Functions under test (must be sourced, not executed):
#   fix_mason_paths        — rewrites hardcoded source-machine paths
#   find_bundle_file       — auto-detects the bundle tarball
#   parse_manifest_field   — parses "key: value" from manifest.txt
#   create_registry_link   — creates mason/registry symlink

bats_require_minimum_version 1.5.0

load 'helpers/common'

# ─── Setup / teardown ────────────────────────────────────────────────────────
setup() {
  make_temp_home

  # Shared manifest temp file — lives inside TEST_HOME so cleanup_temp_home
  # removes it even when a test assertion fails early (bare mktemp leaks on fail).
  MANIFEST_FILE="${TEST_HOME}/test_manifest.txt"

  # Source install.sh in "library mode" — functions only, no side effects.
  # The guard [[ "${BASH_SOURCE[0]}" == "${0}" ]] must exist in install.sh.
  # We temporarily point HOME at TEST_HOME so any path expansion is safe.
  HOME="${TEST_HOME}" source "${INSTALL_SH}"
}

teardown() {
  cleanup_temp_home
}

# ═════════════════════════════════════════════════════════════════════════════
# parse_manifest_field
# ═════════════════════════════════════════════════════════════════════════════

@test "parse_manifest_field: returns value for existing key" {
  cat > "${MANIFEST_FILE}" <<'EOF'
Neovim bundled:   nvim-linux-x86_64-v0.11.0
Source user home: /home/karlos
EOF
  run parse_manifest_field "${MANIFEST_FILE}" "Neovim bundled"
  [ "${status}" -eq 0 ]
  [ "${output}" = "nvim-linux-x86_64-v0.11.0" ]
}

@test "parse_manifest_field: returns value for Source user home key" {
  cat > "${MANIFEST_FILE}" <<'EOF'
Neovim bundled:   nvim-linux-x86_64-v0.11.0
Source user home: /home/karlos
EOF
  run parse_manifest_field "${MANIFEST_FILE}" "Source user home"
  [ "${status}" -eq 0 ]
  [ "${output}" = "/home/karlos" ]
}

@test "parse_manifest_field: returns empty string for missing key" {
  echo "Neovim bundled: nvim-linux-x86_64-v0.11.0" > "${MANIFEST_FILE}"
  run parse_manifest_field "${MANIFEST_FILE}" "No Such Key"
  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "parse_manifest_field: handles missing manifest file gracefully" {
  run parse_manifest_field "/nonexistent/manifest.txt" "Neovim bundled"
  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "parse_manifest_field: strips leading and trailing whitespace from value" {
  printf 'Source user home:    /home/with spaces around   \n' > "${MANIFEST_FILE}"
  run parse_manifest_field "${MANIFEST_FILE}" "Source user home"
  [ "${status}" -eq 0 ]
  [ "${output}" = "/home/with spaces around" ]
}

# ═════════════════════════════════════════════════════════════════════════════
# find_bundle_file
# ═════════════════════════════════════════════════════════════════════════════

@test "find_bundle_file: finds bundle in script directory" {
  # Place a fake bundle tarball next to install.sh
  local fake_bundle="${PROJECT_ROOT}/nvim-airgapped-bundle.tar.gz"
  touch "${fake_bundle}"

  run find_bundle_file ""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"nvim-airgapped-bundle.tar.gz" ]]

  rm -f "${fake_bundle}"
}

@test "find_bundle_file: finds bundle in current working directory" {
  # No bundle in script dir; one in CWD (TEST_HOME)
  local fake_bundle="${TEST_HOME}/nvim-airgapped-bundle.tar.gz"
  touch "${fake_bundle}"

  # Run from TEST_HOME so CWD lookup hits the file
  cd "${TEST_HOME}"
  run find_bundle_file ""
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"nvim-airgapped-bundle.tar.gz" ]]
}

@test "find_bundle_file: returns non-zero when no bundle exists" {
  # Make sure neither script dir nor CWD have the bundle
  cd "${TEST_HOME}"
  run find_bundle_file ""
  [ "${status}" -ne 0 ]
}

@test "find_bundle_file: returns explicit path when provided and file exists" {
  local explicit="${TEST_HOME}/my-custom-bundle.tar.gz"
  touch "${explicit}"
  run find_bundle_file "${explicit}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${explicit}" ]
}

@test "find_bundle_file: returns non-zero for explicit path that does not exist" {
  run find_bundle_file "/nonexistent/bundle.tar.gz"
  [ "${status}" -ne 0 ]
}

# ═════════════════════════════════════════════════════════════════════════════
# fix_mason_paths
# ═════════════════════════════════════════════════════════════════════════════

@test "fix_mason_paths: rewrites source home path in a wrapper script" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"

  make_mason_wrapper "${mason_bin}" "pyright" "/home/source_user"

  # Confirm old path present before
  grep -q "/home/source_user" "${mason_bin}/pyright"

  run fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "${mason_bin}"

  [ "${status}" -eq 0 ]

  # Old path must be gone; new path must be present
  run grep -c "/home/source_user" "${mason_bin}/pyright"
  [ "${output}" = "0" ]
}

@test "fix_mason_paths: new target path is written into wrapper" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"
  make_mason_wrapper "${mason_bin}" "pyright" "/home/source_user"

  fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "${mason_bin}"

  grep -q "${TEST_HOME}/.local/share/nvim" "${mason_bin}/pyright"
}

@test "fix_mason_paths: returns count of files fixed" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"
  make_mason_wrapper "${mason_bin}" "pyright"    "/home/source_user"
  make_mason_wrapper "${mason_bin}" "typescript-language-server" "/home/source_user"

  run fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "${mason_bin}"

  [ "${status}" -eq 0 ]
  # Output should be the count "2"
  [ "${output}" = "2" ]
}

@test "fix_mason_paths: skips wrapper that does not contain source path" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"
  # This wrapper already points to the correct home — no rewrite needed
  make_mason_wrapper "${mason_bin}" "stylua" "${TEST_HOME}"

  run fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "${mason_bin}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "0" ]
}

@test "fix_mason_paths: handles empty mason/bin directory (zero files)" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"
  # Directory exists but is empty

  run fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "${mason_bin}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "0" ]
}

@test "fix_mason_paths: handles non-existent mason/bin directory" {
  run fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "/nonexistent/mason/bin"

  [ "${status}" -eq 0 ]
  [ "${output}" = "0" ]
}

@test "fix_mason_paths: does not modify binary (non-text) files" {
  local mason_bin="${TEST_HOME}/.local/share/nvim/mason/bin"
  mkdir -p "${mason_bin}"
  # Write a fake ELF-like binary (starts with \x7fELF) that happens to
  # contain the source path string — should not be touched
  printf '\x7fELF/home/source_user/.local/share/nvim/mason' \
    > "${mason_bin}/gopls"
  chmod +x "${mason_bin}/gopls"

  local before
  before="$(md5sum "${mason_bin}/gopls" | cut -d' ' -f1)"

  fix_mason_paths \
    "/home/source_user/.local/share/nvim" \
    "${TEST_HOME}/.local/share/nvim" \
    "${mason_bin}"

  local after
  after="$(md5sum "${mason_bin}/gopls" | cut -d' ' -f1)"

  [ "${before}" = "${after}" ]
}

# ═════════════════════════════════════════════════════════════════════════════
# create_registry_link
# ═════════════════════════════════════════════════════════════════════════════

@test "create_registry_link: creates symlink to actual registry directory" {
  local mason_dir="${TEST_HOME}/.local/share/nvim/mason"
  local registries_dir="${mason_dir}/registries"
  local actual_registry="${registries_dir}/github_mason-org_mason-registry-abc123"
  local registry_link="${mason_dir}/registry"

  mkdir -p "${actual_registry}"

  run create_registry_link "${mason_dir}"
  [ "${status}" -eq 0 ]

  # Must be a symlink
  [ -L "${registry_link}" ]
  # Symlink must resolve to the actual registry
  [ "$(readlink -f "${registry_link}")" = "$(realpath "${actual_registry}")" ]
}

@test "create_registry_link: creates stub directory when registries/ is absent" {
  local mason_dir="${TEST_HOME}/.local/share/nvim/mason"
  mkdir -p "${mason_dir}"
  # No registries/ dir at all

  run create_registry_link "${mason_dir}"
  [ "${status}" -eq 0 ]

  # Must create a stub packages dir so Mason doesn't error
  [ -d "${mason_dir}/registry/packages" ]
}

@test "create_registry_link: creates stub when registries/ dir is empty" {
  local mason_dir="${TEST_HOME}/.local/share/nvim/mason"
  mkdir -p "${mason_dir}/registries"
  # registries/ exists but has no subdirectory

  run create_registry_link "${mason_dir}"
  [ "${status}" -eq 0 ]

  [ -d "${mason_dir}/registry/packages" ]
}

@test "create_registry_link: does not overwrite existing registry path" {
  local mason_dir="${TEST_HOME}/.local/share/nvim/mason"
  local registry_link="${mason_dir}/registry"
  mkdir -p "${registry_link}/packages"   # already exists as a real dir

  run create_registry_link "${mason_dir}"
  [ "${status}" -eq 0 ]

  # Must still be a directory (not replaced by symlink)
  [ -d "${registry_link}" ]
  [ ! -L "${registry_link}" ]
}

@test "create_registry_link: picks first registry when multiple exist" {
  local mason_dir="${TEST_HOME}/.local/share/nvim/mason"
  local registries_dir="${mason_dir}/registries"
  mkdir -p "${registries_dir}/github_mason-org_mason-registry-aaa"
  mkdir -p "${registries_dir}/github_mason-org_mason-registry-bbb"

  run create_registry_link "${mason_dir}"
  [ "${status}" -eq 0 ]

  [ -L "${mason_dir}/registry" ]
}
