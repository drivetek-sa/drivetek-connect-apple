#!/usr/bin/env bash
set -euo pipefail

# Runs the exit node lock tests (scripts/exit-node-lock-tests) on a Mac: compiles them with the
# files that hold the decisions (DrivetekConnect/Shared/Model/Models.swift and
# ExitNodeLockEnforcement.swift, PacketTunnel/Shared/LockedTunnelRoutes.swift) and runs the
# result. Needs Xcode's swiftc. Exits non-zero when a test fails.

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

xcrun swiftc -O -o "$out/exit-node-lock-tests" \
  "$root/DrivetekConnect/Shared/Model/Models.swift" \
  "$root/DrivetekConnect/Shared/Model/ExitNodeLockEnforcement.swift" \
  "$root/PacketTunnel/Shared/LockedTunnelRoutes.swift" \
  "$root/scripts/exit-node-lock-tests/Stubs.swift" \
  "$root/scripts/exit-node-lock-tests/main.swift"
"$out/exit-node-lock-tests"
