#!/usr/bin/env bash
# Reset Drivetek Connect onboarding state and clear accounts so you can test the flow again.
# Quit Drivetek Connect before running this script.

set -e

BUNDLE_ID="sa.drivetek.connect"
KEYS=(
  "sa.drivetek.connect.Onboarding.hasSeenWelcome"
  "sa.drivetek.connect.Onboarding.hasAcknowledgedPrivacy"
  "sa.drivetek.connect.Onboarding.hasCompletedVPNInstallOnboarding"
  "sa.drivetek.connect.Onboarding.hasCompletedSystemExtensionOnboarding"
  "sa.drivetek.connect.BlockPage.userRemoved"
  "sa.drivetek.connect.BlockPage.declinedCAs"
)

echo "Resetting Drivetek Connect onboarding state and clearing accounts..."

# Standard app preferences (non-sandboxed or when running from Xcode)
for key in "${KEYS[@]}"; do
  defaults delete "$BUNDLE_ID" "$key" 2>/dev/null || true
done

# Block page certificate: remove its trust setting and the certificate from the System
# keychain, and the copy olm loads, so setup shows the certificate step again. Needs sudo.
# The subject is olm's (caCommonName in olm's blockpage/ca.go).
CA_NAME="Pangolin Block Page CA"
SYSTEM_KEYCHAIN="/Library/Keychains/System.keychain"
BLOCKPAGE_DIR="/Library/Application Support/olm/blockpage"
CA_HASHES=$(security find-certificate -a -Z -c "$CA_NAME" "$SYSTEM_KEYCHAIN" 2>/dev/null \
  | awk '/^SHA-1 hash:/ {print $3}' || true)
if [[ -n "$CA_HASHES" || -d "$BLOCKPAGE_DIR" ]]; then
  echo "Removing the block page certificate (you may be asked for your password)..."
  CERT_TMP=$(mktemp -d)
  for hash in $CA_HASHES; do
    security find-certificate -a -Z -c "$CA_NAME" -p "$SYSTEM_KEYCHAIN" 2>/dev/null \
      | awk -v h="$hash" '
          /^SHA-1 hash:/ { keep = ($3 == h) }
          keep && /BEGIN CERTIFICATE/ { out = 1 }
          out { print }
          /END CERTIFICATE/ { out = 0 }' > "$CERT_TMP/$hash.pem"
    if [[ -s "$CERT_TMP/$hash.pem" ]]; then
      sudo security remove-trusted-cert -d "$CERT_TMP/$hash.pem" 2>/dev/null || true
    fi
    sudo security delete-certificate -Z "$hash" "$SYSTEM_KEYCHAIN" >/dev/null 2>&1 || true
  done
  rm -rf "$CERT_TMP"
  sudo rm -rf "$BLOCKPAGE_DIR"
fi

# # Clear accounts
# ACCOUNTS_FILE="$HOME/Library/Application Support/DrivetekConnect/accounts.json"
# if [[ -f "$ACCOUNTS_FILE" ]]; then
#   echo "Removing accounts file (Application Support)..."
#   rm -f "$ACCOUNTS_FILE"
# fi

echo "Done. Restart Drivetek Connect to see the onboarding flow again."
