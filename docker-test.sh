#!/usr/bin/env bash
# docker-test.sh — End-to-end test of install.sh + verify.sh in Docker
#
# Builds a fresh Ubuntu 24.04 image with all apt packages pre-installed,
# then runs the installer with --network none (simulating an airgapped machine).
# The test user is 'nvimtest' (≠ 'karlos') to exercise the path-rewriting logic.
#
# Usage:
#   ./docker-test.sh                                      # auto-detect bundle
#   ./docker-test.sh /path/to/nvim-airgapped-bundle.tar.gz
#   ./docker-test.sh --shell                              # drop into container shell instead of running tests
#
# Prerequisites:
#   - Docker running
#   - nvim-airgapped-bundle.tar.gz produced by bundle.sh

set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; RESET='\033[0m'
info()  { echo -e "${BLUE}[INFO]${RESET}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${RESET}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
die()   { echo -e "${RED}[ERR ]${RESET}  $*" >&2; exit 1; }
step()  { echo -e "\n${BOLD}── $* ──${RESET}"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="airgapped-nvim-test"
BUNDLE_NAME="nvim-airgapped-bundle.tar.gz"
SHELL_MODE=false

# ─── Parse arguments ──────────────────────────────────────────────────────────
BUNDLE_FILE=""
for arg in "$@"; do
  case "${arg}" in
    --shell) SHELL_MODE=true ;;
    *)       BUNDLE_FILE="${arg}" ;;
  esac
done

# ─── Banner ───────────────────────────────────────────────────────────────────
echo -e "${BOLD}"
echo "╔══════════════════════════════════════════════╗"
echo "║   Neovim Airgapped — Docker Integration Test ║"
echo "╚══════════════════════════════════════════════╝"
echo -e "${RESET}"

# ─── Prerequisites ────────────────────────────────────────────────────────────
step "Checking prerequisites"
command -v docker &>/dev/null || die "Docker not found. Install Docker and try again."
docker info &>/dev/null 2>&1  || die "Docker daemon is not running."
ok "Docker $(docker --version | grep -oE '[0-9]+\.[0-9]+'| head -1)"

# ─── Locate bundle ────────────────────────────────────────────────────────────
step "Locating bundle"

if [[ -z "${BUNDLE_FILE}" ]]; then
  for candidate in \
    "${SCRIPT_DIR}/${BUNDLE_NAME}" \
    "${PWD}/${BUNDLE_NAME}" \
    "/tmp/${BUNDLE_NAME}"; do
    if [[ -f "${candidate}" ]]; then
      BUNDLE_FILE="${candidate}"
      break
    fi
  done
fi

if [[ -z "${BUNDLE_FILE}" || ! -f "${BUNDLE_FILE}" ]]; then
  die "Bundle not found. Run ./bundle.sh first, or pass the path:\n    ./docker-test.sh /path/to/${BUNDLE_NAME}"
fi

BUNDLE_FILE="$(realpath "${BUNDLE_FILE}")"
BUNDLE_SIZE=$(du -sh "${BUNDLE_FILE}" | cut -f1)
ok "Bundle: ${BUNDLE_FILE} (${BUNDLE_SIZE})"

# ─── Build Docker image ───────────────────────────────────────────────────────
step "Building Docker image (Ubuntu 24.04 + apt packages)"
info "Image name: ${IMAGE_NAME}"
info "This step requires internet access — it installs apt packages into the image."
info "Subsequent runs use the Docker cache and are instant."

docker build \
  --tag "${IMAGE_NAME}" \
  --file "${SCRIPT_DIR}/tests/docker/Dockerfile" \
  "${SCRIPT_DIR}/tests/docker/"

ok "Image built: ${IMAGE_NAME}"

# ─── Run ──────────────────────────────────────────────────────────────────────
if [[ "${SHELL_MODE}" == true ]]; then
  step "Starting interactive shell in container"
  info "Network is DISABLED (--network none)"
  info "Bundle is at /transfer/${BUNDLE_NAME}"
  info "Run manually: bash install.sh && bash verify.sh"
  echo ""
  docker run --rm -it \
    --network none \
    --hostname airgapped-test \
    --add-host "airgapped-test:127.0.0.1" \
    -v "${BUNDLE_FILE}:/transfer/${BUNDLE_NAME}:ro" \
    -v "${SCRIPT_DIR}/install.sh:/transfer/install.sh:ro" \
    -v "${SCRIPT_DIR}/verify.sh:/transfer/verify.sh:ro" \
    --workdir /transfer \
    "${IMAGE_NAME}" \
    bash
  exit 0
fi

# ─── Automated test run ───────────────────────────────────────────────────────
step "Running install.sh inside container"
info "Network: DISABLED (--network none)"
info "Test user: nvimtest (≠ karlos — exercises path-rewriting logic)"
echo ""

# The test script inside the container:
#   1. Runs install.sh (fully automated, no interactive prompts)
#   2. Sources the PATH update
#   3. Runs verify.sh
#   4. Exits with verify.sh's exit code
CONTAINER_TEST_SCRIPT='
set -euo pipefail

echo "=== Running install.sh ==="
# NVIM_AIRGAPPED_NO_CONFIRM=1 skips the backup/overwrite prompt
# (no existing install in a fresh container, so this is a no-op — but safe)
cd /transfer
bash install.sh

echo ""
echo "=== Running verify.sh ==="
# Pick up the mason/bin PATH that install.sh added to ~/.bashrc
export PATH="$PATH:${HOME}/.local/share/nvim/mason/bin"
bash verify.sh
'

# Use a named container so we can inspect it on failure
CONTAINER_NAME="nvim-airgap-test-$$"

EXIT_CODE=0
docker run --rm \
  --name "${CONTAINER_NAME}" \
  --network none \
  --hostname airgapped-test \
  --add-host "airgapped-test:127.0.0.1" \
  -v "${BUNDLE_FILE}:/transfer/${BUNDLE_NAME}:ro" \
  -v "${SCRIPT_DIR}/install.sh:/transfer/install.sh:ro" \
  -v "${SCRIPT_DIR}/verify.sh:/transfer/verify.sh:ro" \
  "${IMAGE_NAME}" \
  bash -c "${CONTAINER_TEST_SCRIPT}" || EXIT_CODE=$?

# ─── Result ───────────────────────────────────────────────────────────────────
echo ""
if [[ ${EXIT_CODE} -eq 0 ]]; then
  echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════════╗${RESET}"
  echo -e "${GREEN}${BOLD}║   ALL TESTS PASSED                           ║${RESET}"
  echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════╝${RESET}"
  echo ""
  echo "  install.sh and verify.sh both completed successfully."
  echo "  The bundle is ready for airgapped deployment."
else
  echo -e "${RED}${BOLD}╔══════════════════════════════════════════════╗${RESET}"
  echo -e "${RED}${BOLD}║   TEST FAILED (exit code: ${EXIT_CODE})               ║${RESET}"
  echo -e "${RED}${BOLD}╚══════════════════════════════════════════════╝${RESET}"
  echo ""
  echo "  To investigate interactively:"
  echo -e "    ${BOLD}./docker-test.sh --shell${RESET}"
  echo "  Then inside the container:"
  echo -e "    ${BOLD}bash install.sh${RESET}   (step through manually)"
  echo -e "    ${BOLD}bash verify.sh${RESET}"
fi

exit ${EXIT_CODE}
