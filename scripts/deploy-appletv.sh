#!/usr/bin/env bash
# One-command (re)deploy of the tvOS app to a paired Apple TV.
#
# Reads DEVELOPMENT_TEAM and bundle identifiers from the gitignored
# tvosApp/Configuration/Secrets.xcconfig, finds the paired physical Apple TV,
# then runs scripts/run-tvos.sh (generate, build, install, launch).
#
# Usage:
#   ./scripts/deploy-appletv.sh              # first paired Apple TV
#   ./scripts/deploy-appletv.sh "Living Room" # by device name or UDID
#
# With a free (personal team) Apple ID the install stops opening after
# 7 days; rerun this script to refresh it. Data on the Apple TV is kept.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
secrets="$repo_root/tvosApp/Configuration/Secrets.xcconfig"

if [[ ! -f "$secrets" ]]; then
  echo "Missing $secrets" >&2
  echo "Copy tvosApp/Configuration/Secrets.example.xcconfig and add DEVELOPMENT_TEAM." >&2
  exit 1
fi

# Reads "KEY = value" from the xcconfig, ignoring // comments.
xcconfig_value() {
  sed -n "s|^[[:space:]]*$1[[:space:]]*=[[:space:]]*\\([^/]*\\).*|\\1|p" "$secrets" \
    | tail -n 1 | sed 's/[[:space:]]*$//'
}

team="$(xcconfig_value DEVELOPMENT_TEAM)"
bundle_id="$(xcconfig_value TVOS_BUNDLE_IDENTIFIER)"
top_shelf_id="$(xcconfig_value TVOS_TOP_SHELF_BUNDLE_IDENTIFIER)"

if [[ -z "$team" ]]; then
  echo "DEVELOPMENT_TEAM is not set in $secrets" >&2
  exit 1
fi

# Pick the device: argument (name or UDID) or the first paired physical tvOS device.
selector="${1:-}"
device_id="$(
  xcrun devicectl list devices --timeout 20 2>/dev/null \
    | awk -v want="$selector" '
        /AppleTV/ && /physical/ {
          match($0, /[0-9A-F]{8}-[0-9A-F]{16}/)
          if (RSTART == 0) next
          udid = substr($0, RSTART, RLENGTH)
          if (want == "" || index($0, want) > 0) { print udid; exit }
        }'
)"

if [[ -z "$device_id" ]]; then
  echo "No paired Apple TV found${selector:+ matching \"$selector\"}." >&2
  echo "Wake the Apple TV; it must be on the same network as this Mac." >&2
  echo "Check pairing with: xcrun devicectl list devices" >&2
  exit 1
fi

echo "Deploying to Apple TV $device_id (team $team)"
TVOS_DEVICE_ID="$device_id" \
TVOS_DEVELOPMENT_TEAM="$team" \
TVOS_BUNDLE_IDENTIFIER="${bundle_id:-com.nuvio.app.tvos.dev}" \
TVOS_TOP_SHELF_BUNDLE_IDENTIFIER="${top_shelf_id:-${bundle_id:-com.nuvio.app.tvos.dev}.topshelf}" \
  "$repo_root/scripts/run-tvos.sh" "$device_id"

profile="$repo_root/build/tvos-derived/Build/Products/Debug-appletvos/Nuvio.app/embedded.mobileprovision"
if [[ -f "$profile" ]]; then
  expires="$(security cms -D -i "$profile" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null || true)"
  [[ -n "$expires" ]] && echo "Installed. This build keeps opening until $expires (UTC)."
fi
