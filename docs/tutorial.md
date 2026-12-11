# 1804 VPS Setup: 手动教程

不用任何脚本，一条一条敲命令，把 VPS 初始化完整做一遍。适合想搞清楚每条命令在干什么的人；跑过一遍之后再看 README 的脚本，每个步骤为什么那么设计就都明白了。

> 两点说明：
> 1. 这页内容和仓库里的脚本保持同一套做法，脚本改了这里也跟着改。三条铁律看 [README](../README.md)，手动做同样要遵守，尤其"改配置时别关当前窗口"。
> 2. 命令默认以 root 运行（云厂商一般直接给 root，或者先 `sudo -i`）。

## 0. 云平台基础检查

```bash
cat /etc/os-release                          # 确认发行版与版本
nproc; free -h; df -h                        # CPU / 内存 / 磁盘
sshd -T 2>/dev/null | grep ^port             # 当前 SSH 端口（厂商可能不是 22！）
```

想测 VPS 实际带宽和磁盘读写（看商家有没有虚标），趁系统干净跑一下 [bench.sh](https://bench.sh)：

```bash
bash <(curl -Lso- bench.sh)                  # 输出系统信息 + 网络测速 + 磁盘读写
```

然后到**云平台控制台**：

- 记录安全组当前放行规则——注意放行的是不是上面查到的那个端口
- **创建初始 Snapshot**——后面所有步骤的最终退路，唯一不可替代的一步

国内服务器可在系统更新前换源；此处排在 Snapshot 确认之后。主菜单 `1` 会展示第三方来源、免责声明和命令，并在再次确认风险后询问是否立即执行（默认否）。标准初始化一开始也会询问是否换源；回答是时，先通过 Snapshot 闸门，再决定由脚本直接执行或在另一个 root 终端手动运行并返回确认。

```bash
bash <(curl -fsSL https://linuxmirrors.cn/main.sh)
```

这是 SuperManito 的 [LinuxMirrors](https://linuxmirrors.cn) 第三方脚本；上游标注 MIT，但本项目未完成当前在线版本的全量安全审计。以 root 执行前自行检查并承担风险。运行后按提示选镜像站和协议，确认备份已有源；若后面继续标准初始化，选择不更新、不升级软件包（标准流程会处理升级）。

脚本会改 APT 源文件（例如 `/etc/apt/sources.list`、`sources.list.d/debian.sources` 或 `ubuntu.sources`），上游说明会在修改前备份。参数列表可运行 `--help` 查看：

不想一步步点，可以直接用参数跳过去（完整列表跑 `--help` 查看）：

| 参数 | 作用 |
|---|---|
| `--edu` / `--abroad` | 教育网镜像列表 / 海外镜像列表（二选一，默认大陆列表） |
| `--source <地址>` | 直接指定镜像站地址，跳过选择 |
| `--protocol https` | 直接指定协议，跳过选择 |
| `--only-epel` | 只处理 EPEL（红帽系） |
| `--zh` / `--en` | 指定界面语言 |
| `--pure-mode` | 纯净模式，去掉广告输出 |

例：直接用阿里云 + HTTPS，不交互：

```bash
bash <(curl -fsSL https://linuxmirrors.cn/main.sh) --source mirrors.aliyun.com --protocol https
```

本地机器上准备好 SSH 密钥（已有则跳过）：

```bash
ssh-keygen -t ed25519
cat ~/.ssh/id_ed25519.pub                    # 稍后步骤 4 要用
```

## 1–2. 系统准备（系统更新 + 基础工具）

### 系统更新

```bash
apt update
apt full-upgrade -y
cat /var/run/reboot-required 2>/dev/null     # 文件不存在则无需重启
```

`apt update` 是"看看有哪些更新"，`full-upgrade` 是"真的装"。只会小版本升级，**不会**把 24.04 变成 26.04，放心跑。如果 `reboot-required` 文件存在，说明更新了内核，需要重启一次：

```bash
reboot
```

重启完重新连上就行。想确认的话：`uname -r` 显示的版本应该变了。脚本版（`00-tui.sh` 菜单 `0` 第 2 步）把这两步连着做：升级 → 装工具 → **最后才问重启**，一次重启收尾，中途不用来回重连。

### 基础工具

```bash
apt install -y sudo ca-certificates curl wget gnupg ufw fail2ban \
  unattended-upgrades vim nano unzip htop needrestart ncdu mtr-tiny \
  bind9-dnsutils jq tmux lsof rsync zip
```

一条装齐（必要项 + 常用实用工具）。脚本菜单 `2` 和标准初始化第 2 步发现必要包缺失时，会先显示缺失列表并确认；回答否不安装，标准初始化会停止后续步骤。其中 `needrestart` 补上“自动更新后重启受影响服务”这一环（缺它则 libc/openssl 补丁装了不生效）——装完之后在有终端的 apt 里（含第 11 步的 docker 一键脚本）会多问一句要重启哪些服务，答 `i` 立即重启、`l` 只看清单；`ncdu`/`mtr-tiny`/`bind9-dnsutils` 是磁盘、链路、DNS 三件套。tcpdump/strace/sysstat 等有提权面或需额外启用的诊断类仍不预装，用到再装。需要 Debian 12 / 13（验收基线 Debian 12；Debian 11 与 Ubuntu 20.04+ 理论可用但未验证——更老的系统没有 `bind9-dnsutils`）。

### 系统安全清理与 journald 日志上限（可选，对应菜单 `2` 项 `5`、`6`）

```bash
apt-get -s autoremove                          # 先预览待移除的孤立包，确认无误再清理
apt-get autoremove -y
du -sh /var/cache/apt/archives && apt-get clean
journalctl --disk-usage                        # systemd 环境可选瘦身
journalctl --vacuum-time=7d --vacuum-size=100M
```

若需长期限制 `systemd-journald` 日志占用（对应菜单 `2` 项 `6`），使用独立 drop-in（不直接改 `/etc/systemd/journald.conf`）：

```bash
mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=200M\n' > /etc/systemd/journald.conf.d/99-limit.conf
systemctl restart systemd-journald
```

## 3. 系统基础配置

```bash
hostnamectl set-hostname <主机名>            # 可选，同时在 /etc/hosts 同步 127.0.1.1 <主机名> 避免 sudo 解析告警
timedatectl list-timezones                      # 查看有效时区名称
timedatectl set-timezone <时区>                 # 例如 Asia/Shanghai
timedatectl set-ntp true                        # 若 NTP 未激活且无 chrony，可先启用 systemd-timesyncd 后开启
```

手动教程仍可使用 `timedatectl set-timezone <时区>` 输入完整名称；脚本主菜单 `3`（「主机名、时区与时间同步」）修改时区只提供 `Asia/Shanghai（推荐）`、`UTC`、`Asia/Tokyo`、`Asia/Singapore`、`Europe/London`、`America/New_York` 六个选项，并另外提供主机名修改（RFC 1123 校验 + `/etc/hosts` 备份并同步 `127.0.1.1`）与用户显式确认的手动 NTP 修复。标准初始化第 `3` 步仍不自动修改 NTP 或主机名，但若检测到当前主机名尚未写入 `/etc/hosts` 回环映射（常见于 DD 重装或云内网 `.cs1local` 后缀场景），会提示确认并同步写入 `127.0.1.1`，避免后续 `sudo` 报 `unable to resolve host`。

## 4. 创建管理员用户 + 公钥
脚本版进入菜单 `4` 或标准初始化第 4 步时，会先列出 UID 1000–59999 且 shell 可登录的现有用户，按字典序排列；`0` 固定为创建新用户，已有用户从 `1` 开始。选择 `0` 后再输入用户名并确认创建。

```bash
adduser <用户名>                             # 交互设置密码
usermod -aG sudo <用户名>                    # 加入 sudo 组
su - <用户名>                                # 切过去验证 sudo 可用
sudo -v                                      # 输密码通过即 OK
exit

# 不想自己编密码？生成一个随机的（22 位，显示后自己改）：
# openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22
```

把你本地刚生成的公钥写进这台机器。700/600 这两个权限是 SSH 的硬要求，权限不对 SSH 会直接拒绝密钥登录：

```bash
mkdir -p /home/<用户名>/.ssh
chmod 700 /home/<用户名>/.ssh
nano /home/<用户名>/.ssh/authorized_keys     # 粘贴你的公钥，一行一个
chmod 600 /home/<用户名>/.ssh/authorized_keys
chown -R <用户名>:<用户名> /home/<用户名>/.ssh
```

> **⚠️ 停下来验证**：保持当前 root 会话开启；本地新开终端，用 `ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -p <当前端口> <用户名>@<host>` 强制验证公钥登录（端口为 22 时可省略 `-p`）。登录后执行 `sudo -v`，退出码为 0 才通过；sudo 自己提示密码不代表 SSH 使用了密码认证。**登不上或 sudo 失败就停下排查**，不要继续 SSH 加固。

如果有效 `AllowUsers` 仅允许 root，新用户在当前策略下无法登录。先准备非 root 用户与公钥，再手动让现有规则允许它、保持 root 会话并验证密钥登录；之后重跑标准流程。

## 5–6. 防火墙 + SSH 加固

### UFW 防火墙

> 脚本版在 `00-tui.sh` 的菜单 `5`：进入只显示状态，查看规则、放行、删规则、启停、改默认策略都要再选一次动作。标准初始化（菜单 `0` 第 5 步）会自动先配防火墙再加固；首次启用时会先问要不要放行 80/443，再问还要放行哪些端口（可留空=不放行）。这一节保留手动等价做法，便于理解每步在干什么。

先想好新的 SSH 端口（别用 22 和 2222；不想挑就用 `shuf -i 10000-65535 -n 1` 生成一个随机数），然后：

```bash
ufw default deny incoming
ufw default allow outgoing
ufw allow <当前端口>/tcp                     # 临时规则！从第 0 步查到的实际端口
ufw allow <新端口>/tcp
ufw allow 80/tcp                             # 业务端口按需
ufw allow 443/tcp
ufw enable
ufw status verbose                           # 检查点：当前端口和新端口都必须在列表
```

**这步最容易把自己锁在门外**：`ufw enable` 之前，盯着 `ufw allow` 的输出确认**当前端口**和**新端口**都放行了——当前端口没放行，enable 的那一秒你的连接就断了。

### SSH 加固

> 脚本版在 `00-tui.sh` 菜单 `5`：`6` 用当前生效端口重新加固，`7` 改端口并加固（两者都过双闸门），`8` 看生效值与加固文件，`9` 从备份恢复。标准初始化第 5 步会自动走一遍。

```bash
ls /etc/ssh/sshd_config.d/                   # 看有没有 50-cloud-init.conf 之类的覆盖文件
cp /etc/ssh/sshd_config.d/01-hardening.conf /root/01-hardening.conf.bak 2>/dev/null
nano /etc/ssh/sshd_config.d/01-hardening.conf
```

写入下面内容。文件名用 `01-` 开头有讲究：SSH 读配置时排在前面的说了算，云厂商自带的 `50-cloud-init.conf` 里可能有相反设置，`01-` 能压过它：

```
Port <新端口>
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
AllowUsers <用户名>
MaxAuthTries 3
```

验证配置真的生效了（配置文件写对 ≠ 生效，所以要看系统实际读到的值）：

```bash
sshd -t                                      # 无输出即语法正确
sshd -T | grep -Ei 'port|passwordauthentication|permitrootlogin'
# 必须看到：port <新端口> / passwordauthentication no / permitrootlogin no
systemctl is-enabled ssh.socket              # Ubuntu 22.10+ 注意！
# 若显示 enabled/active：套接字激活模式下 sshd_config 的 Port 不生效，
# 要转回标准服务模式——
systemctl disable --now ssh.socket && systemctl enable --now ssh.service
ss -tlnp | grep sshd                         # 确认监听端口已是新端口
```

> **闸门二（人工执行）**：reload 前确认密钥登录可用（闸门一已过）；然后：

```bash
systemctl reload ssh
```

**这个窗口千万别关**（它是你的退路）。新开一个终端，用新端口连一次：`ssh -p <新端口> <用户名>@<host>`，能登上、root 登不进，就对了。然后到**云平台控制台**把安全组改成关旧端口、开新端口。都确认没问题了，才可以关掉旧窗口。最后删掉旧端口的临时放行：

```bash
ufw delete allow <当前端口>/tcp              # 旧端口确认无用后删
```

万一锁在门外：云控制台/VNC 进去，把备份文件恢复回去，再 `systemctl reload ssh` 就回来了。所以第 0 步的 Snapshot 一定要拍。（脚本版锁死时同样可从 `00-tui.sh` 菜单 `5` → `9` 恢复：挑一份 `/root/vps-init-backups/<时间戳>/01-hardening.conf`，它会先 `sshd -t` 校验、必要时先放行端口再问你是否重启 sshd。）

## 7. fail2ban

> 脚本版在 `00-tui.sh` 菜单 `6`：安装与写配置由 `1` 触发，`2` 看详情，`3` 改参数（自动保留已有 `ignoreip`），`4` 封禁/解封（支持 IPv4 与 IPv6），`5` 管理 `ignoreip` 白名单。这一节保留手动等价做法，便于理解每步在干什么。

```bash
nano /etc/fail2ban/jail.local
```

写入下面内容。`port` 必须写**新端口**——不写的话它只盯着 22，等于白装。`backend = systemd` 照抄就行（新版系统必须这么写才工作）；如需将个人固定 IP 或跳板机加入免封禁白名单，可附带 `ignoreip` 行（建议保留 `127.0.0.1/8 ::1` 回环）：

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

> 脚本版：标准初始化第 7 步在 swap 未启用时会自动按内存定档（≤2G 内存 → 2G，否则 4G）创建 `/swapfile` 并设 `swappiness=10`，只确认一次；菜单 `7` 保留完整的交互式创建、替换、调 swappiness、删除。

## 9. BBR + TCP 调优

两行配置就够用：

```bash
cat > /etc/sysctl.d/99-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
sysctl -p /etc/sysctl.d/99-bbr.conf
sysctl net.ipv4.tcp_congestion_control       # 检查点：输出 bbr
```

想进一步调网络参数，自己去找匹配线路与内存的参数集（本项目指向 <https://omnitt.com>），审阅后自行应用。`00-tui.sh` 的菜单 `8`（「网络与 BBR」）中，BBR 部分仍**只读**：显示当前拥塞控制与队列规则、外部来源与风险说明，不提供也不写入任何 sysctl 参数集；项 `3` 另提供基于 `/etc/gai.conf` 的 IPv4 / IPv6 出站优先级切换（不通过 sysctl 禁用 IPv6）：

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

**装包不等于启用**：`unattended-upgrades` 装完时 `20auto-upgrades` 两行默认是 `"0"`（关闭），Ubuntu 无人值守镜像可能预置为 `"1"`、Debian 需自己开。之后安全补丁系统自己装（升级哪些源由 `50unattended-upgrades` 决定，默认含 security），你不用管。脚本流程里 `00-tui.sh` 菜单 `0` 第 2 步已自动写入并启用，这一步只是复核。

## 11. Docker（可选：菜单 2 项 7 或手动拉起）

标准初始化默认不自动安装 Docker。需要安装 Docker 或仅更换镜像加速器时，可在 `00-tui.sh` 主菜单 `2` → 项 `7` 确认免责声明后受控拉起（默认附加 `--close-firewall false` 并在执行后自动复查 UFW 与 SSH 端口规则），也可以直接手动运行 [linuxmirrors](https://linuxmirrors.cn) 的一键脚本（装 Docker Engine 全家桶 + 配置镜像加速，国内服务器尤其合适）：

```bash
bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) --close-firewall false
```

运行后按提示操作：

1. 选 **Docker CE 软件源**（装 Docker 用的源）：国内选阿里云/清华等，海外选官方源
2. 选 **Registry 镜像仓库**（拉取镜像用的加速器）：国内服务器必选一个（脚本有推荐项），海外可以选官方 Docker Hub
3. 问"是否关闭防火墙"——**选否**！我们刚配好 ufw，关了等于白配（脚本默认会问，注意别顺手回车）
4. 是否安装最新版：选是

脚本会装 `docker-ce` + `compose` 插件，写 `/etc/docker/daemon.json`（已有会备份）。或照 [docs.docker.com](https://docs.docker.com/engine/install/) 官方文档来。提醒一句：把自己加进 `docker` 组基本等于 root 权限，知道这点再决定加不加。装完跑 `docker run --rm hello-world` 能出欢迎信息就 OK。

不想一步步点，常用参数（完整列表跑 `--help`）：

| 参数 | 作用 |
|---|---|
| `--source <地址>` | 直接指定 Docker CE 软件源地址 |
| `--source-registry <地址>` | 直接指定 Registry 镜像仓库 |
| `--install-latest true` | 直接装最新版，跳过版本询问 |
| `--close-firewall false` | 明确不关防火墙（推荐加，避免误关） |
| `--only-registry` | 只改 daemon.json 镜像加速，不重装 Docker |
| `--designated-version <版本>` | 装指定版本，如 `26.1.0` |
| `--lang zh-hans` | 中文界面 |

例：阿里云 CE 源 + 毫秒镜像加速 + 最新版 + 不动防火墙，全自动：

```bash
bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) --source mirrors.aliyun.com --source-registry docker.1ms.run --install-latest true --close-firewall false
```

## 12. 终检

把下面命令挨个跑一遍，输出符合注释就是通过（脚本 `00-tui.sh` 菜单 `9` 自动做的就是这些，结果写入 `/root/vps-init-report.md`）：

```bash
sshd -T | grep -Ei 'port|passwordauthentication|permitrootlogin'
ufw status                                   # 新端口在、旧端口不在
fail2ban-client status sshd
cat /etc/apt/apt.conf.d/20auto-upgrades
command -v needrestart                       # 升级后提示重启受影响服务
swapon --show
sysctl net.ipv4.tcp_congestion_control       # bbr
timedatectl | grep -E 'NTP|synchronized'
df -h /
```

**云安全组要去云平台网页上看**：旧端口关了没、新端口开了没——这是机器上的命令查不到的，只能自己上控制台看。同理，脚本**不保存旧端口**，终检只把 `ufw status numbered` 的规则全列出来，哪条是历史旧端口由你自己核对。

如需只读查看本机硬件、网卡累计流量与监听端口概览（对应脚本菜单 `9` 项 `3`），可直接运行纯本地命令（不外连公网 API）：

```bash
hostname; grep PRETTY_NAME /etc/os-release; uname -rm; nproc
cat /proc/loadavg; cat /proc/uptime; free -m; df -h
ip -br addr; cat /proc/net/dev; ss -tulnp
```

如需排查内存/CPU 占用 Top 进程、内核 OOM Killer 记录或人工对比 `/root/vps-init-backups/` 历史备份（对应脚本菜单 `9` 项 `8`、`9`）：

```bash
ps -eo pid,user,%mem,%cpu,rss,comm --sort=-%mem | head -n 11
ps -eo pid,user,%cpu,%mem,time,comm --sort=-%cpu | head -n 11
journalctl -k -n 500 --no-pager | grep -iE 'Out of memory|Killed process|oom-killer' || dmesg -T | grep -iE 'Out of memory|Killed process|oom-killer'
ls -1rd /root/vps-init-backups/[0-9]*-* && diff -u /root/vps-init-backups/<时间戳>/01-hardening.conf /etc/ssh/sshd_config.d/01-hardening.conf
```

## 13. 归档

- 找个地方记下：SSH 端口、用户名、放行了哪些端口（脚本版会在 `/root/vps-init-report.md` 里记下当前状态与完整 ufw 规则，手动版自己记，别丢了端口号）
- 云平台创建最终 Snapshot
