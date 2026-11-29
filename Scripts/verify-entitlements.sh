#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

fail() {
  echo "Entitlements check failed: $*" >&2
  exit 1
}

require_plist_key_exists() {
  local file="$1"
  local key="$2"

  /usr/libexec/PlistBuddy -c "Print :${key}" "$file" >/dev/null 2>&1 || fail "${file} missing key '${key}'"
}

require_plist_key_true() {
  local file="$1"
  local key="$2"

  local v
  v="$(/usr/libexec/PlistBuddy -c "Print :${key}" "$file" 2>/dev/null || true)"
  [[ "$v" == "true" || "$v" == "YES" || "$v" == "1" ]] || fail "${file} key '${key}' is not true (got: '${v}')"
}

require_plist_key_absent() {
  local file="$1"
  local key="$2"

  if /usr/libexec/PlistBuddy -c "Print :${key}" "$file" >/dev/null 2>&1; then
    fail "${file} unexpectedly contains key '${key}'"
  fi
}

require_array_contains() {
  local file="$1"
  local key="$2"
  local expected="$3"

  require_plist_key_exists "$file" "$key"

  local i=0
  while true; do
    local item
    item="$(/usr/libexec/PlistBuddy -c "Print :${key}:${i}" "$file" 2>/dev/null || true)"
    if [[ -z "$item" ]]; then
      break
    fi
    if [[ "$item" == "$expected" ]]; then
      return 0
    fi
    i=$((i + 1))
  done

  fail "${file} key '${key}' does not contain '${expected}'"
}

IOS_ENTITLEMENTS="AIPedometer/Resources/AIPedometer.entitlements"
WATCH_ENTITLEMENTS="AIPedometerWatch/Resources/AIPedometerWatch.entitlements"
WIDGETS_ENTITLEMENTS="AIPedometerWidgets/Resources/AIPedometerWidgets.entitlements"

APP_GROUP="group.com.mneves.aipedometer"

[[ -f "$IOS_ENTITLEMENTS" ]] || fail "missing ${IOS_ENTITLEMENTS}"
[[ -f "$WATCH_ENTITLEMENTS" ]] || fail "missing ${WATCH_ENTITLEMENTS}"
[[ -f "$WIDGETS_ENTITLEMENTS" ]] || fail "missing ${WIDGETS_ENTITLEMENTS}"

for entitlements_file in \
  "$IOS_ENTITLEMENTS" \
  "$WATCH_ENTITLEMENTS" \
  "$WIDGETS_ENTITLEMENTS"; do
  /usr/bin/plutil -lint "$entitlements_file" >/dev/null \
    || fail "${entitlements_file} is not a valid plist"
done

require_plist_key_true "$IOS_ENTITLEMENTS" "com.apple.developer.healthkit"
require_array_contains "$IOS_ENTITLEMENTS" "com.apple.security.application-groups" "$APP_GROUP"

require_plist_key_absent "$WATCH_ENTITLEMENTS" "com.apple.developer.healthkit"
require_plist_key_absent "$WATCH_ENTITLEMENTS" "com.apple.security.application-groups"

require_array_contains "$WIDGETS_ENTITLEMENTS" "com.apple.security.application-groups" "$APP_GROUP"
# Only the iOS app owns HealthKit; widgets read app-group snapshots.
require_plist_key_absent "$WIDGETS_ENTITLEMENTS" "com.apple.developer.healthkit"

# Hardened-process keys stay staged behind the explicit opt-in until the team provisioning profile
# carries the Enhanced Security capability; signing with them otherwise fails.
if [[ "${ENHANCED_SECURITY_ENTITLEMENTS:-0}" == "1" ]]; then
  require_plist_key_true "$IOS_ENTITLEMENTS" "com.apple.security.hardened-process"
  require_plist_key_true "$IOS_ENTITLEMENTS" "com.apple.security.hardened-process.hardened-heap"
  require_plist_key_true "$IOS_ENTITLEMENTS" "com.apple.security.hardened-process.dyld-ro"
  require_plist_key_exists "$IOS_ENTITLEMENTS" "com.apple.security.hardened-process.platform-restrictions-string"
  require_plist_key_exists "$IOS_ENTITLEMENTS" "com.apple.security.hardened-process.enhanced-security-version-string"
else
  require_plist_key_absent "$IOS_ENTITLEMENTS" "com.apple.security.hardened-process"
fi
require_plist_key_absent "$WIDGETS_ENTITLEMENTS" "com.apple.security.hardened-process"
require_plist_key_absent "$WATCH_ENTITLEMENTS" "com.apple.security.hardened-process"

# Enforce exact top-level key sets so unexpected capabilities fail closed on every target.
python3 - "$IOS_ENTITLEMENTS" "$WIDGETS_ENTITLEMENTS" "$WATCH_ENTITLEMENTS" "${ENHANCED_SECURITY_ENTITLEMENTS:-0}" <<'PY'
import plistlib, sys
ios_path, wid_path, watch_path, enhanced = sys.argv[1:5]
with open(watch_path, "rb") as f:
    watch_keys = set(plistlib.load(f).keys())
if watch_keys:
    sys.exit(f"Entitlements check failed: {watch_path} must be empty (got: {sorted(watch_keys)})")
with open(wid_path, "rb") as f:
    wid_keys = set(plistlib.load(f).keys())
if wid_keys != {"com.apple.security.application-groups"}:
    sys.exit(f"Entitlements check failed: {wid_path} unexpected keys {sorted(wid_keys)}")
expected_ios = {"com.apple.developer.healthkit", "com.apple.security.application-groups"}
if enhanced == "1":
    expected_ios |= {
        "com.apple.security.hardened-process",
        "com.apple.security.hardened-process.hardened-heap",
        "com.apple.security.hardened-process.dyld-ro",
        "com.apple.security.hardened-process.platform-restrictions-string",
        "com.apple.security.hardened-process.enhanced-security-version-string",
    }
with open(ios_path, "rb") as f:
    ios_keys = set(plistlib.load(f).keys())
if ios_keys != expected_ios:
    sys.exit(f"Entitlements check failed: {ios_path} unexpected keys {sorted(ios_keys)} (expected {sorted(expected_ios)})")
PY

echo "OK: entitlements are valid"
