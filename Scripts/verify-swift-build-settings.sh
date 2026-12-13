#!/usr/bin/env bash
set -uo pipefail

# Fails when project.yml declares a SWIFT_* build setting that the selected Xcode does not define.
#
# Why this exists: project.yml once declared 20 SWIFT_UPCOMING_FEATURE_* settings, of which 16 were
# names Xcode has never defined (SWIFT_UPCOMING_FEATURE_SWIFT_6 instead of ..._6_0,
# ..._ISOLATED_DEFAULT_ARGUMENTS instead of ..._VALUES, and so on). Xcode ignores an unknown setting
# silently, so the file claimed twenty safety features while exactly one reached the compiler. It
# survived several audits because nothing executed it — a configuration no gate exercises drifts to
# fiction. This turns that into a check.
#
# Scope is deliberately narrow. Only the SWIFT_* family is validated, because those are declared in
# one authoritative place (Swift.xcspec). Settings from the Core/Clang specs are not checked here;
# widening this without an equally authoritative source would produce false positives, which is
# worse than no gate.
#
# Usage: bash Scripts/verify-swift-build-settings.sh [path/to/project.yml]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_FILE="${1:-${ROOT_DIR}/project.yml}"

if [[ ! -f "${PROJECT_FILE}" ]]; then
  echo "ERRO: arquivo de projeto nao encontrado: ${PROJECT_FILE}" >&2
  exit 1
fi

# Validate against the toolchain the build scripts would actually use, including an
# AIPEDOMETER_XCODE_DEVELOPER_DIR pin, not whatever xcode-select happens to point at.
# shellcheck source=Scripts/lib/xcode-toolchain.sh
# shellcheck disable=SC1091
source "${ROOT_DIR}/Scripts/lib/xcode-toolchain.sh"
if ! aipedometer_select_xcode >/dev/null; then
  echo "ERRO: nenhum Xcode suportado selecionado; nao da para validar." >&2
  exit 1
fi
developer_dir="${DEVELOPER_DIR:?}"

# The specs move between Xcode releases. Search all copies in the selected bundle,
# including hidden and ignored paths. Only Name definitions count, never references.
if ! known="$(rg --no-config --hidden --no-ignore --no-filename -o \
  -g 'Swift.xcspec' -g 'CoreBuildSystem.xcspec' \
  --replace '$1' '^\s*Name\s*=\s*"?(SWIFT_[A-Z0-9_]+)"?\s*;' \
  "${developer_dir}/.." | sort -u)" || [[ -z "${known}" ]]; then
  echo "ERRO: falha ao extrair as definicoes SWIFT_* dos arquivos .xcspec de ${developer_dir}." >&2
  exit 1
fi

# Only the keys project.yml actually sets (a "KEY: value" line), never words inside comments.
declared="$(rg -o '^\s*(SWIFT_[A-Z0-9_]+)\s*:' --replace '$1' "${PROJECT_FILE}" 2>/dev/null | sort -u)"

unknown=()
while IFS= read -r setting; do
  [[ -n "${setting}" ]] || continue
  # Consume the full list: grep -q exits early and can SIGPIPE printf under
  # pipefail, falsely rejecting a defined setting when the list fills the pipe.
  if ! printf '%s\n' "${known}" | grep -x "${setting}" >/dev/null; then
    unknown+=("${setting}")
  fi
done <<<"${declared}"

if [[ "${#unknown[@]}" -gt 0 ]]; then
  echo "ERRO: ${PROJECT_FILE} declara SWIFT_* que este Xcode nao define (serao ignorados silenciosamente):" >&2
  for setting in "${unknown[@]}"; do
    echo "  - ${setting}" >&2
  done
  echo "      Confira o nome em Swift.xcspec antes de reintroduzir." >&2
  exit 1
fi

count="$(printf '%s\n' "${declared}" | grep -c . || true)"
echo "OK: ${count} configuracao(oes) SWIFT_* em $(basename "${PROJECT_FILE}") existem neste Xcode."
