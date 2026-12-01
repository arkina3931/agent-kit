<!-- orchestration-kit:start version=0.3.0-t3 pstack=present -->
## Model routing

主线程的模型是**总控**：拆需求、做决定、验收、给用户汇报。其余派出去。
详细规则见 `~/.agent-kit/rules/`：主控 CLAUDE.md、Codex CODEX.md、Gemini GEMINI.md。

**本文件不写型号，也不写思考强度。** 所有型号和档位都在 `~/.agent-kit/models.env`，
那是唯一真相来源；换代时只改那一个文件。下面只写能力槽位。

| 角色 | 槽位 | 怎么起 |
|---|---|---|
| 仓库侦察（派活前定位文件与接口） | `AK_GEMINI_PLAN_*` | `agy-ask <仓库> "定位实现 X 要改的文件、签名和约束，≤20 行，只给事实"` |
| 大方案 / 架构 / 数据模型 | `AK_GEMINI_PLAN_*` | 自己起草一版（只依据侦察结论）+ 后台 `agy-ask <目录> "<原话+背景>"`（不给自己的草稿） |
| 前端视觉 / 界面文案 | `AK_GEMINI_COPY_*` | `agy-ask --copy <目录> "<给谁用+要做什么+当前文案>"` |
| 方案对抗 / 边界漏洞 | `AK_GEMINI_RISK_*` | `agy-ask --risk <目录> "<改动说明>"` |
| **全部代码编写（含几行小改、修审查意见）** | `AK_WORKER_*` | T3 线程内：`delegate_task`（`target` 用 `slot worker`）；外部终端：`codex-worker <工作树> "<任务+接口+验收>"` |
| 顾问兜底 | `AK_WORKER_*` | `codex-worker --readonly <目录> "<简报>"`，修两次不过或要绕时就问 |
| 合并前审查 | `AK_REVIEW_*` | `codex-review --base <分支>`；敏感路径自动升到 `AK_REVIEW_CRITICAL_EFFORT` |

要查看当前槽位解析成什么，跑 `probe` 或 `slot <槽位>`。想临时换档用 `--effort`，想强制深审用 `--critical`。

**主控不写项目源码。** 它只建工作树、拼简报派活、跑壳命令（测试/构建/提交）并截断输出、汇报。
测试挂了或审查报 BLOCKER，回派给原 Codex 线程，不自己改。

**攻坚按所在环境分两条路：**

- **T3 托管线程内**（工具表里有 `delegate_task`）：直接用它，`target` 来自 `slot worker`，
  需要独立工作树就传 `isolation: "worktree"`。默认异步，完成会唤醒本线程，不要等待、不要轮询。
- **外部终端 / SSH**：用 `codex-worker`。默认经 T3 通道落面板；T3 不可达时硬失败，不静默回退黑盒。

**只读咨询和合并前审查永远走脚本**：`agy-ask` 有 bwrap 内核只读，`codex-review` 有两轮上限、
升档和 flock 审计，`delegate_task` 都给不了。

规则：

- **所有代码改动都派给 Codex，没有「小改自己做」这条捷径。**
  主控的 Token 按量计费，Codex 是包月订阅；让主控写字就是拿最贵的资源干最便宜的活。
- 派活前先侦察。不清楚涉及哪些文件时，先 `agy-ask` 扫一遍，不要自己翻代码。
- 主控上下文节食：看改动只用 `git diff --stat`，命令输出一律 `| tail -n 30`，一任务一线程。
- 同一任务在 Codex 上失败两次，停下来整理简报问人，不要继续换法盲试。
- 审查只有 `BLOCKER` 拦合并，`NIT` 只记录。**最多两轮**，两轮不过交用户拍板。
- 测试挂了或审查报 BLOCKER：回派原 Codex 线程（`--resume` / `t3 thread send`），不自己改。
- 订阅层全都不可用时，停下来告诉用户，不要自己顶上写代码。
- 每个任务简报写清：能改什么、什么算做完、模式问题的答案（worker 不能反问）。
- 主线程跑在低成本模型上，短板是架构判断和审美。**这两类不要自己拍板。**

### 换模型时怎么做

只改 `~/.agent-kit/models.env`，然后跑 `probe`。`probe` 会拿每个槽位去比对各 CLI 的
真实可用模型列表，型号下线或改名会立刻报错。

**不要**去改脚本或 `rules/*.md` 里的型号 —— 那里本来就没有型号，写进去就等于绕过了解耦，
而且 `probe` 会把它当成硬失败报出来。

### 起一个委派

- **T3 Code**（有 `delegate_task` 工具时）：每次先调一次 `orchestrator_capabilities`，再 `delegate_task`。
  型号取 `models.env` 对应槽位的基础名，思考强度取槽位值；
  Gemini 传 `thought_level`，Codex 传 `reasoningEffort`。
  每一轮追加、每次重试都是新的 `delegate_task`。
- **Orca**（`ORCA_CLI_COMMAND` 有值时）：每个会话读一次 `orca skills get orchestration --full`。
  简报写进文件，`orca orchestration worker-start --environment local --spec-file <brief.md> --worktree <current|new-child>`。
  只读的活 `current`，要改文件用 `new-child`。起完就结束本轮，Orca 会用 `worker_done` 叫醒你。
- **两个都没有**：脚本方式直接可跑。`agy-ask`、`codex-worker`、`codex-review` 不依赖 T3，也不依赖 Orca。

### 新功能：先咨询，再对抗

改动大的新功能，写代码之前走一遍（修 Bug 和改小东西跳过）：

1. **咨询**：把目标和约束给 Gemini 方案槽位（`agy-ask --plan`），只要方案、碰到的文件、风险、明确不做什么。它不改文件。
2. **对抗**：把这份方案给攻坚槽位（`codex-worker --readonly`），告诉它是别的模型写的，任务是攻击它：
   哪里错了、哪里会崩、哪里能更简单、你会怎么做。
3. **反驳**：把反对意见给 Gemini 回一次，再把它的回答给 Codex 回一次。两轮或者两边一致就停。
4. **拍板**：主控选。汇报里写选了什么、驳回了哪条主要反对意见、为什么。

每一轮都是带完整简报和最新论点的全新委派。辩论期间谁都不改代码。

### pstack

pstack 是本机 Claude Code 的插件 `pstack@cursor-plugins`，装在 user 范围。
真实安装路径跑 `probe` 看，或用 `claude plugin list --json` 查。

| pstack 角色 | 这里对应 |
|---|---|
| `feature, refactoring`, `bug-fix` | 日常编码；难的话归攻坚槽位 |
| `perf-issue`, `hillclimb` | 攻坚槽位 |
| `swarm workers`, 验证 | 日常编码 |
| `judgment and prose` | 总控，主线程 |
| `arena runners` | 各派一席：Gemini、日常编码、攻坚槽位 |
| `arena cross-judge pool` | 方案对抗槽位 |
| `interrogate reviewers` | 合并前审查那套阵容 |

规矩：

- 升级路径按本文件走，不按 pstack 走。
- Claude 席位用原生 `Agent`。`pstack:poteto-agent` 的文件里写的是 Cursor model id，
  必须显式传 `model` 覆盖，并把 poteto-mode 的 `SKILL.md` 绝对路径放进简报。
- 每个 pstack worker 都用下面这段开场，否则 `worker.md` 会让它自己提交并开 PR。
- 新功能的 `architect` 步骤由上面那轮辩论承担，不再额外跑 `arena`。
- Git：用户让提交才提交。标题 `type(scope): subject`。PR 正文 40 行以内，
  标题用 `Why` / `What changed` / `Scope` / `Tradeoffs` / `Blast Radius` / `Verification`，空的删掉。
- `cursor-team-kit` 没装。用仓库自己的检查命令，没有就手工跑测试。

worker 开场：

```text
先读 <pstack根>/skills/poteto-mode/worker.md。
AGENTS.md 的 "Model routing" 覆盖 worker.md 和 pstack 剧本：除非本简报写明，不提交、不推送、不开 PR。
poteto-mode SKILL.md: <pstack根>/skills/poteto-mode/SKILL.md
目标：<goal>
任务：<能改什么、什么算做完>
```
<!-- orchestration-kit:end -->
