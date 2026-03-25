# Neovim Airgapped Installer

Deploy a fully-configured Neovim environment to a machine with no internet access.

Bundles everything into a single `.tar.gz` that can be transferred by USB, SCP, or any other offline method and installed with a single command.

---

## What gets bundled

| Component | Details |
|-----------|---------|
| **Neovim** | Latest release downloaded from GitHub (not the old apt version) |
| **Config** | `~/.config/nvim` copied verbatim, symlinks resolved |
| **Plugins** | All lazy.nvim plugins, `.git` dirs stripped to save space |
| **LSP servers** | lua-language-server, pyright, typescript-language-server, gopls, vscode-json-language-server, ansible-language-server |
| **Formatters** | stylua, black, isort, prettierd, shfmt |
| **Linters** | pylint, yamllint, jsonlint, ansible-lint |
| **Treesitter parsers** | All compiled `.so` parsers from both `site/parser` and the lazy dir |

Mason wrapper scripts are rewritten at install time to point at the target user's home directory — so bundling as `karlos` and installing as any other user works correctly.

---

## Requirements

**Online machine (bundling):**
- Ubuntu 24.04 x86_64
- Neovim with plugins, Mason tools, and Treesitter parsers already installed
- `curl`, `rsync`, `tar`

**Airgapped machine (target):**
- Ubuntu 24.04 x86_64
- Access to local apt repos for: `git make unzip gcc ripgrep xclip nodejs npm python3 python3-pip golang-go`
- `sudo` access

---

## Usage

### Step 1 — Prepare the online machine

Make sure everything is installed in Neovim before bundling:

```vim
:Lazy sync
:MasonInstall lua-language-server pyright typescript-language-server gopls ...
:TSInstall all
```

### Step 2 — Create the bundle

```bash
./bundle.sh                  # outputs nvim-airgapped-bundle.tar.gz in current dir
./bundle.sh ~/transfers/     # or specify an output directory
```

The script checks that all expected Mason tools are present and warns if any Treesitter parsers are missing before creating the archive.

### Step 3 — Transfer to the airgapped machine

Copy these three files:

```
nvim-airgapped-bundle.tar.gz
install.sh
verify.sh
```

### Step 4 — Install on the airgapped machine

```bash
bash install.sh
```

If an existing Neovim installation is detected, the installer will offer to back it up (timestamped) or overwrite it.

Neovim is installed to `/opt/nvim-linux-x86_64/` with a symlink at `/usr/local/bin/nvim`, bypassing any older apt-installed version.

### Step 5 — Verify

```bash
bash verify.sh
```

Checks every component and exits 0 only when all pass.

---

## Airgapped mode detection

The installer creates `~/.local/share/nvim/.airgapped` as a flag file. The Neovim config reads this at startup via `vim.g.is_airgapped` and adjusts behaviour:

- lazy.nvim is configured to never attempt git fetches
- Mason uses a local file-based registry instead of the network registry

---

## Testing

### Unit tests (bats-core)

```bash
# Install bats-core if not present
git clone https://github.com/bats-core/bats-core /tmp/bats-core

# Run all tests
/tmp/bats-core/bin/bats tests/
```

Tests cover `install.sh`, `verify.sh`, and `bundle.sh` library functions in isolation with temporary home directories.

### Docker integration test

Runs the full install + verify cycle inside a fresh Ubuntu 24.04 container with `--network none`, using a separate test user (`nvimtest`) to exercise the path-rewriting logic:

```bash
./docker-test.sh                                       # auto-detect bundle
./docker-test.sh /path/to/nvim-airgapped-bundle.tar.gz
./docker-test.sh --shell                               # drop into container for debugging
```

The Docker image is built once and cached; subsequent runs are fast.

---

## File overview

```
bundle.sh          # Run on the ONLINE machine — creates the bundle
install.sh         # Run on the AIRGAPPED machine — unpacks and installs
verify.sh          # Run after install — checks all components
docker-test.sh     # End-to-end integration test via Docker

tests/
  test_install.bats        # Unit tests for install.sh functions
  test_verify.bats         # Unit tests for verify.sh functions
  test_bundle.bats         # Unit tests for bundle.sh functions
  helpers/common.bash      # Shared test fixtures
  docker/Dockerfile        # Ubuntu 24.04 image for integration tests
```
