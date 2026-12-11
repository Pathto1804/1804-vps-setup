#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
declare -a tests=()
for t in "${ROOT}"/tests/test_*.sh; do
  [[ -f "${t}" ]] || continue
  tests+=("${t}")
done

if (( ${#tests[@]} == 0 )); then
  printf '=== 未找到测试文件 ===\n'
  exit 0
fi

if [[ "${TEST_SERIAL:-0}" == "1" ]]; then
  for t in "${tests[@]}"; do
    if ! bash "${t}"; then
      fail=$((fail + 1))
    fi
  done
else
  RUN_TMP="$(mktemp -d)"
  trap 'rm -rf -- "${RUN_TMP}"' EXIT
  declare -a pids=() logs=()
  for i in "${!tests[@]}"; do
    log_file="${RUN_TMP}/test_${i}.log"
    logs+=("${log_file}")
    bash "${tests[$i]}" >"${log_file}" 2>&1 &
    pids+=("$!")
  done
  for i in "${!pids[@]}"; do
    rc=0
    wait "${pids[$i]}" || rc=$?
    cat "${logs[$i]}"
    if (( rc != 0 )); then
      fail=$((fail + 1))
    fi
  done
fi

if (( fail > 0 )); then
  printf '=== 测试失败：%d 个套件未通过 ===\n' "${fail}" >&2
  exit 1
fi
printf '=== 全部打桩测试通过 ===\n'
