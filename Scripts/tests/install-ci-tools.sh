#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

INSTALLER="${ROOT_DIR}/Scripts/install-ci-tools.sh"
if [[ ! -f "${INSTALLER}" ]]; then
  echo "Missing CI tool installer: ${INSTALLER}" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "${INSTALLER}"

assert_asset() {
  local tool="$1"
  local arch="$2"
  local expected="$3"
  local actual
  actual="$(aipedometer_ci_tool_asset "${tool}" "${arch}")"
  if [[ "${actual}" != "${expected}" ]]; then
    echo "Unexpected asset for ${tool}/${arch}." >&2
    echo "expected: ${expected}" >&2
    echo "actual:   ${actual}" >&2
    exit 1
  fi
}

assert_asset \
  xcodegen \
  arm64 \
  "https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip|85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b|zip|xcodegen/bin/xcodegen"
assert_asset \
  ast-grep \
  arm64 \
  "https://github.com/ast-grep/ast-grep/releases/download/0.51.4/app-aarch64-apple-darwin.zip|84f40ecf1732d4c3adf62a1a5e4b4d02f825f05cf82acdfcd71a85e7100fea2c|zip|ast-grep"
assert_asset \
  ast-grep \
  x86_64 \
  "https://github.com/ast-grep/ast-grep/releases/download/0.51.4/app-x86_64-apple-darwin.zip|ac58607739258f84bcfa3ca1dac5cfff91f264135a9ade70893f4d2bae826ff3|zip|ast-grep"
assert_asset \
  ripgrep \
  arm64 \
  "https://github.com/BurntSushi/ripgrep/releases/download/16.0.0/ripgrep-16.0.0-aarch64-apple-darwin.tar.gz|5a145656d5067144001bfce6648767fd3254599aa736f1ffdb7fb907760b8ca1|tar.gz|ripgrep-16.0.0-aarch64-apple-darwin/rg"
assert_asset \
  ripgrep \
  x86_64 \
  "https://github.com/BurntSushi/ripgrep/releases/download/16.0.0/ripgrep-16.0.0-x86_64-apple-darwin.tar.gz|aa9183b0e0bfac03c5818895ad18b75001c402d230063898abfe5a58cd413caa|tar.gz|ripgrep-16.0.0-x86_64-apple-darwin/rg"
assert_asset \
  actionlint \
  arm64 \
  "https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_darwin_arm64.tar.gz|aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f|tar.gz|actionlint"
assert_asset \
  actionlint \
  x86_64 \
  "https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_darwin_amd64.tar.gz|5b44c3bc2255115c9b69e30efc0fecdf498fdb63c5d58e17084fd5f16324c644|tar.gz|actionlint"
assert_asset \
  shellcheck \
  arm64 \
  "https://github.com/koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.darwin.aarch64.tar.gz|c014f7e5f766d68c9ce6f2cd322f8c2b7e531dc7ad7f008b30ec76b6d606a307|tar.gz|shellcheck-v0.12.0/shellcheck"
assert_asset \
  shellcheck \
  x86_64 \
  "https://github.com/koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.darwin.x86_64.tar.gz|5d7d970bb3b1f4bbc085bb832931732628969873df9e13678cd0204ab540fc65|tar.gz|shellcheck-v0.12.0/shellcheck"

UNSUPPORTED_LOG="${TMP_DIR}/unsupported.log"
if aipedometer_ci_tool_asset ast-grep powerpc >"${UNSUPPORTED_LOG}" 2>&1; then
  echo "Expected unsupported CI architecture to fail closed." >&2
  exit 1
fi
grep -Fqx "ERRO: arquitetura macOS nao suportada: powerpc" "${UNSUPPORTED_LOG}"

PAYLOAD="${TMP_DIR}/payload"
printf '%s' 'verified payload' >"${PAYLOAD}"
PAYLOAD_SHA="$(shasum -a 256 "${PAYLOAD}" | awk '{print $1}')"
aipedometer_verify_sha256 "${PAYLOAD}" "${PAYLOAD_SHA}"
if aipedometer_verify_sha256 "${PAYLOAD}" "0000000000000000000000000000000000000000000000000000000000000000" >/dev/null 2>&1; then
  echo "Expected checksum mismatch to fail closed." >&2
  exit 1
fi

FAKE_BIN="${TMP_DIR}/bin"
mkdir -p "${FAKE_BIN}"
cat >"${FAKE_BIN}/xcodegen" <<'EOF'
#!/usr/bin/env bash
echo "Version: 2.49.1"
EOF
cat >"${FAKE_BIN}/ast-grep" <<'EOF'
#!/usr/bin/env bash
echo "ast-grep 0.51.4"
EOF
cat >"${FAKE_BIN}/rg" <<'EOF'
#!/usr/bin/env bash
echo "ripgrep 16.0.0 (rev 669cb4c755)"
EOF
cat >"${FAKE_BIN}/actionlint" <<'EOF'
#!/usr/bin/env bash
echo "1.7.12"
EOF
cat >"${FAKE_BIN}/shellcheck" <<'EOF'
#!/usr/bin/env bash
printf 'ShellCheck - shell script analysis tool\nversion: 0.12.0\n'
EOF
chmod +x "${FAKE_BIN}/xcodegen" "${FAKE_BIN}/ast-grep" "${FAKE_BIN}/rg" \
  "${FAKE_BIN}/actionlint" "${FAKE_BIN}/shellcheck"

aipedometer_assert_tool_version xcodegen "${FAKE_BIN}/xcodegen"
aipedometer_assert_tool_version ast-grep "${FAKE_BIN}/ast-grep"
aipedometer_assert_tool_version ripgrep "${FAKE_BIN}/rg"
aipedometer_assert_tool_version actionlint "${FAKE_BIN}/actionlint"
aipedometer_assert_tool_version shellcheck "${FAKE_BIN}/shellcheck"

cat >"${FAKE_BIN}/rg" <<'EOF'
#!/usr/bin/env bash
echo "ripgrep 15.2.0 (rev 123abcd)"
EOF
if aipedometer_assert_tool_version ripgrep "${FAKE_BIN}/rg" >/dev/null 2>&1; then
  echo "Expected the previous ripgrep release with a revision to fail." >&2
  exit 1
fi

cat >"${FAKE_BIN}/ast-grep" <<'EOF'
#!/usr/bin/env bash
echo "ast-grep 0.44.0"
EOF
chmod +x "${FAKE_BIN}/ast-grep"
if aipedometer_assert_tool_version ast-grep "${FAKE_BIN}/ast-grep" >/dev/null 2>&1; then
  echo "Expected version mismatch to fail closed." >&2
  exit 1
fi

echo "install-ci-tools.sh tests passed."
