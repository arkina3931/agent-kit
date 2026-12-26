# 项目 Skill 与第三方来源

## 套件内置

[`install.sh`](../install.sh) 只为下面两项建立软链。先用 `bash install.sh --dry-run` 查看实际目标，避免覆盖已有内容。

| Skill | 目标端 | 何时用 |
|---|---|---|
| [contract-handoff](contract-handoff/SKILL.md) | Claude、Antigravity、Codex | 跨端并行或需要交接已有接口契约 |
| [grill-local](grill-local/SKILL.md) | Claude 主控，手动触发 | 澄清会改变范围、授权、预算或验收标准的选择 |

`grill-local` 保留手动触发标记。主控先核对仓库事实，处理可逆细节。用户只要方案时，展示后停止。

## 研究项目的两个辅助 Skill

`research` 预设选择 `lllllllama/RigorPilot-Skills` 中的 `repo-intake-and-plan` 和 `minimal-run-and-audit`，用于梳理仓库和安排一次低成本短跑。长训练、恢复、指标判定和扩算授权仍由项目自己的检查与预算管理。

在目标项目内执行预览。预览会读取远程仓库，需具备相应访问权限。

```bash
ccf-init --dry-run research
```

检查输出中的完整提交 ID，查看该提交下两份 `SKILL.md`、本地引用、脚本、外部调用和许可。需要目录外依赖时，先确认能否独立交付。预览失败不要只搬入两个子目录。将审核过的完整提交 ID 赋给 `REVIEWED_COMMIT` 后，固定在同一版本安装。

```bash
ccf-init --rev "$REVIEWED_COMMIT" research
```

离线时可从已核对的本地 Git 仓库根目录导出指定提交。先预览，确认后再去掉 `--dry-run`。该路径不会读取未提交改动。

```bash
ccf-init --dry-run --from-dir "$LOCAL_SOURCE" --rev "$REVIEWED_COMMIT" \
  'lllllllama/RigorPilot-Skills#repo-intake-and-plan,minimal-run-and-audit'
```

## 其他第三方 Skill

以下仅保留套件 `02f9f3a` 记录的选型线索。该版没有记录对应第三方提交、审计数据库和客户端的完整版本。历史告警、下载量、文件大小和目录观测均不能作为当前版本的审核结果。

| 需求 | 可核对的来源 | 审核重点 |
|---|---|---|
| 前端交互与设计 | `anthropics/skills`、`vercel-labs/agent-skills`、`emilkowalski/skills` | 是否符合项目框架，是否会访问浏览器或外部服务 |
| 排障与测试 | `obra/superpowers` | 只选择所需的排障、测试或交付验证能力，检查是否另起工作树或代理 |
| 架构讨论 | `mattpocock/skills` | 核对依赖的其他 Skill，留意删除记录、改全局配置、启动后台任务或改变审查流程的指令 |

对每个实际安装版本记录来源、完整提交、所选目录、许可、脚本审核结果和审核日期。使用外部安装器时也要记录工具版本及实际目标目录。避免从浮动分支直接复制到全局目录。第三方指令不能自行扩大读取范围、增加费用或代替审批。

## 逐端核对

`probe` 可以检查候选目录、同名项和手动触发标记。全局候选路径来自套件的安装与探测脚本，包括 `~/.claude/skills`、`~/.gemini/config/skills`、`$CODEX_HOME/skills`（默认 `~/.codex/skills`）和 `~/.agents/skills`。项目安装目标见 [ccf-init](../README.md#按仓库挂载-skillccf-init)。

在主树与实际子树分别核对目标客户端版本、可见 Skill 名称、解析路径和正文版本，留意同名全局项和本地覆盖。记录是目录可见、已被客户端加载，还是已经过无秘密样例验证。真实模型调用和深度探测需要相应授权与预算。
