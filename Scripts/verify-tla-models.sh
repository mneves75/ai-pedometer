#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TLA_DIR="${ROOT_DIR}/formal/tla"
CONFORM_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --conform-dir)
      CONFORM_DIR="${2:-}"
      shift 2
      ;;
    *)
      echo "Uso: $0 [--conform-dir DIR]" >&2
      exit 2
      ;;
  esac
done

if ! command -v everystate >/dev/null 2>&1; then
  echo "ERRO: everystate ausente no PATH." >&2
  exit 1
fi

if [[ ! -d "${TLA_DIR}" ]]; then
  echo "ERRO: diretorio TLA+ ausente: ${TLA_DIR}" >&2
  exit 1
fi

TMP_LOG="$(mktemp -t aip-everystate)"
mutant_cfg="${TMP_LOG}.cfg"
trap 'rm -f "${TMP_LOG}" "${mutant_cfg}"' EXIT

checked=0
mutants=0

for spec in "${TLA_DIR}"/*.tla; do
  base="${spec%.tla}"
  name="$(basename "${base}")"
  cfg="${base}.cfg"

  if [[ ! -f "${cfg}" ]]; then
    echo "ERRO: configuracao ausente para ${name}: ${cfg}" >&2
    exit 1
  fi

  if everystate -config "${cfg}" "${spec}" >"${TMP_LOG}" 2>&1; then
    echo "OK    ${name} (${cfg##*/})"
    checked=$((checked + 1))
  else
    status=$?
    echo "FAIL  ${name} (exit ${status}):" >&2
    cat "${TMP_LOG}" >&2
    exit 1
  fi

  # Disable one guard at a time. A faster counterexample can otherwise hide a broken check.
  previous_mutants=${mutants}
  while IFS= read -r line; do
    [[ "${line}" == *"="* ]] || continue
    read -r guard operator value comment invariant <<<"${line}"
    if [[ ! "${guard}" =~ ^[A-Z_]+$ || "${operator}" != "=" || "${value}" != TRUE || "${comment}" != '\*' || -z "${invariant}" ]]; then
      echo "FAIL  ${name}: expected GUARD = TRUE \* InvariantName" >&2
      exit 1
    fi
    sed -E "s/^([[:space:]]*${guard}[[:space:]]*=[[:space:]]*)TRUE/\\1FALSE/" "${cfg}" >"${mutant_cfg}"
    mutant_status=0
    everystate -config "${mutant_cfg}" "${spec}" >"${TMP_LOG}" 2>&1 || mutant_status=$?
    if [[ "${mutant_status}" -ne 12 ]] || ! grep -Fq "Error: Invariant ${invariant} is violated." "${TMP_LOG}"; then
      echo "FAIL  ${name} ${guard}: expected ${invariant} (exit 12), got exit ${mutant_status}" >&2
      cat "${TMP_LOG}" >&2
      exit 1
    fi
    echo "OK    ${name} ${guard}=FALSE violates ${invariant}"
    mutants=$((mutants + 1))
  done <<<"$(<"${cfg}")"
  if [[ "${previous_mutants}" -eq "${mutants}" ]]; then
    echo "FAIL  ${name}: missing negative control" >&2
    exit 1
  fi
done

echo "TLA+ formal verification passed: ${checked} specs OK, ${mutants} negative-control mutants rejected."

if [[ -n "${CONFORM_DIR}" ]]; then
  conform_count=0
  for trace in "${CONFORM_DIR}"/*.jsonl; do
    [[ -f "${trace}" ]] || continue
    name="$(basename "${trace}" .jsonl)"
    spec="${TLA_DIR}/${name}.tla"
    cfg="${TLA_DIR}/${name}.cfg"
    if [[ ! -f "${spec}" ]] || [[ ! -f "${cfg}" ]]; then
      echo "ERRO: spec/cfg ausente para trace ${name}" >&2
      exit 1
    fi
    if everystate conform -config "${cfg}" -trace "${trace}" "${spec}" >"${TMP_LOG}" 2>&1; then
      echo "CONFORM OK  ${name} ($(wc -l < "${trace}" | tr -d ' ') steps)"
      conform_count=$((conform_count + 1))
    else
      echo "CONFORM FAIL  ${name}:" >&2
      cat "${TMP_LOG}" >&2
      exit 1
    fi
  done
  if [[ "${conform_count}" -eq 0 ]]; then
    echo "ERRO: nenhuma trace .jsonl encontrada em ${CONFORM_DIR}" >&2
    exit 1
  fi
fi
