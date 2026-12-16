#!/usr/bin/env bash
set -euo pipefail

# Runs the exit node lock tests (scripts/exit-node-lock-tests) on a Mac: compiles them with
# DrivetekConnect/Shared/Model/Models.swift, which holds the decisions, and runs the result.
# Needs Xcode's swiftc. Exits non-zero when a test fails.

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

xcrun swiftc -O -o "$out/exit-node-lock-tests" \
  "$root/DrivetekConnect/Shared/Model/Models.swift" \
  "$root/scripts/exit-node-lock-tests/Stubs.swift" \
  "$root/scripts/exit-node-lock-tests/main.swift"
"$out/exit-node-lock-tests"
