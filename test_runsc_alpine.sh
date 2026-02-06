#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: test_runsc_alpine.sh [--bundle DIR] [--host] [--sandbox]

Runs a container that checks:
  - Root filesystem is writable
  - DNS resolves
  - Network can fetch an Alpine repo index

Options:
  --bundle DIR   Bundle directory (default: /home/z/bundle)
  --host         Use host networking (overrides sandbox netns)
  --sandbox      Use sandbox networking (default)
EOF
}

BUNDLE_DIR="/home/z/bundle"
NETWORK_MODE="sandbox"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle)
      BUNDLE_DIR="$2"
      shift 2
      ;;
    --host)
      NETWORK_MODE="host"
      shift
      ;;
    --sandbox)
      NETWORK_MODE="sandbox"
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

require_cmd runsc
require_cmd jq

ROOTFS="${BUNDLE_DIR}/rootfs"
CONFIG="${BUNDLE_DIR}/config.json"

if [[ ! -d "$ROOTFS" ]]; then
  echo "rootfs not found: $ROOTFS" >&2
  exit 1
fi
if [[ ! -f "$CONFIG" ]]; then
  echo "config.json not found: $CONFIG" >&2
  exit 1
fi

if [[ "$NETWORK_MODE" == "sandbox" ]]; then
  NETNS_PATH="$(jq -r '.linux.namespaces[] | select(.type=="network") | .path // empty' "$CONFIG")"
  if [[ -n "$NETNS_PATH" && ! -e "$NETNS_PATH" ]]; then
    echo "Sandbox netns is missing: $NETNS_PATH" >&2
    echo "Run setup_runsc_alpine.sh (or create the netns) before testing." >&2
    exit 1
  fi
fi

TEST_CMD=$'set -e\n\
echo \"=== FS WRITE TEST ===\"\n\
if [ -d /root ]; then TARGET=/root/.runsc_write_test; else TARGET=/etc/.runsc_write_test; fi\n\
echo \"ok\" > \"$TARGET\"\n\
test -s \"$TARGET\"\n\
rm -f \"$TARGET\"\n\
echo \"FS OK\"\n\
\n\
echo \"=== DNS TEST ===\"\n\
if command -v nslookup >/dev/null 2>&1; then\n\
  nslookup google.com >/dev/null\n\
elif command -v getent >/dev/null 2>&1; then\n\
  getent hosts google.com >/dev/null\n\
else\n\
  echo \"No DNS tool (nslookup/getent) available\" >&2\n\
  exit 1\n\
fi\n\
echo \"DNS OK\"\n\
\n\
echo \"=== NETWORK TEST ===\"\n\
ALPINE_BRANCH=$(cut -d. -f1-2 /etc/alpine-release 2>/dev/null || echo \"3.21\")\n\
ARCH=$(cat /etc/apk/arch 2>/dev/null || uname -m)\n\
URL=\"https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/main/${ARCH}/APKINDEX.tar.gz\"\n\
NET_OK=0\n\
if command -v wget >/dev/null 2>&1; then\n\
  wget -q -O /dev/null \"$URL\" && NET_OK=1 || true\n\
  if [ $NET_OK -eq 0 ]; then\n\
    wget -q -O /dev/null \"${URL/https:/http:}\" && NET_OK=1 || true\n\
  fi\n\
fi\n\
if [ $NET_OK -eq 0 ] && command -v curl >/dev/null 2>&1; then\n\
  curl -fsSL \"$URL\" >/dev/null && NET_OK=1 || true\n\
fi\n\
if [ $NET_OK -eq 0 ] && command -v ping >/dev/null 2>&1; then\n\
  ping -c 1 1.1.1.1 >/dev/null && NET_OK=1 || true\n\
fi\n\
if [ $NET_OK -ne 1 ]; then\n\
  echo \"Network test failed\" >&2\n\
  exit 1\n\
fi\n\
echo \"NET OK\"\n\
\n\
echo \"=== ALL TESTS PASSED ===\"'

TMP_BUNDLE="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_BUNDLE"
}
trap cleanup EXIT

ln -s "$ROOTFS" "$TMP_BUNDLE/rootfs"
jq --arg cmd "$TEST_CMD" '.process.args=["sh","-ec",$cmd]' "$CONFIG" > "$TMP_BUNDLE/config.json"

CONTAINER_ID="alpine-test-$(date +%s)-$$"
RUNSC=(runsc)
if [[ "$(id -u)" -ne 0 ]]; then
  require_cmd sudo
  RUNSC=(sudo runsc)
fi

if [[ "$NETWORK_MODE" == "host" ]]; then
  RUNSC+=("--network=host")
fi

echo "Running tests in container: $CONTAINER_ID"
"${RUNSC[@]}" run -bundle "$TMP_BUNDLE" "$CONTAINER_ID"
