#!/usr/bin/env bash
set -euo pipefail

readonly AIPEDOMETER_XCODEGEN_VERSION="2.49.1"
readonly AIPEDOMETER_AST_GREP_VERSION="0.51.4"
readonly AIPEDOMETER_RIPGREP_VERSION="16.0.0"
readonly AIPEDOMETER_ACTIONLINT_VERSION="1.7.12"
readonly AIPEDOMETER_SHELLCHECK_VERSION="0.12.0"

aipedometer_ci_tool_asset() {
  local tool="$1"
  local arch="$2"

  case "${arch}" in
    arm64 | x86_64) ;;
    *)
      echo "ERRO: arquitetura macOS nao suportada: ${arch}" >&2
      return 1
      ;;
  esac

  case "${tool}:${arch}" in
    xcodegen:arm64 | xcodegen:x86_64)
      printf '%s\n' "https://github.com/yonaskolb/XcodeGen/releases/download/${AIPEDOMETER_XCODEGEN_VERSION}/xcodegen.zip|85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b|zip|xcodegen/bin/xcodegen"
      ;;
    ast-grep:arm64)
      printf '%s\n' "https://github.com/ast-grep/ast-grep/releases/download/${AIPEDOMETER_AST_GREP_VERSION}/app-aarch64-apple-darwin.zip|84f40ecf1732d4c3adf62a1a5e4b4d02f825f05cf82acdfcd71a85e7100fea2c|zip|ast-grep"
      ;;
    ast-grep:x86_64)
      printf '%s\n' "https://github.com/ast-grep/ast-grep/releases/download/${AIPEDOMETER_AST_GREP_VERSION}/app-x86_64-apple-darwin.zip|ac58607739258f84bcfa3ca1dac5cfff91f264135a9ade70893f4d2bae826ff3|zip|ast-grep"
      ;;
    ripgrep:arm64)
      printf '%s\n' "https://github.com/BurntSushi/ripgrep/releases/download/${AIPEDOMETER_RIPGREP_VERSION}/ripgrep-${AIPEDOMETER_RIPGREP_VERSION}-aarch64-apple-darwin.tar.gz|5a145656d5067144001bfce6648767fd3254599aa736f1ffdb7fb907760b8ca1|tar.gz|ripgrep-${AIPEDOMETER_RIPGREP_VERSION}-aarch64-apple-darwin/rg"
      ;;
    ripgrep:x86_64)
      printf '%s\n' "https://github.com/BurntSushi/ripgrep/releases/download/${AIPEDOMETER_RIPGREP_VERSION}/ripgrep-${AIPEDOMETER_RIPGREP_VERSION}-x86_64-apple-darwin.tar.gz|aa9183b0e0bfac03c5818895ad18b75001c402d230063898abfe5a58cd413caa|tar.gz|ripgrep-${AIPEDOMETER_RIPGREP_VERSION}-x86_64-apple-darwin/rg"
      ;;
    actionlint:arm64)
      printf '%s\n' "https://github.com/rhysd/actionlint/releases/download/v${AIPEDOMETER_ACTIONLINT_VERSION}/actionlint_${AIPEDOMETER_ACTIONLINT_VERSION}_darwin_arm64.tar.gz|aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f|tar.gz|actionlint"
      ;;
    actionlint:x86_64)
      printf '%s\n' "https://github.com/rhysd/actionlint/releases/download/v${AIPEDOMETER_ACTIONLINT_VERSION}/actionlint_${AIPEDOMETER_ACTIONLINT_VERSION}_darwin_amd64.tar.gz|5b44c3bc2255115c9b69e30efc0fecdf498fdb63c5d58e17084fd5f16324c644|tar.gz|actionlint"
      ;;
    shellcheck:arm64)
      printf '%s\n' "https://github.com/koalaman/shellcheck/releases/download/v${AIPEDOMETER_SHELLCHECK_VERSION}/shellcheck-v${AIPEDOMETER_SHELLCHECK_VERSION}.darwin.aarch64.tar.gz|c014f7e5f766d68c9ce6f2cd322f8c2b7e531dc7ad7f008b30ec76b6d606a307|tar.gz|shellcheck-v${AIPEDOMETER_SHELLCHECK_VERSION}/shellcheck"
      ;;
    shellcheck:x86_64)
      printf '%s\n' "https://github.com/koalaman/shellcheck/releases/download/v${AIPEDOMETER_SHELLCHECK_VERSION}/shellcheck-v${AIPEDOMETER_SHELLCHECK_VERSION}.darwin.x86_64.tar.gz|5d7d970bb3b1f4bbc085bb832931732628969873df9e13678cd0204ab540fc65|tar.gz|shellcheck-v${AIPEDOMETER_SHELLCHECK_VERSION}/shellcheck"
      ;;
    *)
      echo "ERRO: ferramenta de CI nao suportada: ${tool}" >&2
      return 1
      ;;
  esac
}

aipedometer_verify_sha256() {
  local file="$1"
  local expected_sha="$2"

  if ! printf '%s  %s\n' "${expected_sha}" "${file}" | shasum -a 256 -c -; then
    echo "ERRO: checksum SHA-256 invalido para ${file}" >&2
    return 1
  fi
}

aipedometer_assert_tool_version() {
  local tool="$1"
  local binary="$2"
  local output
  local expected

  case "${tool}" in
    xcodegen)
      expected="Version: ${AIPEDOMETER_XCODEGEN_VERSION}"
      ;;
    ast-grep)
      expected="ast-grep ${AIPEDOMETER_AST_GREP_VERSION}"
      ;;
    ripgrep)
      expected="ripgrep ${AIPEDOMETER_RIPGREP_VERSION}"
      ;;
    actionlint)
      expected="${AIPEDOMETER_ACTIONLINT_VERSION}"
      ;;
    shellcheck)
      expected="version: ${AIPEDOMETER_SHELLCHECK_VERSION}"
      ;;
    *)
      echo "ERRO: ferramenta de CI nao suportada: ${tool}" >&2
      return 1
      ;;
  esac

  output="$("${binary}" --version 2>&1)" || {
    echo "ERRO: falha ao executar ${binary} --version" >&2
    return 1
  }
  if [[ "${tool}" == "shellcheck" ]]; then
    if [[ "${output}" == *"${expected}"* ]]; then
      return 0
    fi
    echo "ERRO: versao inesperada para ${tool}: esperado '${expected}'" >&2
    return 1
  fi

  output="${output%%$'\n'*}"

  if [[ "${tool}" == "ripgrep" && "${output}" =~ ^"${expected}"[[:space:]]\(rev[[:space:]][0-9a-f]+\)$ ]]; then
    return 0
  fi
  if [[ "${output}" != "${expected}" ]]; then
    echo "ERRO: versao inesperada para ${tool}: esperado '${expected}', recebido '${output}'" >&2
    return 1
  fi
}

aipedometer_require_command() {
  local command_name="$1"
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "ERRO: comando obrigatorio ausente: ${command_name}" >&2
    return 1
  fi
}

aipedometer_install_ci_tools() {
  if [[ $# -eq 0 ]]; then
    echo "Uso: $0 <xcodegen|ast-grep|ripgrep|actionlint|shellcheck> [...]" >&2
    return 2
  fi
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERRO: instalacao de ferramentas suportada apenas no macOS" >&2
    return 1
  fi

  local required_command
  for required_command in curl mktemp shasum tar uname unzip; do
    aipedometer_require_command "${required_command}"
  done

  local arch
  arch="$(uname -m)"
  case "${arch}" in
    arm64 | x86_64) ;;
    *)
      echo "ERRO: arquitetura macOS nao suportada: ${arch}" >&2
      return 1
      ;;
  esac

  local temp_parent="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
  local install_root
  if [[ -n "${AIPEDOMETER_CI_TOOLS_DIR:-}" ]]; then
    install_root="${AIPEDOMETER_CI_TOOLS_DIR%/}"
    mkdir -p "${install_root}"
  else
    install_root="$(mktemp -d "${temp_parent%/}/aipedometer-ci-tools.XXXXXX")"
  fi
  local bin_dir="${install_root}/bin"
  mkdir -p "${bin_dir}"

  local tool
  for tool in "$@"; do
    local asset_record
    local url
    local expected_sha
    local archive_type
    local member
    local archive
    local extract_dir
    local destination_name

    asset_record="$(aipedometer_ci_tool_asset "${tool}" "${arch}")"
    IFS='|' read -r url expected_sha archive_type member <<<"${asset_record}"
    archive="${install_root}/${url##*/}"
    extract_dir="${install_root}/extract-${tool}"
    mkdir -p "${extract_dir}"

    curl \
      --proto '=https' \
      --proto-redir '=https' \
      --tlsv1.2 \
      --fail \
      --location \
      --silent \
      --show-error \
      --output "${archive}" \
      "${url}"
    aipedometer_verify_sha256 "${archive}" "${expected_sha}"

    case "${archive_type}" in
      zip)
        unzip -q "${archive}" -d "${extract_dir}"
        ;;
      tar.gz)
        tar -xzf "${archive}" -C "${extract_dir}"
        ;;
      *)
        echo "ERRO: formato de arquivo nao suportado: ${archive_type}" >&2
        return 1
        ;;
    esac

    if [[ ! -f "${extract_dir}/${member}" ]]; then
      echo "ERRO: executavel esperado ausente no arquivo: ${member}" >&2
      return 1
    fi

    case "${tool}" in
      xcodegen)
        destination_name="xcodegen"
        if [[ ! -d "${extract_dir}/xcodegen/share" ]]; then
          echo "ERRO: recursos esperados do XcodeGen estao ausentes" >&2
          return 1
        fi
        mkdir -p "${install_root}/share"
        cp -R "${extract_dir}/xcodegen/share/." "${install_root}/share/"
        ;;
      ast-grep)
        destination_name="ast-grep"
        ;;
      ripgrep)
        destination_name="rg"
        ;;
      actionlint)
        destination_name="actionlint"
        ;;
      shellcheck)
        destination_name="shellcheck"
        ;;
    esac

    cp "${extract_dir}/${member}" "${bin_dir}/${destination_name}"
    chmod 0755 "${bin_dir}/${destination_name}"
    aipedometer_assert_tool_version "${tool}" "${bin_dir}/${destination_name}"
  done

  if [[ -n "${GITHUB_PATH:-}" ]]; then
    printf '%s\n' "${bin_dir}" >>"${GITHUB_PATH}"
  fi
  printf 'CI_TOOLS_BIN=%s\n' "${bin_dir}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  aipedometer_install_ci_tools "$@"
fi
