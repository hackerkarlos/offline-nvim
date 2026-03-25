FROM ubuntu:24.04

# Suppress interactive prompts (tzdata, etc.) during package install
ENV DEBIAN_FRONTEND=noninteractive

# ─── System packages ──────────────────────────────────────────────────────────
# These mirror exactly what install.sh installs via apt from the local mirror.
# Installing them here (with network) lets us test the rest of install.sh
# with --network none, simulating a fully stocked local apt repository.
RUN apt-get update && apt-get install -y \
    # Core build tools
    git \
    make \
    unzip \
    gcc \
    # Search / clipboard
    ripgrep \
    xclip \
    # Language runtimes
    nodejs \
    npm \
    python3 \
    python3-pip \
    golang-go \
    # Required by install.sh logic
    file \
    rsync \
    sudo \
    curl \
    && rm -rf /var/lib/apt/lists/*

# ─── Test user ────────────────────────────────────────────────────────────────
# Use a username different from 'karlos' to exercise the path-rewriting logic
# in fix_mason_paths — the most critical function in install.sh.
RUN useradd -m -s /bin/bash nvimtest \
    && echo 'nvimtest ALL=(ALL) NOPASSWD:ALL' >> /etc/sudoers

USER nvimtest
WORKDIR /home/nvimtest

# Default to an interactive shell so the container can also be explored manually
CMD ["/bin/bash"]
