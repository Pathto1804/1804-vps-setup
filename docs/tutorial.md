# 1804 VPS Setup: 手动教程

不用任何脚本，一条一条敲命令，把 VPS 初始化完整做一遍。适合想搞清楚每条命令在干什么的人；跑过一遍之后再看 README 的脚本，每个步骤为什么那么设计就都明白了。

> 两点说明：
> 1. 这页内容和仓库里的脚本保持同一套做法，脚本改了这里也跟着改。三条铁律看 [README](../README.md)，手动做同样要遵守，尤其"改配置时别关当前窗口"。
> 2. 命令默认以 root 运行（云厂商一般直接给 root，或者先 `sudo -i`）。

## 0. 云平台基础检查

```bash
cat /etc/os-release                          # 确认发行版与版本（Debian 12/13 一等，兼容 11 与 Ubuntu 20.04+）
nproc; free -h; df -h                        # CPU / 内存 / 磁盘
sshd -T 2>/dev/null | grep ^port             # 当前 SSH 端口（厂商可能预置随机端口，需与安全组一致）
bash <(curl -Lso- bench.sh)                  # 可选：测带宽与磁盘读写
```

然后到**云平台控制台**核对安全组端口并**创建初始 Snapshot**。国内服务器可在 Snapshot 确认后执行第三方 [LinuxMirrors](https://linuxmirrors.cn) 换源（`00-tui.sh` 主菜单 `1` 或标准初始化步骤 `1` 会展示免责声明与命令；继续标准初始化时在第三方脚本中跳过软件包升级）：

```bash
bash <(curl -fsSL https://linuxmirrors.cn/main.sh) --source mirrors.aliyun.com --protocol https  # 完整参数见 --help
```

本地生成 SSH 密钥（已有则跳过）：`ssh-keygen -t ed25519 && cat ~/.ssh/id_ed25519.pub`。

## 1–2. 系统准备（系统更新 + 基础工具）

### 系统更新

```bash
apt update && apt full-upgrade -y
cat /var/run/reboot-required 2>/dev/null     # 文件存在则 reboot
```

`full-upgrade` 仅做小版本与安全升级（不会跨大版本）。脚本版（`00-tui.sh` 菜单 `0` 第 2 步）把更新、装工具与可选 `journald` 100M 上限连着做，最后统一问重启；若选立即重启，脚本会按运行形态（`raw` 远程拉取或本地副本路径）动态打印重连后可直接复制的续跑命令（重进 `[0]` 先展示 9 步只读状态预览表并按原生状态跳过已完成项）。菜单 `2` 对 `apt-get -s full-upgrade` 待升级计数做进程内轻量缓存，包状态变更后自动失效，并提供项 `8` 手动刷新。

### 基础工具

```bash
apt install -y sudo ca-certificates curl gnupg ufw fail2ban unattended-upgrades \
  needrestart iproute2 procps iputils-ping cron tzdata nano git wget vim tmux \
  htop ncdu rsync lsof unzip zip xz-utils less jq
```

必要包缺失时脚本会先列出清单并确认；回答否不安装且标准初始化中止。可选工具输入支持 `+包名`/`-包名` 基于默认清单增减（不可与普通包名混用），输入 `none` 则跳过安装。`needrestart` 用于提示升级后重启受影响服务，`iproute2`/`procps`/`iputils-ping`/`cron`/`tzdata`/`nano` 兜底极简 Debian 系统缺失底座，`git`/`wget`/`vim`/`tmux`/`htop`/`ncdu`/`rsync`/`lsof`/`unzip`/`zip`/`xz-utils`/`less`/`jq` 属于长期运维推荐包（脚本中为可跳过或自选的可选工具）；`mtr-tiny`/`bind9-dnsutils` 及 `tcpdump`/`strace`/`sysstat` 等按需自装。

### 系统安全清理与 journald 日志上限（菜单 `2` 项 `5`、`6`）

```bash
apt-get -s autoremove && apt-get autoremove -y        # 预览确认后再删孤立包
du -sh /var/cache/apt/archives && apt-get clean
journalctl --vacuum-time=7d --vacuum-size=100M        # 可选裁剪旧日志

mkdir -p /etc/systemd/journald.conf.d               # 持久化上限 drop-in（不改主配置）
printf '[Journal]\nSystemMaxUse=200M\n' > /etc/systemd/journald.conf.d/99-limit.conf
systemctl restart systemd-journald
```

## 3. 主机名、时区与时间同步

```bash
hostnamectl set-hostname <主机名>            # 可选；同时更新 /etc/hosts 127.0.1.1 映射
timedatectl list-timezones && timedatectl set-timezone Asia/Shanghai
timedatectl set-ntp true                     # 无 chrony 可先装 systemd-timesyncd
```

脚本菜单 `3` 提供 6 个常用固定时区选项 + 第 `7` 项自定义 IANA 时区名称（如 `America/Los_Angeles`，以 `timedatectl list-timezones` 校验）、RFC 1123 主机名修改（若检测到 `cloud-init` 未设置 `preserve_hostname: true` 会预警并给出 `99-preserve-hostname.cfg` 命令）及手动 NTP 修复确认（状态栏展示当前时间并区分已同步 / 运行未同步 / 未激活三态）；标准初始化第 3 步先询问是否保持当前时区（默认保持），选否时走同一时区选择流程并复查；NTP 未激活时可确认直接调用内置修复流程（仍以 `active` 为放行门槛），并询问是否保持当前主机名（选否时复用内置修改流程，仅在缺失 `/etc/hosts` 回环映射时提示补写 `127.0.1.1`）。

## 4. 创建管理员用户 + 公钥

脚本进入菜单 `4` 或标准初始化第 4 步时会列出 UID 1000–59999 的可登录用户（`0` 新建，已有用户按字典序从 `1` 编号）：

```bash
adduser --disabled-password --comment "" <用户名> && usermod -aG sudo <用户名>
printf '%s:%s\n' <用户名> '<22位随机密码>' | chpasswd   # 脚本默认询问并生成 openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22
su - <用户名> -c 'sudo -v'                   # 验证 sudo 可用
install -d -m 700 /home/<用户名>/.ssh
nano /home/<用户名>/.ssh/authorized_keys     # 粘贴公钥并 chmod 600
chown -R <用户名>:<用户名> /home/<用户名>/.ssh
```

> **公钥来源与校验**：脚本支持手动粘贴公钥（含 `ssh-`、`ecdsa-` 及 FIDO2 硬件密钥 `sk-ssh-`/`sk-ecdsa-`，自动去重），也支持输入 GitHub 用户名从 `https://github.com/<user>.keys` 拉取并用 `ssh-keygen -lf` 展示指纹，核对确认后再去重追加到 `authorized_keys`。查看与删除公钥同样优先展示 SHA256 指纹、类型与注释；已禁密码且目标为 `AllowUsers` 唯一非 root 管理员时，脚本硬拦截删除最后一把有效公钥。
>
> **删户前置检查**：菜单 `4` 项 `8` 会额外只读提醒个人 `crontab`、`/etc/cron.d/` 引用及 `/etc/systemd/system` 中的 `User=` 服务单元；删户后若账号仍在 `AllowUsers` 中，可选择立即重跑 SSH 加固清理白名单。
>
> **停下来验证**：保持当前 root 会话，另开终端执行 `ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -p <当前端口> <用户名>@<host>` 并运行 `sudo -v`。脚本闸门会纯本地探测连接地址（NAT/VPC 私网 IP 保留 `<host>` 并提示替换为公网 IP）。失败则先排查（若现有 `AllowUsers` 仅含 `root`，须先放行新用户再重跑）。

## 5–6. 防火墙 + SSH 加固

> 脚本版在菜单 `0` 步 5 或菜单 `5`（`6` 重新加固、`7` 改端口、`8` 看生效值、`9` 从备份恢复）：修改前自动备份到 `/root/vps-init-backups/<时间戳>/`（按目标文件维度默认各保留最新 10 份（含隐藏原路径元数据），且不读写旧版 `.vps-init.conf`）。

```bash
ufw default deny incoming && ufw default allow outgoing
ufw allow <当前端口>/tcp                     # 临时放行现有端口！确认列表含当前与新端口后再 enable
ufw allow <新端口>/tcp && ufw enable && ufw status verbose
```

### SSH 加固（`01-` 前缀优先于 `50-cloud-init.conf`）

```bash
cat > /etc/ssh/sshd_config.d/01-hardening.conf <<'EOF'
Port <新端口>
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no   # OpenSSH < 8.7 使用 ChallengeResponseAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
AllowUsers <用户名>
MaxAuthTries 3
EOF
sshd -t && sshd -T | grep -Ei 'port|passwordauthentication|kbdinteractiveauthentication|challengeresponseauthentication|permitrootlogin|permitemptypasswords|x11forwarding|clientaliveinterval|clientalivecountmax|allowusers'
# Ubuntu 22.10+ 若启用 ssh.socket 须切换：systemctl disable --now ssh.socket && systemctl enable --now ssh.service
systemctl reload ssh && ss -tlnp | grep sshd
```

新开终端测试 `ssh -p <新端口> <用户名>@<host>` 成功且 root 被拒（脚本闸门会纯本地预填 IP，NAT 私网地址保留 `<host>` 并提示；若闸门二答 `n`，脚本提供一键就地回滚 `01-hardening.conf` 并重启 `ssh` 恢复原端口），再于云安全组切换端口并删除旧规则：`ufw delete allow <当前端口>/tcp`；完成后脚本会输出可直接粘贴到本地 `~/.ssh/config` 的连接片段。锁死可通过云 VNC 恢复 `/root/vps-init-backups/<时间戳>/01-hardening.conf` 后 `systemctl reload ssh`（脚本菜单 `5` → `9` 已统一委托受控恢复中心，兼容同秒 `.N` 顺延后缀，先 `sshd -t` 校验并视端口自动提示放行）。

## 7. fail2ban

> 脚本版在 `00-tui.sh` 菜单 `6`：写入独立 drop-in `/etc/fail2ban/jail.d/99-1804-sshd.local`（`.local` 优先级高于老机器 `jail.local`，绝不覆盖后者其他规则），安装与写配置由 `1` 触发（标准初始化第 6 步会先展示默认 `86400/600/3` 参数并支持一键确认），`2` 看详情与封禁后端，`3` 改参数（含可选累进封禁，自动保留已有 `ignoreip`），`4` 封禁/解封（解封先列当前封禁列表供选号或手输，支持 IPv4 与 IPv6），`5` 管理 `ignoreip` 白名单。菜单 `5` 修改 SSH 端口通过闸门二后会联动检测并提示同步更新 fail2ban 端口。这一节保留手动等价做法，便于理解每步在干什么。

```bash
nano /etc/fail2ban/jail.d/99-1804-sshd.local
```

写入下面内容。`port` 必须写**新端口**——不写的话它只盯着 22，等于白装。`backend = systemd` 照抄就行（新版系统必须这么写才工作）；如需将个人固定 IP 或跳板机加入免封禁白名单，可附带 `ignoreip` 行（建议保留 `127.0.0.1/8 ::1` 回环）；可选开启 `bantime.increment = true` 做累进封禁：

```
[sshd]
enabled = true
port = <新端口>
backend = systemd
bantime = 86400
findtime = 600
maxretry = 3
ignoreip = 127.0.0.1/8 ::1 <可选白名单IP或CIDR>
```

```bash
systemctl enable --now fail2ban
# 检查点：jail 列表里有 sshd。注意服务刚起时 jail 要 1~2 秒才加载，
# 立刻查会报 "Jail 'sshd' does not exist"——等一两秒重试，或看 journalctl -u fail2ban 是否有 Server ready
fail2ban-client status sshd
```

## 8. Swap

```bash
free -h                                      # 先看现状
fallocate -l 2G /swapfile                    # 小内存机 1–2G，大内存可跳过此步
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab    # 持久化
sysctl vm.swappiness=10
echo 'vm.swappiness = 10' > /etc/sysctl.d/99-swappiness.conf
```

检查点：`swapon --show` 有输出就对了。重启之后再跑一次，还有输出说明开机自动挂载也配好了。

> 脚本版：标准初始化第 7 步在 swap 未启用时会自动按内存定档（≤2G 内存 → 2G，否则 4G）创建 `/swapfile` 并设 `swappiness=10`，只确认一次；菜单 `7` 保留完整的交互式创建、两阶段无损替换（先完整校验确认再停用删旧，计入同分区待释放空间）、停用前低内存防 OOM 预警、原子写 swappiness、删除及 zram 设备探测提示。

## 9. 原生 BBR、出站优先级与 DNS 检查

标准两行内核配置就够用（不内置任何非标 TCP 调优参数集，也不再引流未审计的第三方站点）：

```bash
cat > /etc/sysctl.d/99-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
sysctl -p /etc/sysctl.d/99-bbr.conf
sysctl net.ipv4.tcp_congestion_control       # 检查点：输出 bbr
```

`00-tui.sh` 的菜单 `8`（「网络与 BBR」）支持：① 在内核支持时受控开启/关闭以上两行原生 BBR（应用失败自动回滚）；② 只读查看 sysctl 值、内核支持与配置文件；③ 基于 `/etc/gai.conf` 切换 IPv4 / IPv6 出站优先级（不通过 sysctl 禁用 IPv6）；④ 纯本地只读检查 `/etc/resolv.conf`、`resolvectl dns` 与 `getent ahosts localhost`（手动验证双栈域名可执行 `getent ahosts deb.debian.org`）：

```bash
# 如需让 glibc 优先选择 IPv4 出站（切回默认则先备份后移除该行）
cp -a /etc/gai.conf /root/gai.conf.bak 2>/dev/null || true
echo 'precedence ::ffff:0:0/96 100' >> /etc/gai.conf
```

## 10. 自动安全更新

```bash
apt install -y unattended-upgrades
cat /etc/apt/apt.conf.d/20auto-upgrades      # 两行都应为 "1"
# 若显示 "0"（apt 装完的默认值，等于没开）——写文件开启，或 dpkg-reconfigure -plow unattended-upgrades
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
```

**装包不等于启用**：`unattended-upgrades` 装完时 `20auto-upgrades` 两行默认是 `"0"`（关闭），Ubuntu 无人值守镜像可能预置为 `"1"`、Debian 需自己开。之后安全补丁系统自己装（升级哪些源由 `50unattended-upgrades` 决定，默认含 security）。脚本版还会在 `/etc/apt/apt.conf.d/51unattended-upgrades-1804` 中引导开启 `Remove-Unused-Kernel-Packages` 与 `Remove-Unused-Dependencies`（自动清理旧内核与无用依赖），无需修改发行版默认 `50unattended-upgrades`。

## 11. Docker（可选：菜单 2 项 7）

标准初始化默认不安装 Docker。菜单 `2` → `7` 提供 3 项标签前置的操作：① `【国内推荐】` 无参原生执行 [LinuxMirrors Docker 脚本](https://linuxmirrors.cn/docker.sh)（避免上游参数变更失配；交互中务必选择**不关闭防火墙**，执行后自动复查 UFW 与 SSH 端口规则；`--only-registry` 仅作顶部手动参考命令）；② `【海外推荐】` **通过 Docker 官方 APT 仓库安装 / 升级**（零第三方脚本，显式 GPG 公钥 + 标准源 + `apt-get`）；③ `【运维可选】` **配置容器默认日志轮转上限**（`/etc/docker/daemon.json`，防止日志撑爆根分区）。

```bash
# 方式 A：Docker 官方 APT 仓库（Debian/Ubuntu，海外推荐）
apt-get install -y ca-certificates curl
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc   # Ubuntu 改为 ubuntu
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
apt-get update && apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# 方式 B：LinuxMirrors 国内镜像（原生交互，询问关闭防火墙时务必选「否」）
bash <(curl -fsSL https://linuxmirrors.cn/docker.sh)
# 仅更换镜像加速（可选手动参考）：
# bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) --only-registry

# 安全提醒：加入 docker 组等价 root 权限；容器 -p 8080:80 会绕过 UFW 暴露公网；仅本机访问请绑 -p 127.0.0.1:8080:80
```

## 12. 终检与只读排障

```bash
sshd -T | grep -Ei 'port|passwordauthentication|permitrootlogin'
ufw status numbered                          # 核对新端口在、历史旧端口已清（脚本不推断历史端口）
fail2ban-client status sshd
cat /etc/apt/apt.conf.d/20auto-upgrades && command -v needrestart
swapon --show && sysctl net.ipv4.tcp_congestion_control
timedatectl | grep -E 'NTP|synchronized' && df -h /
```

脚本菜单 `9` 终检按三档分层输出（**安全基线红灯阻塞项** / **运维告警与安全审计黄灯项** / **可选优化与人工复核参考 `[-]`**——Swap 与 BBR 归为优化参考，不拖累安全基线；NTP 区分运行且已同步 vs 运行未同步），附加纯本地生成的 `~/.ssh/config` 片段并经临时文件 `chmod 600` 原子写入 `/root/vps-init-report.md`（覆写前在内存对比旧报告摘要输出「较上次终检变化」）；菜单 `9` 项 `1` 在存在红/黄项时提供模块快捷跳转修复与一键复检闭环；项 `4` 关键服务审计动态纳入已安装的 `docker`/`containerd`/`nginx`/`caddy`/`postgresql`/`mariadb`/`mysql`/`redis-server` 等核心服务与 `apt-daily-upgrade.timer`/NTP 服务；项 `5` 查看服务日志支持 50/200 条、仅错误 `-p err`、时间范围 `--since`（含安全校验自定义输入）及 `-f` 实时追踪（子 shell 重置 `INT` 信号不杀主菜单）；项 `9` 统一受控恢复白名单已扩展至 `01-hardening.conf`、`jail.local`、`99-1804-sshd.local`、`99-limit.conf`、`99-swappiness.conf`、`gai.conf`、`hosts`、`20auto-upgrades`、`51unattended-upgrades-1804`、`99-bbr.conf`、`daemon.json`（兼容同秒 `.N` 顺延后缀，校验/重载失败自动回滚）：

```bash
ps -eo pid,user,%mem,%cpu,rss,comm --sort=-%mem | head -n 11
journalctl -k -n 500 --no-pager | grep -iE 'Out of memory|Killed process|oom-killer' || dmesg -T | grep -iE 'Out of memory|Killed process|oom-killer'
ls -1rd /root/vps-init-backups/[0-9]*-* && diff -u /root/vps-init-backups/<时间戳>/01-hardening.conf /etc/ssh/sshd_config.d/01-hardening.conf
```

## 13. 归档

- 找个地方记下：SSH 端口、用户名、放行了哪些端口（脚本版会在 `/root/vps-init-report.md` 里记下当前状态与完整 ufw 规则，手动版自己记，别丢了端口号）
- 云平台创建最终 Snapshot
