# runsc Networking Reference

This bundle supports two working approaches:

1) Host networking (simplest)
2) Sandbox networking via a dedicated netns + NAT (keeps isolation)

Both methods require `sudo` in this environment.

---

## 1) Host networking (quickest)

Use the host network directly (no sandbox network namespace):

```bash
sudo runsc --network=host run -bundle /home/z/bundle alpine-runsc
```

Notes:
- This bypasses gVisor's sandbox network isolation.
- DNS and outbound access use the host stack.

---

## 2) Sandbox networking (isolated) via netns + NAT

This uses gVisor's `sandbox` network mode and a pre-created netns
with a veth pair and NAT on the host.

### A) Bundle prerequisites (already applied)

The bundle is configured to use a named netns:

`/home/z/bundle/config.json` includes:

```json
{
  "type": "network",
  "path": "/var/run/netns/runsc0"
}
```

DNS inside the rootfs is set to public resolvers:

`/home/z/bundle/rootfs/etc/resolv.conf`
```
nameserver 1.1.1.1
nameserver 8.8.8.8
```

### B) Create the netns + veth + NAT (host setup)

```bash
sudo sh -c '
set -e
NETNS=runsc0
VETH_NS=veth-runsc
VETH_HOST=veth-host
SUBNET=10.200.1.0/24
HOST_IP=10.200.1.1/24
NS_IP=10.200.1.2/24
OUT_IF=enp0s1

ip netns add "$NETNS"
ip link add "$VETH_NS" type veth peer name "$VETH_HOST"
ip link set "$VETH_NS" netns "$NETNS"
ip addr add "$HOST_IP" dev "$VETH_HOST"
ip link set "$VETH_HOST" up
ip netns exec "$NETNS" ip addr add "$NS_IP" dev "$VETH_NS"
ip netns exec "$NETNS" ip link set "$VETH_NS" up
ip netns exec "$NETNS" ip link set lo up
ip netns exec "$NETNS" ip route add default via 10.200.1.1

iptables -t nat -C POSTROUTING -s "$SUBNET" -o "$OUT_IF" -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -s "$SUBNET" -o "$OUT_IF" -j MASQUERADE
iptables -C FORWARD -s "$SUBNET" -o "$OUT_IF" -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -s "$SUBNET" -o "$OUT_IF" -j ACCEPT
iptables -C FORWARD -d "$SUBNET" -i "$OUT_IF" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -d "$SUBNET" -i "$OUT_IF" -m state --state RELATED,ESTABLISHED -j ACCEPT
'
```

### C) Run the container (sandbox network)

```bash
sudo runsc run -bundle /home/z/bundle alpine-sandbox
```

### D) Cleanup (optional)

```bash
sudo ip netns del runsc0
sudo ip link del veth-host
sudo iptables -t nat -D POSTROUTING -s 10.200.1.0/24 -o enp0s1 -j MASQUERADE
sudo iptables -D FORWARD -s 10.200.1.0/24 -o enp0s1 -j ACCEPT
sudo iptables -D FORWARD -d 10.200.1.0/24 -i enp0s1 -m state --state RELATED,ESTABLISHED -j ACCEPT
```

Notes:
- The netns and iptables rules are runtime state; recreate after reboot.
- If the host interface is not `enp0s1`, adjust `OUT_IF` accordingly.
