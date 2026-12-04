## 变更摘要

<!-- 简述本次改动的目的与影响范围（如 00-tui.sh / comfyui-tui.sh / tunnel-tui.sh / docs） -->

## 合并前自检

- [ ] 修改入口逻辑时已只改 `src/` 并重新生成构建产物（`bash tools/build.sh --check` 通过）
- [ ] 已通过语法与静态检查（`bash -n` 与 `shellcheck -S warning`）
- [ ] 已通过一致性检查（`bash tools/sync_check.sh` 输出 `=== 一致性 OK ===`）
- [ ] 已通过本地隔离打桩测试（`bash tests/run.sh`）
- [ ] 如涉及菜单/行为/架构变化，已同批更新 `README.md` 与 `docs/codewiki/`（或 `comfyui-docs/codewiki/`）
- [ ] 工作区干净，无 `.scratch/` 或其他临时文件残留
- [ ] 若涉及 SSH / UFW / 驱动等核心变更：已记录或待安排真机验收
