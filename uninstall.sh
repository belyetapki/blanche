#!/bin/bash
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(id -u)" -ne 0 ]]; then
  echo "Запустите: sudo \"$SRC/uninstall.sh\"" >&2
  exit 1
fi
launchctl bootout system /Library/LaunchDaemons/dev.blanc.killswitch.plist 2>/dev/null || true
rm -f /Library/LaunchDaemons/dev.blanc.killswitch.plist
pfctl -a blanc-killswitch -F all 2>/dev/null || true
if [[ -f /etc/pf.conf.bak.blanc-killswitch ]]; then
  cp /etc/pf.conf.bak.blanc-killswitch /etc/pf.conf
  pfctl -f /etc/pf.conf || true
fi
echo "Kill switch снят."
