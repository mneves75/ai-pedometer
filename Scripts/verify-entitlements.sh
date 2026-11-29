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

# Enforce exact typed entitlement dictionaries so unexpected capabilities or altered values fail closed.
python3 - "$IOS_ENTITLEMENTS" "$WIDGETS_ENTITLEMENTS" "$WATCH_ENTITLEMENTS" "$APP_GROUP" "${ENHANCED_SECURITY_ENTITLEMENTS:-0}" <<'PY'
import plistlib, sys
ios_path, wid_path, watch_path, app_group, enhanced = sys.argv[1:6]

def assert_exact_dict(path, expected):
    with open(path, "rb") as f:
        actual = plistlib.load(f)
    if not isinstance(actual, dict):
        sys.exit(f"Entitlements check failed: {path} root is not a dict")
    if set(actual.keys()) != set(expected.keys()):
        sys.exit(f"Entitlements check failed: {path} unexpected keys {sorted(actual.keys())} (expected {sorted(expected.keys())})")
    for k, exp_v in expected.items():
        act_v = actual[k]
        if type(act_v) is not type(exp_v) or act_v != exp_v:
            sys.exit(f"Entitlements check failed: {path} key '{k}' expected {exp_v!r} ({type(exp_v).__name__}), got {act_v!r} ({type(act_v).__name__})")

assert_exact_dict(watch_path, {})
assert_exact_dict(wid_path, {"com.apple.security.application-groups": [app_group]})
expected_ios = {
    "com.apple.developer.healthkit": True,
    "com.apple.security.application-groups": [app_group],
}
if enhanced == "1":
    expected_ios.update({
        "com.apple.security.hardened-process": True,
        "com.apple.security.hardened-process.hardened-heap": True,
        "com.apple.security.hardened-process.dyld-ro": True,
        "com.apple.security.hardened-process.platform-restrictions-string": "2",
        "com.apple.security.hardened-process.enhanced-security-version-string": "2",
    })
assert_exact_dict(ios_path, expected_ios)
PY

echo "OK: entitlements are valid"
