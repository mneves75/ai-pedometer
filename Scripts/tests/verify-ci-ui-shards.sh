#!/usr/bin/env bash
# Ensures the union of iPhone UI test shards in .github/workflows/ci.yml covers
# 100% of test methods in AIPedometerUITests/AIPedometerUITests.swift (no silent skips).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ci_file="${root}/.github/workflows/ci.yml"
ui_file="${root}/AIPedometerUITests/AIPedometerUITests.swift"

check_coverage() {
  local workflow="$1"
  local tests_swift="$2"
  python3 - "$workflow" "$tests_swift" <<'PY'
import pathlib, re, sys

ci_lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
ui_text = pathlib.Path(sys.argv[2]).read_text()

defined = set(re.findall(r"^\s*func\s+(test[A-Za-z0-9_]+)\s*\(", ui_text, re.M))
selector_re = re.compile(r"-only-testing:AIPedometerUITests/AIPedometerUITests/(test[A-Za-z0-9_]+)")

def strip_comment(line: str) -> str:
    in_single = False
    in_double = False
    for idx, ch in enumerate(line):
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            return line[:idx]
    return line

# Parse executable `tests:` entries under jobs.ios.strategy.matrix.include, ignoring comments.
entries = []
in_ios = False
in_include = False
include_indent = None
current = None
collecting_tests = False
tests_indent = None

for raw in ci_lines:
    clean = strip_comment(raw)
    if not clean.strip():
        continue
    indent = len(clean) - len(clean.lstrip(" "))
    stripped = clean.strip()

    if indent == 2 and stripped == "ios:":
        in_ios = True
        in_include = False
        current = None
        collecting_tests = False
        continue
    if in_ios and indent <= 2 and stripped.endswith(":") and stripped != "ios:":
        in_ios = False
        in_include = False
        collecting_tests = False
        continue
    if not in_ios:
        continue

    if stripped == "include:":
        in_include = True
        include_indent = indent
        continue
    if not in_include:
        continue
    if indent <= include_indent:
        in_include = False
        collecting_tests = False
        continue

    if collecting_tests:
        if indent > tests_indent:
            current["tests"] += " " + stripped
            continue
        collecting_tests = False

    if stripped.startswith("- "):
        current = {"artifact": "", "tests": ""}
        entries.append(current)
        rest = stripped[2:].strip()
        if rest.startswith("artifact:"):
            current["artifact"] = rest.split(":", 1)[1].strip()
        elif rest.startswith("tests:"):
            val = rest.split(":", 1)[1].strip()
            if val in (">-", ">", "|", "|-"):
                collecting_tests = True
                tests_indent = indent + 2
            else:
                current["tests"] = val
        continue

    if current is not None:
        if stripped.startswith("artifact:"):
            current["artifact"] = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("tests:"):
            val = stripped.split(":", 1)[1].strip()
            if val in (">-", ">", "|", "|-"):
                collecting_tests = True
                tests_indent = indent
            else:
                current["tests"] = val

selected_list = []
for entry in entries:
    if entry["artifact"] == "ipad-sidebar":
        continue
    selected_list.extend(selector_re.findall(entry["tests"]))

selected = set(selected_list)
if not defined:
    sys.exit("No UI test methods found in AIPedometerUITests.swift")
if not entries:
    sys.exit("No jobs.ios.strategy.matrix.include entries found in ci.yml")
if len(selected_list) != len(selected):
    dupes = sorted({t for t in selected_list if selected_list.count(t) > 1})
    sys.exit(f"Duplicate UI test selector across iPhone shards: {dupes}")
missing = sorted(defined - selected)
extra = sorted(selected - defined)
if missing or extra:
    sys.exit(f"CI UI shard mismatch — missing={missing}, extra={extra}")
print(f"OK: {len(selected)} UI test methods covered cleanly across iPhone CI shards.")
PY
}

check_coverage "${ci_file}" "${ui_file}"

# Negative control 1: dropping one selector must fail.
tmp_ci="$(mktemp)"
tmp_commented="$(mktemp)"
trap 'rm -f "${tmp_ci}" "${tmp_commented}"' EXIT
sed '/testRecoveredWorkoutCanBeDiscarded/d' "${ci_file}" > "${tmp_ci}"
if check_coverage "${tmp_ci}" "${ui_file}" >/dev/null 2>&1; then
  echo "FAIL: negative control did not detect missing UI test selector" >&2
  exit 1
fi

# Negative control 2: commenting out a selector must fail.
sed 's|^\([[:space:]]*\)\(-only-testing:AIPedometerUITests/AIPedometerUITests/testTabs\)$|\1# \2|' "${ci_file}" > "${tmp_commented}"
if check_coverage "${tmp_commented}" "${ui_file}" >/dev/null 2>&1; then
  echo "FAIL: negative control did not detect commented-out UI test selector" >&2
  exit 1
fi
echo "verify-ci-ui-shards.sh tests passed."
