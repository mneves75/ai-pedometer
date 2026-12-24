#!/usr/bin/env bash
# Runs the real script against fake Apple tools: what it touches, what it retries, what it accepts.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
mkdir -p "${tmp}/bin"

iphone=11111111-2222-3333-4444-555555555555
newest=99999999-2222-3333-4444-555555555555
ipad=77777777-2222-3333-4444-555555555555
watch=AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE

cat >"${tmp}/bin/xcodebuild" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == -version ]]; then printf 'Xcode 26.6\nBuild version TEST\n'; exit; fi
echo "xcodebuild $*" >>"${CALLS}"
while [[ "$1" != -resultBundlePath ]]; do shift; done
mkdir -p "$2"
if [[ -s "${FAILURES}" ]]; then
  head -n 1 "${FAILURES}"
  sed -i '' 1d "${FAILURES}"
  seq 100
  exit 65
fi
EOF
cat >"${tmp}/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"${CALLS}"
[[ -z "${BREAK:-}" || "$*" != *"${BREAK}"* ]] || exit 42
case "$*" in
  'simctl list devices available --json')
    older=11111111-2222-3333-4444-555555555555 newest=99999999-2222-3333-4444-555555555555
    ipad=77777777-2222-3333-4444-555555555555
    echo '{"devices": {
      "com.apple.CoreSimulator.SimRuntime.iOS-26-9": [{"name": "iPhone 17", "udid": "'"${older}"'"}],
      "com.apple.CoreSimulator.SimRuntime.iOS-26-10": [{"name": "iPad", "udid": "'"${ipad}"'"}, {"name": "iPhone 17", "udid": "'"${newest}"'"}],
      "com.apple.CoreSimulator.SimRuntime.watchOS-27-0": [{"name": "Apple Watch", "udid": "1"}]}}' ;;
  *'get test-results summary'*)
    echo "{\"result\": \"Passed\", \"totalTestCount\": ${TESTS:-1}, \"passedTests\": ${TESTS:-1}, \"failedTests\": 0, \"skippedTests\": 0}" ;;
  *'export attachments'*)
    mkdir -p "${!#}"
    echo capture >"${!#}/raw.png"
    echo '[{"attachments": [{"exportedFileName": "raw.png", "suggestedHumanReadableName": "Dashboard_0.png"}]}]' >"${!#}/manifest.json" ;;
  *screenshot*) echo capture >"${!#}" ;;
esac
EOF
chmod +x "${tmp}/bin/"*

# e2e <expected exit> <label> [VARIABLE=value...] [-- script arguments]
e2e() {
  local expected="$1" settings=() status=0
  label="$2"
  shift 2
  while [[ $# -gt 0 && "$1" != -- ]]; do settings+=("$1"); shift; done
  [[ $# -eq 0 ]] || shift
  : >"${tmp}/calls"
  env -u CI -u GITHUB_STEP_SUMMARY -u RUNNER_ENVIRONMENT PATH="${tmp}/bin:${PATH}" \
    AIPEDOMETER_XCODE_FALLBACK="${tmp}" CALLS="${tmp}/calls" FAILURES="${tmp}/failures" \
    E2E_OUT_DIR="${tmp}/${label}" E2E_DERIVED_DATA="${tmp}/products" ${settings[@]+"${settings[@]}"} \
    /bin/bash "${root}/Scripts/e2e-simulator.sh" "$@" >"${tmp}/log" 2>&1 || status=$?
  if [[ "${status}" != "${expected}" ]] || { [[ "${status}" != 0 ]] && grep -qx OK "${tmp}/log"; }; then
    echo "FAIL ${label}: exit ${status}, expected ${expected}" >&2
    cat "${tmp}/log" >&2
    exit 1
  fi
}
called() { grep -cF -- "$1" "${tmp}/calls" || true; }
expect() { [[ "$2" == "$3" ]] || { echo "FAIL ${label}: $1 is $2, expected $3" >&2; cat "${tmp}/calls" >&2; exit 1; }; }

: >"${tmp}/failures"

# Without an exact ID nothing is touched, even on another CI service.
for settings in "" CI=true E2E_IOS_UDID=booted "E2E_IOS_UDID=iPhone 17" "E2E_IOS_UDID=${iphone} E2E_WATCH_UDID=booted"; do
  rejected=()
  case "${settings}" in
    *" E2E_"*) rejected=("${settings%% *}" "${settings#* }") ;;
    ?*) rejected=("${settings}") ;;
  esac
  e2e 2 "rejects ${settings:-nothing}" ${rejected[@]+"${rejected[@]}"}
  expect "tool calls" "$(wc -l <"${tmp}/calls" | tr -d ' ')" 0
done

e2e 0 selected "E2E_IOS_UDID=${iphone}" -- -only-testing:AIPedometerUITests
expect "runs with the selector" "$(called '-only-testing:AIPedometerUITests')" 1
expect "calls on another simulator" "$(called "${newest}")" 0
[[ -s "${tmp}/selected/screenshots/Dashboard_0.png" ]]
e2e 1 selected "E2E_IOS_UDID=${iphone}"
expect "test runs over old evidence" "$(called 'xcodebuild test')" 0

e2e 0 hosted RUNNER_ENVIRONMENT=github-hosted "GITHUB_STEP_SUMMARY=${tmp}/step-summary"
expect "runs on the newest iPhone" "$(called "platform=iOS Simulator,id=${newest}")" 1
grep -q Passed "${tmp}/step-summary"
e2e 0 hosted-ipad RUNNER_ENVIRONMENT=github-hosted E2E_DEVICE=iPad "GITHUB_STEP_SUMMARY=${tmp}/step-summary"
expect "runs on the iPad" "$(called "platform=iOS Simulator,id=${ipad}")" 1

# A simulator failure is retried on a fresh boot, twice at most. A test failure or a frozen app never is.
echo 'NSMachErrorDomain Code=-308 "(ipc/mig) server died"' >"${tmp}/failures"
e2e 0 transient "E2E_IOS_UDID=${iphone}"
expect "test runs" "$(called 'xcodebuild test')" 2
expect "restarts" "$(called "simctl shutdown ${iphone}")" 1
printf 'Failed to get background assertion for target app\n%.0s' 1 2 3 >"${tmp}/failures"
e2e 1 persistent "E2E_IOS_UDID=${iphone}"
expect "test runs" "$(called 'xcodebuild test')" 3
for failure in 'A.swift:1: error: -[A a] : XCTAssertEqual failed: ("1") is not equal to ("2")' \
  'A.swift:1: error: -[A a] : Failed to get matching snapshots: process main thread busy for 30.0s' \
  '✘ Test a() recorded an issue at A.swift:1:1: Expectation failed: 1 == 2'; do
  echo "${failure}" >"${tmp}/failures"
  e2e 1 "failure ${failure%%:*} ${#failure}" "E2E_IOS_UDID=${iphone}"
  expect "test runs" "$(called 'xcodebuild test')" 1
  expect "reported failures" "$(grep -cF -- "${failure}" "${tmp}/log" || true)" 1
done

e2e 5 no-tests "E2E_IOS_UDID=${iphone}" TESTS=0

both=("E2E_IOS_UDID=${iphone}" "E2E_WATCH_UDID=${watch}")
e2e 0 watch "${both[@]}"
[[ -s "${tmp}/watch/watch.png" ]]
expect "first watch step" "$(grep -E -m 1 "simctl (install|launch) ${watch}" "${tmp}/calls")" \
  "simctl install ${watch} ${tmp}/products/Build/Products/Debug-watchsimulator/AIPedometerWatch.app"
for step in install launch screenshot; do
  e2e 42 "watch-${step}" "${both[@]}" "BREAK=simctl ${step/screenshot/io}"
done

echo "e2e-simulator.sh tests passed."
