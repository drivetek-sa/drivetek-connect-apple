#!/usr/bin/env bash
# Reset Drivetek Connect settings (DNS, MTU, and related preferences).
# Quit Drivetek Connect before running this script.

set -e

BUNDLE_ID="sa.drivetek.connect"
CONFIG_FILE="drivetek-connect.json"

DEFAULT_CONFIG='{
  "dnsOverrideEnabled": true,
  "dnsTunnelEnabled": false
}'

echo "Resetting Drivetek Connect settings (DNS, MTU, etc.)..."

write_default_config() {
  local config_path="$1"
  printf '%s\n' "$DEFAULT_CONFIG" > "$config_path"
  echo "  Wrote defaults to $config_path"
}

clear_config_at() {
  local label="$1"
  local dir="$2"
  local config_path="$dir/$CONFIG_FILE"

  if [[ ! -f "$config_path" && ! -d "$dir" ]]; then
    return 0
  fi

  echo "Clearing settings ($label)..."
  mkdir -p "$dir"
  rm -f "$config_path"
  write_default_config "$config_path"
}

clear_config_at "Application Support" "$HOME/Library/Application Support/DrivetekConnect"

echo "Done. Restart Drivetek Connect to pick up the reset settings."
