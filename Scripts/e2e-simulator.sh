#!/usr/bin/env bash
# Builds once, runs the tests on one simulator and keeps the evidence.
#
#   E2E_IOS_UDID=<id> bash Scripts/e2e-simulator.sh                                   every test
#   E2E_IOS_UDID=<id> bash Scripts/e2e-simulator.sh -only-testing:AIPedometerUITests  any xcodebuild selectors
#
# E2E_WATCH_UDID=<id> also installs, launches and photographs the watch app from the same build.
# E2E_OUT_DIR and E2E_DERIVED_DATA move the evidence and the build products.
#
# Other sessions own simulators on this machine, and simctl also accepts names and "booted", so an exact
# ID is required. Only a GitHub-hosted runner, which is thrown away afterwards, may choose its own.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=Scripts/lib/xcode-toolchain.sh
source Scripts/lib/xcode-toolchain.sh

out="${E2E_OUT_DIR:-output/e2e-$(date +%Y-%m-%d-%H%M%S)}"
derived_data="${E2E_DERIVED_DATA:-DerivedData/e2e}"
ios="${E2E_IOS_UDID:-}"
watch="${E2E_WATCH_UDID:-}"

# Failures of the simulator itself. "Failed to get matching snapshots" is not one of them: XCTest also
# reports a frozen main thread that way, and a retry would hide it.
simulator_failure='NSMachErrorDomain|server died|Failed to initialize for UI testing|AX loaded notification|kAXErrorAPIDisabled|background assertion'

newest_iphone() {
  xcrun simctl list devices available --json | python3 -c '
import json, re, sys
phones = [
    (tuple(map(int, version[1].split("-"))), device["udid"])
    for runtime, devices in json.load(sys.stdin)["devices"].items()
    if (version := re.search(r"\.iOS-([0-9-]+)$", runtime))
    for device in devices
    if device["name"].startswith("iPhone")
]
print(max(phones, key=lambda phone: phone[0])[1])'
}

# When a command fails, the terminal gets its errors, or the end of its log if it named none.
logged() {
  local log="${out}/$1.log"
  shift
  "$@" >"${log}" 2>&1 && return
  { grep -E 'error: |✘ ' "${log}" || tail -n 60 "${log}"; } >&2
  echo "ERRO: comando falhou; log completo em ${log}" >&2
  return 1
}

on_iphone() {
  xcodebuild -scheme AIPedometer -destination "platform=iOS Simulator,id=${ios}" \
    -derivedDataPath "${derived_data}" -parallel-testing-enabled NO "$@"
}

aipedometer_select_xcode
if [[ -z "${ios}" && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
  ios="$(newest_iphone)"
fi
for udid in "${ios}" ${watch:+"${watch}"}; do
  if [[ ! "${udid}" =~ ^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$ ]]; then
    echo "ERRO: defina E2E_IOS_UDID (e E2E_WATCH_UDID) com o ID exato do simulador reservado; recebido: '${udid}'." >&2
    exit 2
  fi
done
mkdir -p "${out}"
echo "iPhone ${ios}; evidências em ${out}"

# The boot needs nothing from the build, so both run at once.
xcrun simctl bootstatus "${ios}" -b >"${out}/boot.log" 2>&1 &
boot=$!
logged build on_iphone build-for-testing
wait "${boot}"

for attempt in 1 2 3; do
  rm -rf "${out}/Tests.xcresult"
  if logged "tests-${attempt}" on_iphone test-without-building -resultBundlePath "${out}/Tests.xcresult" "$@"; then
    break
  fi
  if [[ ${attempt} == 3 ]] || ! grep -Eq "${simulator_failure}" "${out}/tests-${attempt}.log"; then
    exit 1
  fi
  echo "O simulador falhou; reiniciando para a tentativa $((attempt + 1))." >&2
  xcrun simctl shutdown "${ios}" || true
  xcrun simctl bootstatus "${ios}" -b >/dev/null
done

# xcodebuild can exit 0 after running nothing; the result bundle cannot hide that.
python3 Scripts/xcresult-summary.py "${out}/Tests.xcresult" --validate | tee "${out}/summary.md"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  cat "${out}/summary.md" >>"${GITHUB_STEP_SUMMARY}"
else
  # Captures by name, for review and for Scripts/appstore-materials-prepare.sh.
  rm -rf "${out}/screenshots"
  xcrun xcresulttool export attachments --path "${out}/Tests.xcresult" --output-path "${out}/screenshots" >/dev/null
  python3 - "${out}/screenshots" <<'PY'
import json, pathlib, sys
folder = pathlib.Path(sys.argv[1])
for test in json.loads((folder / "manifest.json").read_text()):
    for capture in test["attachments"]:
        (folder / capture["exportedFileName"]).rename(folder / capture["suggestedHumanReadableName"].replace("/", "-"))
PY
fi

if [[ -n "${watch}" ]]; then
  xcrun simctl bootstatus "${watch}" -b >/dev/null
  xcrun simctl install "${watch}" "${derived_data}/Build/Products/Debug-watchsimulator/AIPedometerWatch.app"
  xcrun simctl launch "${watch}" com.mneves.aipedometer.watch
  rm -f "${out}/watch.png"
  xcrun simctl io "${watch}" screenshot "${out}/watch.png"
  [[ -s "${out}/watch.png" ]]
fi

echo OK
