#!/usr/bin/env bash
# 隔离打桩测试公共夹具：仅用于本地/CI 测试，不进入交付产物。

TEST_PASS=0
TEST_FAIL=0
TEST_TMP=""

setup_test_env() {
  TEST_TMP="$(mktemp -d)"
  MOCK_BIN="${TEST_TMP}/bin"
  mkdir -p "${MOCK_BIN}"
  export ORIG_PATH="${PATH}"
  export PATH="${MOCK_BIN}:${PATH}"
  trap teardown_test_env EXIT
}

teardown_test_env() {
  local rc=$?
  if [[ -n "${ORIG_PATH:-}" ]]; then
    export PATH="${ORIG_PATH}"
  fi
  if [[ -n "${TEST_TMP:-}" && -d "${TEST_TMP}" ]]; then
    rm -rf -- "${TEST_TMP}" || true
  fi
  TEST_TMP=""
  return "${rc}"
}

# 将入口脚本去掉末尾 main "$@" 后加载进当前 bash 进程，供单元测试调用内部函数
load_script_functions() {
  local script_path="$1"
  local patched
  patched="${TEST_TMP}/$(basename "${script_path}").lib.sh"
  sed '/^main "\$@"$/d' "${script_path}" > "${patched}"
  # shellcheck disable=SC1090
  source "${patched}"
  # 覆盖临时目录与日志函数，避免测试污染宿主机或提前 exit
  TMPD="${TEST_TMP}/tmpd"
  mkdir -p "${TMPD}"
  # shellcheck disable=SC2034
  BK_ROOT="${TEST_TMP}/backups"
}

make_mock_bin() {
  local name="$1"
  local body="$2"
  local target="${MOCK_BIN}/${name}"
  printf '#!/usr/bin/env bash\n%s\n' "${body}" > "${target}"
  chmod +x "${target}"
}

assert_eq() {
  local got="$1" want="$2" msg="$3"
  if [[ "${got}" == "${want}" ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s\n  got : [%s]\n  want: [%s]\n' "${msg}" "${got}" "${want}" >&2
  fi
}

assert_rc() {
  local expected_rc="$1"
  shift
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  if (( rc == expected_rc )); then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s\n  got rc : %d\n  want rc: %d\n' "$*" "${rc}" "${expected_rc}" >&2
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "${haystack}" == *"${needle}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s (缺少 [%s])\n' "${msg}" "${needle}" >&2
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "${haystack}" != *"${needle}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s (不应包含 [%s])\n' "${msg}" "${needle}" >&2
  fi
}

assert_contains_all() {
  local haystack="$1" label="$2" needle; shift 2
  for needle in "$@"; do
    assert_contains "${haystack}" "${needle}" "${label} 缺少 ${needle}"
  done
}

assert_true() {
  local msg="$1"; shift
  if "$@"; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s\n' "${msg}" >&2
  fi
}

assert_backup_has() {
  local root="$1" name="$2" pat="${3:-}" msg="$4" f
  f="$(find "${root}" -type f -name "${name}" | head -n 1 || true)"
  if [[ -n "${f}" ]] && { [[ -z "${pat}" ]] || grep -qxF "${pat}" "${f}"; }; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s\n' "${msg}" >&2
  fi
}

# shellcheck disable=SC2034
CAP_OUT=""
# shellcheck disable=SC2034
CAP_RC=0
# shellcheck disable=SC2034
run_cap() { CAP_RC=0; "$@" >"${TEST_TMP}/.cap_out" 2>&1 || CAP_RC=$?; CAP_OUT="$(<"${TEST_TMP}/.cap_out")"; }

install_net_spy() {
  local cmd
  NET_LOG="${TEST_TMP}/net_calls.log"
  : > "${NET_LOG}"
  export NET_LOG
  for cmd in curl wget ping ping6 dig nslookup nc; do
    make_mock_bin "${cmd}" "echo \"${cmd} \$*\" >> \"\${NET_LOG}\"; exit 1"
  done
}

assert_no_net_calls() {
  if [[ ! -s "${NET_LOG}" ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s，实际调用：\n%s\n' "${1:-不应触发网络命令}" "$(cat "${NET_LOG}")" >&2
  fi
}

make_narrow_bin() {
  local dir="$1" t tp; shift
  mkdir -p "${dir}"
  for t in "$@"; do
    tp="$(command -v "${t}" 2>/dev/null || true)"
    [[ -n "${tp}" ]] && { printf '#!/bin/sh\nexec "%s" "$@"\n' "${tp}" > "${dir}/${t}"; chmod +x "${dir}/${t}"; }
  done
}

finish_test_file() {
  local name="$1"
  teardown_test_env
  printf '[%s] pass=%d fail=%d\n' "${name}" "${TEST_PASS}" "${TEST_FAIL}"
  (( TEST_FAIL == 0 ))
}
