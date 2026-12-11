#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/comfyui-tui.sh"

# 1. fw_has_port 精确匹配测试：区分 DENY / 18188 / ALLOW / inactive
# shellcheck disable=SC2034
PORT=8188

make_mock_bin ufw '[[ "${1:-}" == "status" ]] && printf "Status: active\n\nTo Action From\n--\n18188/tcp ALLOW Anywhere\n8188/tcp DENY Anywhere\n"'
assert_rc 1 fw_has_port

make_mock_bin ufw '[[ "${1:-}" == "status" ]] && printf "Status: active\n\nTo Action From\n--\n8188/tcp ALLOW Anywhere\n"'
assert_rc 0 fw_has_port

make_mock_bin ufw 'case "${1:-}" in status) echo "Status: inactive";; show) echo "ufw allow 8188/tcp";; esac'
assert_rc 0 fw_has_port

# 2. driver_apt_install_pkg 拒绝低于 580 的旧候选驱动
make_mock_bin apt-cache 'printf "nvidia-open:\n  Installed: (none)\n  Candidate: 535.183.01-0ubuntu0.20.04.1\n"'
assert_rc 1 driver_apt_install_pkg nvidia-open

# 3. install_base_packages 在缺包时先执行 apt-get update 再 install
APT_LOG="${TEST_TMP}/apt.log"
: > "${APT_LOG}"
export APT_LOG
make_mock_bin dpkg-query 'echo "dpkg-query: no packages found" >&2; exit 1'
make_mock_bin apt-get 'echo "apt-get $*" >> "${APT_LOG}"; exit 0'
assert_rc 0 install_base_packages <<< "y"
first_apt="$(head -n 1 "${APT_LOG}")"
second_apt="$(sed -n '2p' "${APT_LOG}")"
assert_eq "${first_apt}" "apt-get -o DPkg::Lock::Timeout=60 update" "装包前必须先刷新 apt 索引"
assert_true "第二步应执行 apt-get install -y" test "${second_apt#apt-get -o DPkg::Lock::Timeout=60 install -y }" != "${second_apt}"

# 4. CUDA_TOOLKIT .bashrc 写入：LD_LIBRARY_PATH 未定义时不应产生末尾冒号
ROOT_HOME="${TEST_TMP}/root"
mkdir -p "${ROOT_HOME}"
: > "${ROOT_HOME}/.bashrc"
make_mock_bin nvidia-smi 'exit 0'
make_mock_bin nvcc 'echo "release 13.0, V13.0.0"'
make_mock_bin apt-cache '
cat <<EOF
cuda-toolkit:
  Installed: (none)
  Candidate: 13.0.0-1
EOF
'
# 绕过 nvidia_repo_setup 联网：直接打桩该函数
nvidia_repo_setup() { return 0; }
assert_rc 0 cuda_toolkit_install <<< "y"
assert_rc 0 grep -q 'LD_LIBRARY_PATH="/usr/local/cuda/lib64${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"' "${ROOT_HOME}/.bashrc"

# 5. driver_installed_pkg 识别带版本号及 -server 后缀的驱动包
for drv_pkg in nvidia-open-580 cuda-drivers-580 nvidia-driver-580-server-open; do
  make_mock_bin dpkg-query "printf '${drv_pkg}\t580.65.06-1\tinstall ok installed\n'"
  assert_eq "$(driver_installed_pkg)" "${drv_pkg}" "识别 ${drv_pkg}"
done

# 6. detect_or_install_driver 在驱动未就绪且取消安装时必须中止，不能放行 GPU 模式
make_mock_bin lspci 'echo "01:00.0 VGA compatible controller: NVIDIA Corporation Device 2684"'
make_mock_bin nvidia-smi 'exit 1'
# shellcheck disable=SC2034
driver_install_action() { DRIVER_CHANGED=0; return 0; }
assert_rc 1 detect_or_install_driver <<< "y"

finish_test_file "test_comfyui_ufw_and_pid"
