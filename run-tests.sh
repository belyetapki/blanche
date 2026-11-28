#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
python3 "$root/tests/test_killswitch.py"
swiftc -swift-version 5 \
  "$root/menubar/StatusLogic.swift" \
  "$root/menubar/StatusLogicTests.swift" \
  -o /tmp/blanc-status-tests
/tmp/blanc-status-tests
