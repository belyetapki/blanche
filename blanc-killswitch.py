#!/usr/bin/env python3
"""Point a pf kill switch at the servers BlancVPN is using right now.

VPNKill cannot learn a server that the app dials by hostname. This watcher
reads the live sockets of VPNNetworkExtension and allows only those public
addresses out of the physical interfaces.
"""

import ipaddress
import os
import re
import signal
import subprocess
import sys
import time

ANCHOR = "blanc-killswitch"
RULES = "/etc/pf.anchors/blanc-killswitch"
STATE = "/var/db/blanc-killswitch/servers"
INTERVAL = 1.0

V4_SKIP = [
    ipaddress.ip_network(n)
    for n in (
        "0.0.0.0/8",
        "10.0.0.0/8",
        "127.0.0.0/8",
        "169.254.0.0/16",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "198.18.0.0/15",
        "224.0.0.0/4",
        "255.255.255.255/32",
    )
]


def run(args):
    return subprocess.run(args, check=False, capture_output=True, text=True)


def log(msg):
    sys.stderr.write(msg + "\n")
    sys.stderr.flush()


def skip_dest(text):
    try:
        addr = ipaddress.ip_address(text)
    except ValueError:
        return True
    if addr.version == 6:
        return addr.is_loopback or addr.is_link_local or addr.is_multicast or addr.is_unspecified
    return any(addr in net for net in V4_SKIP)


def skip_source(text):
    try:
        addr = ipaddress.ip_address(text)
    except ValueError:
        return True
    if addr.is_loopback or addr.is_link_local or addr.is_unspecified:
        return True
    if addr.version == 4 and addr in ipaddress.ip_network("198.18.0.0/15"):
        return True
    return False


def host_of(endpoint):
    endpoint = endpoint.split("%", 1)[0]
    if endpoint.startswith("["):
        return endpoint[1:].split("]", 1)[0]
    return endpoint.rsplit(":", 1)[0]


def extension_pid():
    found = run(["/usr/bin/pgrep", "-f", "VPNNetworkExtension.app"])
    pids = [p for p in found.stdout.split() if p.isdigit()]
    return pids[0] if pids else None


def parse_lsof(text):
    """Return established counts and SYN destinations from lsof output."""
    established = {}
    starting = set()
    for line in text.splitlines():
        if "->" not in line:
            continue
        state = "ESTABLISHED" if "ESTABLISHED" in line else "SYN_SENT" if "SYN_SENT" in line else ""
        if not state:
            continue
        name = line.split()[8]
        left, right = name.split("->", 1)
        src, dst = host_of(left), host_of(right.split(" ", 1)[0])
        if skip_source(src) or skip_dest(dst):
            continue
        if state == "ESTABLISHED":
            established[dst] = established.get(dst, 0) + 1
        else:
            starting.add(dst)
    return established, starting


def select_servers(established, starting, remembered):
    """Remember only a busy tunnel address, but keep a new address open while it connects.

    A server move often starts with one or two sockets. Blocking those sockets
    means the new address can never reach the threshold and the tunnel dies.
    """
    tunnel = {ip for ip, count in established.items() if count >= 5}
    remembered = set(tunnel) if tunnel else set(remembered)
    active = set(established) | set(starting) | remembered
    return active, remembered


def socket_servers():
    """Public peers of the BlancVPN extension, counted by established sockets."""
    pid = extension_pid()
    if not pid:
        return {}, set()
    listed = run(["/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-iTCP"])
    return parse_lsof(listed.stdout)


def public_destinations(text):
    """Public peers of a side channel such as Tailscale. They are not a VPN server."""
    found = set()
    for line in text.splitlines():
        if "->" not in line:
            continue
        if "ESTABLISHED" not in line and "SYN_SENT" not in line and "UDP" not in line:
            continue
        name = next((part for part in line.split() if "->" in part), "")
        if "->" not in name:
            continue
        left, right = name.split("->", 1)
        src, dst = host_of(left), host_of(right.split(" ", 1)[0])
        if skip_source(src) or skip_dest(dst):
            continue
        found.add(dst)
    return found


def with_side_channel(active, remembered, peers):
    return set(active) | set(peers), set(remembered)


def tailscale_peers():
    found = run(["/usr/bin/pgrep", "-f", "io.tailscale.ipn.macsys.network-extension"])
    peers = set()
    for pid in found.stdout.split():
        if not pid.isdigit():
            continue
        listed = run(["/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-i"])
        peers |= public_destinations(listed.stdout)
    return peers


def physical_interfaces():
    listed = run(["/usr/sbin/networksetup", "-listallhardwareports"])
    names = re.findall(r"Device: (\S+)", listed.stdout)
    present = set(run(["/sbin/ifconfig", "-l"]).stdout.split())
    extra = [n for n in ("awdl0", "llw0", "bridge0") if n in present]
    out = []
    for name in names + extra:
        if name.startswith(("utun", "lo", "gif", "stf", "awdl", "llw", "bridge", "ap", "anpi")):
            if name not in ("awdl0", "llw0", "bridge0"):
                continue
        if name in present and name not in out:
            out.append(name)
    return out or ["en0"]


def write_rules(servers):
    lines = [
        "pass out quick inet proto udp from any port 68 to any port 67 keep state",
        "pass out quick inet from any to 10.0.0.0/8 keep state",
        "pass out quick inet from any to 172.16.0.0/12 keep state",
        "pass out quick inet from any to 192.168.0.0/16 keep state",
        "pass out quick inet from any to 169.254.0.0/16 keep state",
        "pass out quick inet from any to 100.64.0.0/10 keep state",
        "pass out quick inet6 from any to fd7a:115c:a1e0::/48 keep state",
    ]
    for server in sorted(servers, key=lambda item: (":" in item, item)):
        family = "inet6" if ":" in server else "inet"
        lines.append(f"pass out quick {family} proto tcp from any to {server} keep state")
        lines.append(f"pass out quick {family} proto udp from any to {server} keep state")
    for iface in physical_interfaces():
        lines.append(f"block drop out quick on {iface} all")
    text = "\n".join(lines) + "\n"
    tmp = RULES + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write(text)
    os.replace(tmp, RULES)
    check = run(["/sbin/pfctl", "-nf", RULES])
    if check.returncode != 0:
        log(check.stderr.strip() or "pf rules rejected")
        return False
    loaded = run(["/sbin/pfctl", "-a", ANCHOR, "-f", RULES])
    if loaded.returncode != 0:
        log(loaded.stderr.strip() or "pfctl failed")
        return False
    run(["/sbin/pfctl", "-E"])
    return True


def load_state():
    try:
        with open(STATE, encoding="utf-8") as handle:
            return {line.strip() for line in handle if line.strip()}
    except FileNotFoundError:
        return set()


def save_state(servers):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE, "w", encoding="utf-8") as handle:
        handle.write("\n".join(sorted(servers)) + ("\n" if servers else ""))


def disarm_rules_file():
    """Leave a file that a later pf reload cannot turn back into a block."""
    text = "pass out quick inet proto udp from any port 68 to any port 67 keep state\n"
    tmp = RULES + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, RULES)
    except OSError as exc:
        log(str(exc))


def clear_anchor():
    disarm_rules_file()
    run(["/sbin/pfctl", "-a", ANCHOR, "-F", "all"])


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    signal.signal(signal.SIGINT, lambda *_: sys.exit(0))
    remembered = load_state()
    applied = None
    try:
        while True:
            established, starting = socket_servers()
            active, next_remembered = select_servers(established, starting, remembered)
            active, next_remembered = with_side_channel(active, next_remembered, tailscale_peers())
            if next_remembered != remembered:
                remembered = next_remembered
                save_state(remembered)
            if active != applied and active:
                if write_rules(active):
                    applied = set(active)
                    log("allow " + ", ".join(sorted(active)))
            elif not active and applied:
                clear_anchor()
                applied = set()
                log("no server yet, filter open")
            time.sleep(INTERVAL)
    finally:
        clear_anchor()
        log("filter cleared")


if __name__ == "__main__":
    main()
