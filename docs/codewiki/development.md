# 开发与演进

## 环境与命令

修改 `00-tui.sh` 或 `comfyui-tui.sh` 时，先编辑 `src/` 下对应模块并运行 `bash tools/build.sh` 生成根目录单文件入口；本地验证与 CI 门禁命令：

```bash
bash tools/build.sh && bash tools/build.sh --check    # 重新拼装并校验构建一致性
bash -n 00-tui.sh comfyui-tui.sh tunnel-tui.sh        # 语法检查
shellcheck -S warning 00-tui.sh comfyui-tui.sh tunnel-tui.sh  # 静态检查
bash tools/sync_check.sh                              # 必须输出「一致性 OK」
bash tests/run.sh                                     # 隔离打桩与 CLI 元信息回归测试
# 真机验收：Snapshot 保护的 VPS 上走全流程（改标准初始化或 UFW/SSH 行为时必须）
```

`.github/workflows/ci.yml` 在每次提交/PR 自动跑通 Ubuntu 环境上述检查与 Debian 12 容器包名冒烟（纯文档改动仅跑 `sync_check.sh`，跳过容器 apt 与全量测试但仍上报状态以满足 Ruleset）；推送 `v*.*.*` Tag 时由 `.github/workflows/release.yml` 校验版本并发布附带 `SHA256SUMS` 的 Release。

本地 Git 工作流可通过 `bash tools/install_hooks.sh` 一次启用 `tools/hooks/pre-push`、仓库级 `fetch.prune=true` 与 `pull.ff=only`：`pre-push` 会拦截直推 `main`，优先通过 WSL 加速执行 `tests/run.sh`（可用 `PRE_PUSH_NO_WSL=1` 关闭），自动查找 Windows `shellcheck.exe`，并在仅改文档/CI 配置时跳过耗时测试（可用 `PRE_PUSH_FULL=1` 强制全量）。开始新改动前建议先从同步后的 `main` 切出 `feat/...` / `fix/...` / `chore/...` 分支再提交。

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

- `set -euo pipefail` + `shopt -s inherit_errexit`（bash ≥ 4.4）+ `trap 'err_trap ...' ERR` 在进程级保持生效。
- **菜单动作必须经 `act` 调用**：它临时关闭 `-e` 与 ERR trap，让 TUI 在动作失败后存活。动作内每个危险步骤必须显式判错（`|| die_action "..."` 或 `if ! ...; then`），不能依赖 `set -e`。
- **`die` 只用于启动前置检查与输入中断**（进程已无法继续）；动作内失败用 `die_action`（打印原因 + 返回 1）。
- **命令替换不继承 errexit**：`$(ask_input ...)` 里的失败不传出来。这是已经修过的真实缺陷，别删 `inherit_errexit`。
- **`pipefail` 下的管道**：`sed ... | head -n 1` 在文件缺失或 head 早退（SIGPIPE，141）时返回非零。写法统一为 `|| true`，或先取全量输出再匹配（如 `ss -tln` 先取全量再 `grep`，避免 `grep -q` 早退）。
- **`return "$(...)"` 是陷阱**：命令替换输出为空时 `return` 报 `numeric argument required`（rc=2）。要返回状态码就分两步写：先 `flow_abort "..."`，再 `return 1`。
- **禁止把命令替换的输出当作唯一判据**：状态一律取原始输出再匹配，不在管道里提前 `exit`/`grep -q`。
- 面向终端输出用 `log`/`warn`/`die`/`die_action`；状态行读取系统实时值，不读缓存。
- 交互强制 TTY；不提供 `--yes` / 非交互开关。

## 工作区规范

- 根目录放入口脚本 `00-tui.sh`、`comfyui-tui.sh`、`tunnel-tui.sh`、`README.md`、`AGENTS.md`、`LICENSE`、仓库配置（`.gitignore`/`.gitattributes`）；其余进 `src/`、`tests/`、`docs/`、`comfyui-docs/`、`tools/`、`.github/`、`.omp/`。
- 脚手架（测试脚本、打桩环境、调试输出、提交草稿、中间产物）放 `.scratch/`（已 gitignore），交付前清空。
- 不往工作区外写文件；不删用户已有文件；不擅自提交、推送（推送前必须征得用户确认）。
- 交付时 `git status -sb` 应与 `origin/main` 同步，无未跟踪文件。

## 已知教训（踩过的坑）

| 坑 | 规则 |
|---|---|
| 命令替换不继承 errexit，`Ctrl-D` 写出空值行 | 保留 `shopt -s inherit_errexit`；`sync_check` 拦截漏加 |
| `act` 关闭了 errexit，动作内 `x="$(ask_input …)"` 的 `die` 只终止子 shell，赋值失败后流程带着空值继续（实测：打印"输入中断"却照常放行端口） | 动作内凡 `ask_input*` 赋值一律接 `|| { …; return }`；`inherit_errexit` 只在 `-e` 生效时兜底 |
| `set -o pipefail` 下 `sed \| head -n 1` 返回 141，报告都没生成 | 同类 helper 一律 `\|\| true`，或先取全量再匹配 |
| `sshd -T` 读端口的 SIGPIPE 竞态误判 | 先取全量输出再 `grep`，不用 `grep -q` 直连上游 |
| `return "$(f)"` 在 f 无输出时崩成 rc=2 | 分两步：先打印，再 `return 1` |
| 公共块曾独立演化出 9 个函数分歧（2026-09-23） | 单入口后不再存在；若将来重新拆文件必须重建一致性检查 |
| `BK_ROOT` 曾被漏定义，首跑被 `backup_file` 提前返回掩盖 | 常量在文件头统一定义，勿在函数内重新赋值 |
| 用 python/perl 程序化改多行 bash 块，产出字面 `\n`、控制字节、函数体截断 | 改脚本用逐块编辑；程序化操作后立刻 `bash -n` + `shellcheck` |
| Windows 环境：CRLF 会让 raw 脚本在 Linux 炸；python 读 git 输出默认 GBK | `.gitattributes` 强制 LF；subprocess 显式 `encoding='utf-8'` |
| 曾把脚手架写到工作区外（`E:/tmp`），并在根目录产生空目录 `E/` | 只写工作区内；发现杂项目录立即删 |
| 打桩测试里 `systemctl restart` 不改变 `sshd -T` 输出，会把"已达标短路"误判成失败 | 桩必须模拟真实语义：`sshd -T` 解析配置，不反映运行中的监听端口 |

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
| 2026-12-11 | 精简 CI 为 Ubuntu + Debian 12（移除 `macos-bash32` 及 Ruleset 对应必过项，新增纯文档变更快速通道）；`tests/run.sh` 并行执行；`pre-push` 支持 WSL 加速、Windows `shellcheck.exe` 探测与文档快速路径；`install_hooks.sh` 补仓库级 `fetch.prune`/`pull.ff` | 缩短本地推送与纯文档 PR 耗时，消除 Ruleset 与工作流隐性卡点 |


## 文档职责

| 文件 | 读者 | 内容 |
|---|---|---|
| `README.md` | 使用者 | 入口命令、主菜单、各功能菜单、检查点 |
| `docs/tutorial.md` | 想理解每条命令的人 | 手动等价做法 |
| `docs/codewiki/*` | 维护者 | 基础脚本的业务边界、架构、功能、开发流程、术语 |
| `comfyui-docs/*` | 维护者 | ComfyUI 入口的业务边界、架构、功能、开发流程、专属术语 |
| `docs/adr/*` | 维护者 | 决策与已否方案 |
| `AGENTS.md` | AI 代理 | 操作约束与硬规则（不含知识正文） |
