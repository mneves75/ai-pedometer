#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [[ "$(git config --get core.hooksPath 2>/dev/null || true)" != ".githooks" ]]; then
  git config core.hooksPath .githooks
  echo "Configured git core.hooksPath=.githooks"
fi

if [[ ! -f Config/Local.xcconfig ]]; then
  MAIN_COMMON_DIR="$(cd "$(git rev-parse --git-common-dir)" && pwd)"
  MAIN_ROOT="$(dirname "${MAIN_COMMON_DIR}")"
  if [[ -f "${MAIN_ROOT}/Config/Local.xcconfig" ]]; then
    cp "${MAIN_ROOT}/Config/Local.xcconfig" Config/Local.xcconfig
    echo "Copied Config/Local.xcconfig from primary checkout"
  elif [[ -f Config/Local.xcconfig.example ]]; then
    echo "WARN: Config/Local.xcconfig missing; copy Config/Local.xcconfig.example for signed builds." >&2
  fi
fi

if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate
else
  echo "ERRO: xcodegen ausente." >&2
  exit 1
fi

bash Scripts/preflight.sh
