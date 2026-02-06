#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: setup_docker_gvisor.sh [--skip-install] [--runtime-path PATH] [--add-user USER]

Installs Docker (Ubuntu/Debian via apt) and configures it to use gVisor
runsc as the default runtime.

Options:
  --skip-install      Do not install Docker packages
  --runtime-path PATH Path to runsc (default: /usr/local/bin/runsc)
  --add-user USER     Add USER to docker group (enables non-sudo docker)
EOF
}

SKIP_INSTALL=0
RUNTIME_PATH="/usr/local/bin/runsc"
ADD_USER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-install)
      SKIP_INSTALL=1
      shift
      ;;
    --runtime-path)
      RUNTIME_PATH="$2"
      shift 2
      ;;
    --add-user)
      ADD_USER="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing required command: $1" >&2
    exit 1
  }
}

if [[ ! -x "$RUNTIME_PATH" ]]; then
  echo "runsc not found or not executable at: $RUNTIME_PATH" >&2
  exit 1
fi

if [[ "$(id -u)" -eq 0 ]]; then
  SUDO=""
else
  require_cmd sudo
  SUDO="sudo"
fi

if [[ "$SKIP_INSTALL" -eq 0 ]]; then
  if [[ -f /etc/os-release ]]; then
    . /etc/os-release
  fi
  if [[ "${ID_LIKE:-}" != *debian* && "${ID:-}" != "debian" && "${ID:-}" != "ubuntu" ]]; then
    echo "Unsupported OS for auto-install. Install Docker manually and re-run with --skip-install." >&2
    exit 1
  fi
  require_cmd apt-get
  $SUDO apt-get update
  $SUDO apt-get install -y docker.io
fi

require_cmd systemctl

$SUDO sh -c "cat > /etc/docker/daemon.json <<'EOF'
{
  \"default-runtime\": \"runsc\",
  \"runtimes\": {
    \"runsc\": {
      \"path\": \"${RUNTIME_PATH}\"
    }
  }
}
EOF"

$SUDO systemctl enable --now docker
$SUDO systemctl restart docker

if [[ -n "$ADD_USER" ]]; then
  $SUDO usermod -aG docker "$ADD_USER"
  echo "Added $ADD_USER to docker group. Log out/in for it to take effect."
fi

echo "Docker configured with default runtime: runsc"
echo "Verify: sudo docker info --format '{{.DefaultRuntime}}'"
