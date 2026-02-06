# runsc Alpine Bundle

This repo contains a reproducible Alpine Linux OCI bundle configured for
`runsc` (gVisor), plus scripts to set up sandbox networking and validate
filesystem + network behavior.

The root filesystem is **generated** by the setup script and is **not**
tracked in git.

---

## Requirements

Host (Linux VM) requirements:
- `runsc` installed and available in `PATH`
- `sudo` access (for netns + iptables)
- `iproute2` (`ip`)
- `iptables`
- `tar`
- `curl` or `wget` (to download the Alpine minirootfs)
- `jq` (used by the test script)

Network requirements:
- Outbound internet access to `dl-cdn.alpinelinux.org`

Supported architectures: `aarch64` and `x86_64`.

---

## Quick start (sandbox networking)

```bash
./setup_runsc_alpine.sh --run
```

This will:
1) Download and extract an Alpine minirootfs
2) Write `config.json` with the same process + capabilities used here
3) Create a sandbox network namespace with NAT
4) Run the container

---

## Host networking (simplest)

```bash
sudo runsc --network=host run -bundle /home/z/bundle alpine-runsc
```

This bypasses the sandbox netstack and uses the host network directly.

---

## Sandbox networking details

See `RUNSC_NETWORKING.md` for:
- netns + veth + NAT setup
- cleanup
- notes about persistence across reboots

---

## Testing

Sandbox networking (default):
```bash
./test_runsc_alpine.sh
```

Host networking:
```bash
./test_runsc_alpine.sh --host
```

---

## Docker + gVisor (runsc as default runtime)

If you want Docker to use gVisor by default, run:

```bash
./setup_docker_gvisor.sh
```

Verify:
```bash
sudo docker info --format '{{.DefaultRuntime}}'
```

Run Docker without sudo (requires re-login):
```bash
sudo usermod -aG docker "$USER"
```

Example container:
```bash
sudo docker run --rm alpine:3.21 uname -a
```

To override and use runc:
```bash
sudo docker run --rm --runtime=runc alpine:3.21 uname -a
```

---

## Notes

- The sandbox netns is runtime state (`/var/run/netns/runsc0`).
  Recreate it after reboot by re-running `setup_runsc_alpine.sh`.
- If the host outbound interface is not `enp0s1`, set `OUT_IF=...` when
  running the setup script.
