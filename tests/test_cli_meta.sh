#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env

EXPECTED_VER="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "${REPO_ROOT}/00-tui.sh")"
if [[ ! "${EXPECTED_VER}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 00-tui.sh APP_VERSION 非法: [%s]\n' "${EXPECTED_VER}" >&2
fi

for entry in 00-tui.sh comfyui-tui.sh tunnel-tui.sh; do
  script_file="${REPO_ROOT}/${entry}"

  ver_out="$("${BASH}" "${script_file}" --version < /dev/null 2>&1)"
  rc=$?
  assert_eq "${rc}" "0" "${entry} --version 在无 TTY 非特权环境退出码为 0"
  assert_eq "${ver_out}" "${entry} v${EXPECTED_VER}" "${entry} --version 输出精确版本号"

  short_ver_out="$("${BASH}" "${script_file}" -v < /dev/null 2>&1)"
  rc=$?
  assert_eq "${rc}" "0" "${entry} -v 退出码为 0"
  assert_eq "${short_ver_out}" "${entry} v${EXPECTED_VER}" "${entry} -v 输出精确版本号"

  help_out="$("${BASH}" "${script_file}" --help < /dev/null 2>&1)"
  rc=$?
  assert_eq "${rc}" "0" "${entry} --help 在无 TTY 非特权环境退出码为 0"
  if [[ "${help_out}" == *"${entry} v${EXPECTED_VER}"* && "${help_out}" == *"--version"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s --help 输出缺少版本或用法说明\n' "${entry}" >&2
  fi

  assert_rc 0 "${BASH}" "${script_file}" -h < /dev/null
  assert_rc 2 "${BASH}" "${script_file}" --unsupported-flag < /dev/null
done

finish_test_file "test_cli_meta"
