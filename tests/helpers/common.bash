#!/usr/bin/env bash
# tests/helpers/common.bash — Shared test utilities for airgapped_nvim bats tests

# ─── Paths ───────────────────────────────────────────────────────────────────
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INSTALL_SH="${PROJECT_ROOT}/install.sh"
VERIFY_SH="${PROJECT_ROOT}/verify.sh"
BUNDLE_SH="${PROJECT_ROOT}/bundle.sh"

# ─── Temp-dir fixture ────────────────────────────────────────────────────────
# Call make_temp_home inside a test; the variable TEST_HOME is set and the
# directory is registered for cleanup via the bats teardown hook.
make_temp_home() {
  TEST_HOME="$(mktemp -d)"
  export TEST_HOME
  # Simulate XDG layout
  export XDG_CONFIG_HOME="${TEST_HOME}/.config"
  export XDG_DATA_HOME="${TEST_HOME}/.local/share"
  mkdir -p "${XDG_CONFIG_HOME}/nvim"
  mkdir -p "${XDG_DATA_HOME}/nvim/mason/bin"
  mkdir -p "${XDG_DATA_HOME}/nvim/mason/packages"
  mkdir -p "${XDG_DATA_HOME}/nvim/mason/registries"
  mkdir -p "${XDG_DATA_HOME}/nvim/lazy"
}

cleanup_temp_home() {
  if [[ -n "${TEST_HOME:-}" && -d "${TEST_HOME}" ]]; then
    rm -rf "${TEST_HOME}"
  fi
}

# ─── Mason wrapper fixture ───────────────────────────────────────────────────
# make_mason_wrapper <bin_dir> <binary_name> <source_home>
# Creates a wrapper script that references source_home, mimicking what
# Mason writes on the bundling machine.
make_mason_wrapper() {
  local bin_dir="$1"
  local bin_name="$2"
  local source_home="$3"
  mkdir -p "${bin_dir}"
  cat > "${bin_dir}/${bin_name}" <<EOF
#!/usr/bin/env sh
exec node "${source_home}/.local/share/nvim/mason/packages/${bin_name}/node_modules/.bin/${bin_name}" "\$@"
EOF
  chmod +x "${bin_dir}/${bin_name}"
}

# ─── Bundle fixture ──────────────────────────────────────────────────────────
# make_fake_bundle_dir <dir> — Creates a minimal extracted bundle layout.
make_fake_bundle_dir() {
  local dir="$1"
  mkdir -p "${dir}/neovim"
  mkdir -p "${dir}/config"
  mkdir -p "${dir}/data/lazy"
  mkdir -p "${dir}/data/mason/bin"
  mkdir -p "${dir}/data/mason/packages"
  mkdir -p "${dir}/data/mason/registries/github_mason-org_mason-registry-abc123"
}

# ─── Manifest fixture ────────────────────────────────────────────────────────
# make_manifest <dir> <nvim_version> <source_home>
make_manifest() {
  local dir="$1"
  local nvim_version="${2:-nvim-linux-x86_64-v0.11.0}"
  local source_home="${3:-/home/source_user}"
  cat > "${dir}/manifest.txt" <<EOF
# Neovim Airgapped Bundle Manifest
Generated:        2024-01-01 00:00:00 UTC
Source machine:   Linux x86_64
Source OS:        Ubuntu 24.04
Source user home: ${source_home}
Neovim installed: NVIM v0.11.0
Neovim bundled:   ${nvim_version}
EOF
}
