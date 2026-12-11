# Ubuntu 22.04 Server 从零部署 ComfyUI 完整指南（家目录极简 + PyPI/conda 双镜像加速版）

本指南面向**纯净或云厂商定制的 Ubuntu 22.04/24.04 Server 镜像**（无图形界面），全部软件直接安装在当前用户家目录（`~/miniforge3` 和 `~/ComfyUI`），**无需折腾 `/opt` 权限**，并默认配置阿里云 PyPI + 清华 conda/Miniforge 高速镜像、先查版本再按需升级、不写死版本号。

> 本仓库的 `comfyui-tui.sh` 把本指南自动化。脚本只支持**驱动 CUDA >= 13.0（驱动 >=580）**；不提供 `cu126` 回退。脚本默认 `--listen 0.0.0.0:8188`，菜单 7 可切回 SSH 隧道。

## 核心技术栈与云端容量规划

| 组件 / 目录 | 路径 / 方案 | 说明 |
| --- | --- | --- |
| 操作系统 | Ubuntu 22.04/24.04 LTS Server (x86_64) | 纯净或云厂商定制镜像 |
| 显卡驱动 | 先查版本，按需升级或补齐 | 满足 CUDA 13.x 最低驱动要求（`>= 580`） |
| CUDA Toolkit | 先查 `nvcc`，按需安装/升级（非必需） | `pip` 版 PyTorch 自带 CUDA 运行时，仅编译加速插件需对齐系统 `nvcc` |
| Python 环境 | `~/miniforge3` ([Miniforge](https://mirrors.tuna.tsinghua.edu.cn/github-release/conda-forge/miniforge/LatestRelease/)) | 预装 Miniconda 亦可独立接管；首选 **Python 3.13**（3.12 作回退） |
| ComfyUI 主程序 | `~/ComfyUI` ([ComfyUI](https://github.com/Comfy-Org/ComfyUI)) | 已内置 [ComfyUI-Manager](https://docs.comfy.org/manager/install)（`--enable-manager` 启用） |
| PyTorch | 官方最新稳定版 | 通过阿里云 PyPI 安装；`torch 2.15+` 默认依赖 `nvidia-*-cu13`（CUDA 13） |

### 云端磁盘总空间参考（固定底座约 15–25 GB + 模型按需浮动）

| 使用场景 | 推荐总容量 | 说明 |
| --- | --- | --- |
| **轻量体验**（1~2 个 SDXL 底模 + 少量 LoRA） | **60 – 80 GB** | 最低安全线，留出约 20 GB 缓冲避免爆盘 |
| **主力日常出图**（SDXL + Flux + 多套插件/LoRA） | **100 – 150 GB** | 甜点容量，不必频繁删模型 |
| **重度全能 / 视频生成** | **200 – 500 GB** | 建议拆成 50 GB 系统盘 + 200 GB+ 数据盘 |

## 1. 硬件检查与基础工具 / 底层库安装

确认 GPU 与家目录空间后装齐基础包（`ffmpeg` 与 `libgl1`/`libglib2.0-0` 为视频与 OpenCV 节点依赖，`nvtop`/`ncdu` 用于监控显存与排查大文件）：

```bash
lspci | grep -i nvidia
df -h ~
sudo apt update
sudo apt install -y git curl wget vim build-essential tmux htop ca-certificates \
  ffmpeg libgl1 libglib2.0-0 aria2 nvtop ncdu pciutils iproute2
```

## 2. 显卡驱动与 CUDA 检查、安装及老版本处理

```bash
nvidia-smi
nvcc --version
```

* **情况一：已预装驱动且 `CUDA Version >= 13.0`**：直接**跳过本节进入第 3 步**（`pip` 版 PyTorch 自带 CUDA 13 运行时；仅需本地编译插件时再按路径 B 装 `cuda-toolkit`）。
* **情况二/三：无驱动或驱动 `< 580`（如仅 CUDA 12.2/12.4）**：先尝试**路径 A**（系统/云厂商源）；若无 580+ 或 `.run` 离线驱动冲突则改走**路径 B**。

### 路径 A：优先使用系统源 / 云厂商定制源推荐驱动

```bash
sudo apt install -y ubuntu-drivers-common
ubuntu-drivers devices
sudo ubuntu-drivers install && sudo reboot
```

### 路径 B：接入 NVIDIA 官方源（升级 580+ 驱动 / 安装 CUDA Toolkit）

```bash
wget -O /tmp/cuda-keyring.deb https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2204/x86_64/cuda-keyring_1.1-1_all.deb \
  && sudo dpkg -i /tmp/cuda-keyring.deb && rm -f /tmp/cuda-keyring.deb
sudo apt update
sudo apt install -y nvidia-open cuda-toolkit && sudo reboot   # 仅升级驱动可去掉 cuda-toolkit
```

若安装了 `cuda-toolkit`，重启后将 `/usr/local/cuda` 写入 `~/.bashrc` 并核对 `nvidia-smi` 与 `nvcc --version`：

```bash
echo 'export PATH="/usr/local/cuda/bin${PATH:+:${PATH}}"' >> ~/.bashrc
echo 'export LD_LIBRARY_PATH="/usr/local/cuda/lib64${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"' >> ~/.bashrc
source ~/.bashrc && nvidia-smi && nvcc --version
```

## 3. 安装 Miniforge 到家目录（即使预装了 Miniconda 也适用）

先检查 `which conda mamba` 与 `ls -d ~/miniforge3 ~/miniconda3 /opt/*conda* 2>/dev/null`。即使镜像预装了 `Miniconda`，仍可独立安装到 `~/miniforge3` 并用 `conda init bash` 接管（海外可改用 GitHub Releases；**切忌加 `sudo`**）：

```bash
wget -c -O /tmp/miniforge.sh https://mirrors.tuna.tsinghua.edu.cn/github-release/conda-forge/miniforge/LatestRelease/Miniforge3-Linux-x86_64.sh \
  && bash /tmp/miniforge.sh -b -u -p "$HOME/miniforge3" && rm -f /tmp/miniforge.sh
conda deactivate 2>/dev/null || true
"$HOME/miniforge3/bin/conda" init bash && source ~/.bashrc
which conda && conda --version && mamba --version
```

> 执行 `source ~/.bashrc` 后提示 `(base)` 属正常现象；如不希望自动进入 base，可运行 `conda config --set auto_activate_base false`。

### 配置 `~/.condarc` 清华源并创建 Python 3.13 环境

阿里云 `conda-forge` repodata 返回 404，务必使用清华镜像；勿将 ComfyUI 装进 `(base)`（参照 [ComfyUI 系统要求](https://docs.comfy.org/installation/system_requirements) 首选 `3.13`，老插件不兼容可退回 `3.12`）：

```bash
cp ~/.condarc ~/.condarc.bak 2>/dev/null || true
cat > ~/.condarc << 'EOF'
channels:
  - conda-forge
show_channel_urls: true
custom_channels:
  conda-forge: https://mirrors.tuna.tsinghua.edu.cn/anaconda/cloud
EOF

mamba create -n comfyui python=3.13 -y && conda activate comfyui
python --version && conda env list
```

> **掉回 `(base)` 提示**：`conda activate comfyui` 仅对当前会话有效；重启或重连后执行 `conda activate comfyui` 即可。

## 4. 部署 ComfyUI、PyTorch 与 Manager（全阿里云高速源）

```bash
# 未安装时克隆（新版已内置 ComfyUI-Manager），已存在则 cd ~/ComfyUI && git pull
git clone https://github.com/Comfy-Org/ComfyUI.git ~/ComfyUI && cd ~/ComfyUI

pip config set global.index-url https://mirrors.aliyun.com/pypi/simple/
python -m pip install torch torchvision              # PyPI torch 2.15+ 默认依赖 CUDA 13 运行时；勿装 torchaudio
python -m pip install -r ~/ComfyUI/requirements.txt
python -m pip install -r ~/ComfyUI/manager_requirements.txt

python -c "import yaml, torch, torchvision; print('PyTorch:', torch.__version__, 'CUDA:', torch.version.cuda, 'Available:', torch.cuda.is_available())"
pip cache purge
```

> **说明与排错**：① **不用阿里云 `pytorch-wheels/cu130`**（非 PEP503 索引）；确需 `+cu130` 时改用官方 `https://download.pytorch.org/whl/cu130` 或南京大学 `https://mirror.nju.edu.cn/pytorch/whl/cu130`。② 遇缺包先确认终端前缀为 `(comfyui)` 再重跑 `python -m pip install -r ...`。③ `root` 用户的 `Running pip as the 'root' user` 黄色警告可安全忽略。

## 5. 模型目录规划、高速下载与前台测试

常用模型放入 `~/ComfyUI/models/{checkpoints,diffusion_models,text_encoders,vae,loras,controlnet,upscale_models}/`（外置数据盘可 `cp ~/ComfyUI/extra_model_paths.yaml.example ~/ComfyUI/extra_model_paths.yaml` 修改）。下载公开大模型建议在 `tmux` 内执行并用 `ls -lh` 校验文件大小：

```bash
# 方式 A：ModelScope（国内云主机最快）
pip install -U modelscope
modelscope download --model AI-ModelScope/stable-diffusion-xl-base-1.0 sd_xl_base_1.0.safetensors --local_dir ~/ComfyUI/models/checkpoints

# 方式 B：hf-mirror
pip install -U "huggingface_hub[cli]" hf_transfer
HF_ENDPOINT=https://hf-mirror.com HF_HUB_ENABLE_HF_TRANSFER=1 \
  huggingface-cli download stabilityai/stable-diffusion-xl-base-1.0 sd_xl_base_1.0.safetensors --local_dir ~/ComfyUI/models/checkpoints

# 方式 C：aria2c 16 线程断点续传
aria2c -x 16 -s 16 -c "https://hf-mirror.com/stabilityai/stable-diffusion-xl-base-1.0/resolve/main/sd_xl_base_1.0.safetensors" -d ~/ComfyUI/models/checkpoints -o sd_xl_base_1.0.safetensors
```

常用基础节点（`rgthree-comfy`、`ComfyUI-KJNodes`、`ComfyUI-Easy-Use`、`ComfyUI-Impact-Pack`、`comfyui_controlnet_aux`、`ComfyUI-VideoHelperSuite`）可通过内置 Manager 安装；抠图/换脸类建议加 `onnxruntime-gpu`，Flux/视频大模型可配 `sageattention` + `--use-sage-attention`（需第 2 步系统 `nvcc`）。首次前台测试：`cd ~/ComfyUI && python main.py --enable-manager`（输出 `127.0.0.1:8188` 且无报错后 `Ctrl+C`）。

## 6. 远程访问与防火墙配置

> `comfyui-tui.sh` 默认采用**方案 B（`--listen 0.0.0.0:8188`）**；方案 A（SSH 隧道）为菜单 `7` 后备。前端建议 **Google Chrome 143+**（[官方要求](https://docs.comfy.org/installation/system_requirements)）。

| 访问方案 | 开放端口 | 安全组与 UFW | 说明 |
| --- | --- | --- | --- |
| **方案 A：SSH 隧道（推荐）** | 仅 `22/tcp` | 不放行 `8188` | 服务端仅绑回环；本地 `ssh -N -L 8188:127.0.0.1:8188 <user>@<IP>`，Manager 可直接界面装插件 |
| **方案 B：直连 (`--listen 0.0.0.0`)** | `22/tcp` + `8188/tcp` | 安全组限本人 IP/32 + `sudo ufw allow 8188/tcp` | ComfyUI 无鉴权，勿对 `0.0.0.0/0` 裸露；Manager 默认拦截界面装插件，须终端 clone 或改用方案 A / 菜单 7 |

## 7. 配置开机自启与后台守护

先用 `ps -p 1 -o comm=` 与 `ls -d /start.d 2>/dev/null` 区分容器平台（`/start.d`）或完整云主机（`systemd`）：

* **方式 A：容器平台（`/start.d/comfyui.sh` + `chmod +x`）**——勿在脚本内写 `conda activate`，直接把虚拟环境 `bin` 与 `/usr/local/cuda/bin` 加入 `PATH`：

  ```bash
  cat > /start.d/comfyui.sh << EOF
  #!/bin/bash
  export PATH="${HOME}/miniforge3/envs/comfyui/bin:/usr/local/cuda/bin:\$PATH"
  cd "${HOME}/ComfyUI" || exit 1
  exec "${HOME}/miniforge3/envs/comfyui/bin/python" main.py --enable-manager --listen 0.0.0.0 --port 8188
  EOF
  chmod +x /start.d/comfyui.sh
  ```

* **方式 B：完整云主机（`systemd`）**（仅隧道访问可去掉末尾 `--listen 0.0.0.0 --port 8188`）：

  ```bash
  sudo tee /etc/systemd/system/comfyui.service > /dev/null << EOF
  [Unit]
  Description=ComfyUI Service
  After=network.target
  [Service]
  Type=simple
  User=${USER}
  WorkingDirectory=${HOME}/ComfyUI
  ExecStart=${HOME}/miniforge3/envs/comfyui/bin/python main.py --enable-manager --listen 0.0.0.0 --port 8188
  Restart=always
  RestartSec=10
  [Install]
  WantedBy=multi-user.target
  EOF
  sudo systemctl daemon-reload && sudo systemctl enable --now comfyui
  ```

* **运维命令**：`sudo systemctl status|restart|stop comfyui`、`ss -tlnp | grep 8188`、`journalctl -u comfyui -f`、`nvtop`、`ncdu ~`。

## 8. 无卡（CPU）快速测试模式

在**无 GPU 的普通云服务器或虚拟机**验证搭建、网页 UI、Manager 与自启时，**跳过所有显卡驱动与 CUDA 步骤**，可仅安装最小系统依赖（`git wget curl vim ffmpeg libgl1 libglib2.0-0`）与纯 CPU PyTorch（省去 3–4 GB CUDA 依赖）：

```bash
python -m pip install torch torchvision --index-url https://download.pytorch.org/whl/cpu  # 慢可换 https://mirror.nju.edu.cn/pytorch/whl/cpu
python -m pip install -r ~/ComfyUI/requirements.txt && python -m pip install -r ~/ComfyUI/manager_requirements.txt
python -c "import yaml, torch, torchvision; print(torch.__version__, 'CUDA:', torch.cuda.is_available())"  # False 属正常
```

无卡环境**必须加 `--cpu`** 启动：`cd ~/ComfyUI && python main.py --cpu --enable-manager`（自启脚本 `ExecStart` 同理追加 `--cpu`），本地 `ssh -N -L 8188:127.0.0.1:8188 <user>@<IP>` 后访问 `http://127.0.0.1:8188` 验证画布与 Manager。

## 9. 长期升级与日常维护

* **日常更新**：`conda activate comfyui && cd ~/ComfyUI && git pull && pip install -r requirements.txt -r manager_requirements.txt && sudo systemctl restart comfyui`。
* **升级 Python / PyTorch（双环境热切换）**：在驱动上限允许的前提下用 `mamba create -n comfyui_new python=3.13 -y` 新建并行环境装包，测试无误后改 `comfyui.service` `ExecStart` 路径并 `daemon-reload && restart`；驱动不足先升级 `nvidia-open` 并 `reboot`，需新版 `nvcc` 再装 `cuda-toolkit`。
* **清理缓存**：`pip cache purge`、`mamba clean -a -y`、`sudo journalctl --vacuum-time=7d`。
