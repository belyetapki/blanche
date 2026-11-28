#!/bin/bash
# on  — установить при необходимости и запустить фильтр
# off — остановить фильтр, не удаляя его
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
PLIST=/Library/LaunchDaemons/dev.blanc.killswitch.plist
ACTION="${1:-}"

anchor_ready() {
  [[ -f "$PLIST" ]] || return 1
  awk '
    /dummynet-anchor "com\.apple\/\*"/ { seen = 1 }
    /anchor "blanc-killswitch"/ { if (seen) ok = 1 }
    END { exit ok ? 0 : 1 }
  ' /etc/pf.conf
}

case "$ACTION" in
  on)
    if ! anchor_ready; then
      "$SRC/install.sh"
      exit 0
    fi
    if [[ -f "$SRC/blanc-killswitch.py" ]]; then
      cp "$SRC/blanc-killswitch.py" /usr/local/libexec/blanc-killswitch.py
      chmod 755 /usr/local/libexec/blanc-killswitch.py
    fi
    launchctl enable system/dev.blanc.killswitch || true
    launchctl bootstrap system "$PLIST" 2>/dev/null || true
    launchctl kickstart -k system/dev.blanc.killswitch
    ;;
  off)
    launchctl bootout system "$PLIST" 2>/dev/null || true
    pfctl -a blanc-killswitch -F all 2>/dev/null || true
    ;;
  *)
    echo "usage: control.sh on|off" >&2
    exit 1
    ;;
esac
