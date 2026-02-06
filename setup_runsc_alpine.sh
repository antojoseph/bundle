#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: setup_runsc_alpine.sh [--bundle DIR] [--force] [--skip-netns] [--run]

Creates an Alpine OCI bundle configured for runsc and (optionally) sets up
an isolated sandbox network namespace with NAT.

Options:
  --bundle DIR   Bundle directory (default: /home/z/bundle)
  --force        Remove existing rootfs before extracting
  --skip-netns   Skip creating the sandbox network namespace
  --run          Run the container after setup (sandbox network)

Environment:
  ALPINE_VERSION=3.21.0
  NETNS_NAME=runsc0
  OUT_IF=enp0s1
EOF
}

BUNDLE_DIR="/home/z/bundle"
FORCE=0
SETUP_NETNS=1
RUN_AFTER=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle)
      BUNDLE_DIR="$2"
      shift 2
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --skip-netns)
      SETUP_NETNS=0
      shift
      ;;
    --run)
      RUN_AFTER=1
      shift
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

require_cmd tar
require_cmd runsc

ARCH="$(uname -m)"
case "$ARCH" in
  aarch64|arm64) ARCH="aarch64" ;;
  x86_64|amd64) ARCH="x86_64" ;;
  *)
    echo "Unsupported architecture: $ARCH" >&2
    exit 1
    ;;
esac

ALPINE_VERSION="${ALPINE_VERSION:-3.21.0}"
ALPINE_BRANCH="${ALPINE_VERSION%.*}"

ROOTFS="${BUNDLE_DIR}/rootfs"
CONFIG="${BUNDLE_DIR}/config.json"

mkdir -p "$BUNDLE_DIR"

if [[ -d "$ROOTFS" ]]; then
  if [[ "$FORCE" -eq 1 ]]; then
    rm -rf "$ROOTFS"
  else
    echo "rootfs already exists at $ROOTFS (use --force to replace)" >&2
    exit 1
  fi
fi

mkdir -p "$ROOTFS"

MINIROOTFS_URL="https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/releases/${ARCH}/alpine-minirootfs-${ALPINE_VERSION}-${ARCH}.tar.gz"
TMP_TAR="$(mktemp)"

if command -v curl >/dev/null 2>&1; then
  curl -fsSL "$MINIROOTFS_URL" -o "$TMP_TAR"
elif command -v wget >/dev/null 2>&1; then
  wget -qO "$TMP_TAR" "$MINIROOTFS_URL"
else
  echo "Neither curl nor wget is available for download." >&2
  exit 1
fi

tar -xzf "$TMP_TAR" -C "$ROOTFS"
rm -f "$TMP_TAR"

cat > "${ROOTFS}/etc/apk/repositories" <<EOF
https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/main
https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/community
EOF

cat > "${ROOTFS}/etc/resolv.conf" <<'EOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
EOF

NETNS_NAME="${NETNS_NAME:-runsc0}"
NETNS_PATH="/var/run/netns/${NETNS_NAME}"

cat > "$CONFIG" <<EOF
{
  "ociVersion": "1.0.0",
  "process": {
    "user": {
      "uid": 0,
      "gid": 0
    },
    "args": [
      "sh",
      "-c",
      "echo '=== Testing DNS ==='; cat /etc/resolv.conf; echo ''; nslookup google.com; echo ''; echo '=== Running apk update ==='; apk update; echo ''; echo '=== Installing curl ==='; apk add curl; echo ''; echo '=== Testing curl ==='; curl -I https://www.google.com"
    ],
    "env": [
      "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
      "TERM=xterm"
    ],
    "cwd": "/",
    "capabilities": {
      "bounding": [
        "CAP_AUDIT_WRITE",
        "CAP_KILL",
        "CAP_NET_BIND_SERVICE",
        "CAP_NET_ADMIN",
        "CAP_NET_RAW"
      ],
      "effective": [
        "CAP_AUDIT_WRITE",
        "CAP_KILL",
        "CAP_NET_BIND_SERVICE",
        "CAP_NET_ADMIN",
        "CAP_NET_RAW"
      ],
      "inheritable": [
        "CAP_AUDIT_WRITE",
        "CAP_KILL",
        "CAP_NET_BIND_SERVICE",
        "CAP_NET_ADMIN",
        "CAP_NET_RAW"
      ],
      "permitted": [
        "CAP_AUDIT_WRITE",
        "CAP_KILL",
        "CAP_NET_BIND_SERVICE",
        "CAP_NET_ADMIN",
        "CAP_NET_RAW"
      ]
    },
    "rlimits": [
      {
        "type": "RLIMIT_NOFILE",
        "hard": 1024,
        "soft": 1024
      }
    ]
  },
  "root": {
    "path": "rootfs",
    "readonly": false
  },
  "hostname": "runsc",
  "mounts": [
    {
      "destination": "/proc",
      "type": "proc",
      "source": "proc"
    },
    {
      "destination": "/dev",
      "type": "tmpfs",
      "source": "tmpfs"
    },
    {
      "destination": "/sys",
      "type": "sysfs",
      "source": "sysfs",
      "options": [
        "nosuid",
        "noexec",
        "nodev",
        "ro"
      ]
    }
  ],
  "linux": {
    "namespaces": [
      { "type": "pid" },
      { "type": "ipc" },
      { "type": "uts" },
      { "type": "mount" },
      { "type": "network", "path": "${NETNS_PATH}" }
    ]
  }
}
EOF

if [[ "$SETUP_NETNS" -eq 1 ]]; then
  require_cmd ip
  require_cmd iptables

  if [[ "$(id -u)" -eq 0 ]]; then
    SUDO=""
  else
    require_cmd sudo
    SUDO="sudo"
  fi

  OUT_IF="${OUT_IF:-$($SUDO ip route show default | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')}"
  if [[ -z "${OUT_IF}" ]]; then
    echo "Could not determine default outbound interface (set OUT_IF=...)." >&2
    exit 1
  fi

  $SUDO sh -c "
set -e
NETNS='${NETNS_NAME}'
VETH_NS='veth-runsc'
VETH_HOST='veth-host'
SUBNET='10.200.1.0/24'
HOST_IP='10.200.1.1/24'
NS_IP='10.200.1.2/24'
OUT_IF='${OUT_IF}'

sysctl -w net.ipv4.ip_forward=1 >/dev/null

if ! ip netns list | grep -q \"^${NETNS}\"; then
  ip netns add \"${NETNS}\"
  ip link add \"${VETH_NS}\" type veth peer name \"${VETH_HOST}\"
  ip link set \"${VETH_NS}\" netns \"${NETNS}\"
  ip addr add \"${HOST_IP}\" dev \"${VETH_HOST}\"
  ip link set \"${VETH_HOST}\" up
  ip netns exec \"${NETNS}\" ip addr add \"${NS_IP}\" dev \"${VETH_NS}\"
  ip netns exec \"${NETNS}\" ip link set \"${VETH_NS}\" up
  ip netns exec \"${NETNS}\" ip link set lo up
  ip netns exec \"${NETNS}\" ip route add default via 10.200.1.1
fi

iptables -t nat -C POSTROUTING -s \"${SUBNET}\" -o \"${OUT_IF}\" -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -s \"${SUBNET}\" -o \"${OUT_IF}\" -j MASQUERADE
iptables -C FORWARD -s \"${SUBNET}\" -o \"${OUT_IF}\" -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -s \"${SUBNET}\" -o \"${OUT_IF}\" -j ACCEPT
iptables -C FORWARD -d \"${SUBNET}\" -i \"${OUT_IF}\" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -d \"${SUBNET}\" -i \"${OUT_IF}\" -m state --state RELATED,ESTABLISHED -j ACCEPT
"
else
  echo "Skipping netns setup. Sandbox networking will fail unless a netns exists at ${NETNS_PATH}." >&2
fi

echo "Bundle ready at: ${BUNDLE_DIR}"
echo "Config: ${CONFIG}"
echo "Rootfs: ${ROOTFS}"

if [[ "$RUN_AFTER" -eq 1 ]]; then
  if [[ "$(id -u)" -eq 0 ]]; then
    runsc run -bundle "${BUNDLE_DIR}" alpine-sandbox
  else
    sudo runsc run -bundle "${BUNDLE_DIR}" alpine-sandbox
  fi
fi
