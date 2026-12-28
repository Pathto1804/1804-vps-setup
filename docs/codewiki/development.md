# 开发与演进

## 环境与工作流

本地构建与全量校验命令统一见根目录 `AGENTS.md`「常用命令」（修改 `00-tui.sh`/`comfyui-tui.sh` 必须编辑 `src/` 后执行 `bash tools/build.sh`）；`bash tools/sync_check.sh --full` 串联 `--check`、`bash -n`、`shellcheck` 与 `tests/run.sh`。

- `.github/workflows/ci.yml`：Ubuntu 全量门禁 + Debian 12 容器包名冒烟（纯文档改动走快速通道）；`.github/workflows/release.yml`：`v*.*.*` Tag 校验与 `SHA256SUMS` 发布。
- `bash tools/install_hooks.sh`：启用 `tools/hooks/pre-push`（拦截直推 `main`、WSL 跑 `tests/run.sh`、纯文档跳过耗时测试）及 `fetch.prune`/`pull.ff=only`。
- 工作区与 `.scratch/` 纪律见 `AGENTS.md`「工作区规范」。

## 改动类型与必须动作

| 改动 | 必须做的 |
|---|---|
| 任何代码改动 | 对应脚本 `bash -n` + `shellcheck -S warning` + `sync_check` |
| 增加/删除 `BASE` 或 `TOOLS_EXTRA_DEFAULT` 项 | 同步 `README.md` 与 `docs/tutorial.md` 的清单 → `sync_check` 会比对 |
| 改主菜单编号、子菜单项 | 同步 `README.md`、`docs/codewiki/features.md`、`docs/tutorial.md` 的对应引用 |
| 改 `ssh_harden` / `ufw_precheck` / 闸门 | 必须真机全链路：两次闸门 + 新终端密钥登录 + 终检全绿 |
| 改标准初始化的步骤顺序或停点 | 同步 `features.md` 的顺序表与 README「标准初始化」表 |
| 改状态来源（新增/替换探测命令） | 同步 `architecture.md` 的状态来源表 |
| 重新引入任何项目私有状态文件 | 不允许。`sync_check` 会拦截 `/root/.vps-init.conf` 引用；要改这条约束先写 ADR |
| 新架构决策 | 新建 `docs/adr/000N-*.md`，把被取代的旧 ADR 状态改为「已被 ADR-000N 取代」，再回填 `architecture.md` 结论段 |
| 改 ComfyUI 脚本 | 同步 `comfyui-docs/codewiki/features.md`/`architecture.md`、根 README、`comfyui-docs/README.md`；验收见 `comfyui-docs/codewiki/development.md` |
| 增删或重命名 `.github/workflows/ci.yml` job | 同步更新 GitHub Ruleset `28780340` 的 `required_status_checks`（不能靠 `paths-ignore` 跳过，否则会被 Ruleset 永久卡住） |

## 编码约定

- `set -euo pipefail` + `shopt -s inherit_errexit`（bash ≥ 4.4）+ `trap 'err_trap ...' ERR` 进程级生效；菜单动作必须经 `act` 调用并显式判错（`|| die_action` / `if !`），`die` 仅用于启动前置检查与 EOF 中断。
- `pipefail` 下防 SIGPIPE：管道取首行须加 `|| true` 或先存全量输出再 `grep`；禁止 `return "$(...)"`（应先打印再 `return 1`）。
- 交互强制 TTY，状态行只读实时原生值，面向终端输出用 `log`/`warn`/`die`/`die_action`。

## 已知教训

详见 `AGENTS.md`「已知教训」与下方专项记录：
- `act` 关闭 `-e` 后，`x="$(ask_input …)"` 仍须接 `|| { …; return; }`，否则子 shell `die` 后主流程会带空值继续。
- `BK_ROOT` 与默认常量须在文件头统一定义；禁止在函数内重赋值或把命令替换唯一输出当作成功判据。

## 演进记录

| 日期 | 变化 | 影响 |
|---|---|---|
| 2026-09-22 | 初版：自包含 + 幂等 + 交互闸门 | — |
| 2026-09-23 | 公共块统一 + `sync_check`；随机端口/密码；兼容厂商随机 SSH 端口 | 一致性从人肉同步变为工具校验 |
| 2026-09-25 | `04` 改菜单式；新增日常维护章节 | 用户不再需要记 `ufw`/`sshd` 子命令 |
| 2026-09-26 | `08-swap` 纳入仓库；`sync_check` 增加变量与包清单检查 | 比对范围扩到 `08` |
| 2026-09-29 | `05`/`06`/`07` 改菜单式；fail2ban 端口 fail-closed；修 `inherit_errexit` 缺陷 | 菜单成为标准形态；静默失效被前移成硬失败 |
| 2026-10-06 | `01+02` → `01-base.sh`，`05+06` → `05-ufw-ssh.sh` | 公共块拷贝 8 → 6（ADR-0002） |
| 2026-10-07 | 支持矩阵改为 Debian 优先 | 验收基线固定为 Debian 12 |
| 2026-11-12 | README 增加 Git 本地执行可选方案 | 交付形态增加，架构不变 |
| 2026-11-12 | 交互层统一（`ask_menu`/`ui_*`）；`05`/`07` 首次运行不再自动写 | 交互契约写入 `terms.md` |
| 2026-11-12 | 备份目录保留策略（`BK_KEEP`=20、内容相同复用、`bk_prune`） | 目标机不再产生散落文件 |
| 2026-11-12 | `CONTEXT.md` 退役，知识迁入 `docs/codewiki/` | 单一知识入口 |
| 2026-11-15 | y/n 提示统一为 `[y/n]（回车=是/否）`（删掉 `swap_confirm`，输入大小写都认）；提示后缀统一为四种口径；首次启用 ufw 改问 80/443 + 额外端口；标准初始化第 7 步改自动创建 swap；BBR 段改只读并移除内置参数集 | 交互显示与输入行为收敛到 `ask_yesno`；脚本不再写 `/etc/sysctl.d/99-bbr.conf` |
| 2026-11-16 | 七个步骤脚本合并为单入口 `00-tui.sh`；删除私有 conf，状态改读原生来源；新增主菜单 `0` 标准初始化；`sync_check` 收缩为入口/关键行/包清单/私有状态四项 | ADR-0001、ADR-0002 被 ADR-0003 取代；失去历史旧端口自动推断 |
| 2026-11-27 | 新增 ComfyUI 第二入口 `comfyui-tui.sh`、`comfyui-docs/` 双文档树与 ADR-0004；`sync_check` 扩展为双入口 | 基础脚本的单入口与 Debian 一等约束限定 `00-tui.sh`；仓库新增第二入口 |
| 2026-11-28 | 源码拆分为 `src/` + `tools/build.sh` 单文件构建，新增 `tests/` 打桩测试与 GitHub Actions CI（ADR-0005）；新增本地 SSH 隧道入口 `tunnel-tui.sh`（ADR-0006） | 消除双端原语手工同步；根目录入口增至三个 |
| 2026-12-01 | 新增 MIT `LICENSE`；三入口引入统一 `APP_VERSION` 与免 root/TTY 的 `--version`/`--help`；CI 增设 macOS Bash 3.2 与 Debian 12 容器门禁，新增 Tag Release + `SHA256SUMS` 流水线 | 完成开源合规、可信版本分发与跨平台 CI 闭环 |
| 2026-12-11 | 精简 CI/pre-push（文档快通道、并行测试）；repo 瘦身（提取 `src/lib/` 共享原语、`sync_check --full`、精简三入口与测试夹具） | 交付体积净减 >=30%，行为与测试全绿 |
| 2026-12-18 | 统一纯 ASCII 盒框/高危闸门/Diff 着色/分页与主菜单待办联动；打通标准初始化断点（`+`/`-` 包名、`journald` 100M、重启续跑、可选 NTP/主机名、fail2ban `--quick`）与 SSH 键盘交互关闭/Docker 警示；补齐三档终检、`~/.ssh/config`、GitHub 公钥（含 `sk-`）、ARM64 探测、安全审计与 4 类白名单受控恢复 | `00-tui.sh` 交互体验、安全基线与运维闭环增强，全量测试与校验扩展 |
| 2026-12-19 | 新增 [ADR-0007](../adr/0007-native-bbr-and-docker-official.md)：模块 `8` 移除第三方 BBR 引流并改为受控原生两行 BBR 开关及只读 DNS/出站优先级验证；模块 `2` 项 `7` 新增 Docker 官方 APT 仓库安装路径与 `/etc/docker/daemon.json` 日志轮转配置（均含失败自动回滚） | 信任面收敛、海外 Docker 零第三方脚本安装、防容器日志撑爆根分区 |
| 2026-12-19 | 补齐运行时互斥锁、进程替换脚本名兜底、按目标文件保留备份元数据与审计日志；强化防锁死、sudoers 与删户安全；完善 Debian/Ubuntu 兼容、自动更新清理与 fail2ban drop-in；收敛为原生两行 BBR 与 Docker 官方 APT 源/日志轮转；新增标准初始化 9 步只读预览、重启续跑动态适配 `raw`/`local`、待升级计数内存缓存与刷新、终检红/黄项快捷跳转复检、扩展受控恢复白名单（统一 `fw_do_restore`、含 `01-hardening.conf`/`hosts`/`20auto-upgrades`/`51unattended-upgrades-1804`/`99-bbr.conf`/`daemon.json` 及 `.N` 后缀）、5 模式服务日志含 `-f` 信号隔离、动态核心服务审计、报告 `0600` 原子写与覆写前基线漂移对比 | Day-2 运维闭环、受控恢复统一化与安全审计完善，隔离回归测试同步扩展 |
| 2026-12-27 | 优化标准初始化默认流程文字观感、步骤完成回执与交互顺畅度（第 1 步先确认 Snapshot 再独立框询问换源） | 交互体验与提示层次统一 |
| 2026-12-27 | 精简菜单 `2` 项 `7` Docker 为 3 项标签前置入口，LinuxMirrors 改为无参原生交互执行（[ADR-0007](../adr/0007-native-bbr-and-docker-official.md) 增补修订） | 避免硬编码上游参数失配，保留 UFW 复查与防火墙提醒 |

## 文档职责

详见 `AGENTS.md`「文档结构」；`README.md` 面向使用者，`docs/tutorial.md` 为手动等价教程，`docs/codewiki/*` 与 `comfyui-docs/*` 为维护者知识库，`docs/adr/*` 记录决策与被否方案。
