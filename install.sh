#!/bin/bash
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(id -u)" -ne 0 ]]; then
  echo "Запустите: sudo \"$SRC/install.sh\"" >&2
  exit 1
fi
mkdir -p /usr/local/libexec /etc/pf.anchors /var/db/blanc-killswitch
cp "$SRC/blanc-killswitch.py" /usr/local/libexec/blanc-killswitch.py
chmod 755 /usr/local/libexec/blanc-killswitch.py
cp "$SRC/dev.blanc.killswitch.plist" /Library/LaunchDaemons/dev.blanc.killswitch.plist
chmod 644 /Library/LaunchDaemons/dev.blanc.killswitch.plist
if [[ ! -f /etc/pf.anchors/blanc-killswitch ]]; then
  printf '%s\n' 'pass out quick inet proto udp from any port 68 to any port 67 keep state' > /etc/pf.anchors/blanc-killswitch
fi
if [[ ! -f /etc/pf.conf.bak.blanc-killswitch ]]; then
  cp /etc/pf.conf /etc/pf.conf.bak.blanc-killswitch
fi
python3 - << 'PY'
from pathlib import Path
path = Path("/etc/pf.conf")
lines = [line for line in path.read_text().splitlines(keepends=True) if "blanc-killswitch" not in line]
insert = [
    'anchor "blanc-killswitch"\n',
    'load anchor "blanc-killswitch" from "/etc/pf.anchors/blanc-killswitch"\n',
]
out = []
placed = False
for line in lines:
    out.append(line)
    if line.startswith('dummynet-anchor "com.apple/*"'):
        out.extend(insert)
        placed = True
if not placed:
    raise SystemExit("в /etc/pf.conf нет dummynet-anchor, правку нужно сделать вручную")
path.write_text("".join(out))
PY
pfctl -nf /etc/pf.conf
pfctl -f /etc/pf.conf
pfctl -E || true
launchctl bootout system /Library/LaunchDaemons/dev.blanc.killswitch.plist 2>/dev/null || true
launchctl bootstrap system /Library/LaunchDaemons/dev.blanc.killswitch.plist
launchctl enable system/dev.blanc.killswitch
echo "Включено. Arm в VPNKill оставьте выключенным."
echo "Проверка: curl -4 --max-time 10 https://ifconfig.me"
