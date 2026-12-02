<!-- agent-kit:start version=0.6.0-skills pstack=present -->
## Model routing

主线程的模型是**总控**：拆需求、做决定、验收、给用户汇报。其余派出去。
详细规则在本仓库的 `AGENTS.md` / `GEMINI.md` / `CLAUDE.md` 标记块里；源文件在
`~/.agent-kit/rules/`，由 `project-init` 注入。

**本文件不写型号，也不写思考强度。** 所有型号和档位都在 `~/.agent-kit/models.env`，
那是唯一真相来源；换代时只改那一个文件。下面只写能力槽位。

| 角色 | 槽位 | 怎么起 |
|---|---|---|
| 仓库侦察（派活前定位文件与接口） | `AK_GEMINI_PLAN_*` | `agy-ask --recon <仓库> "定位实现 X 要改的文件、签名和约束，≤20 行"` |
| 大方案 / 架构 / 数据模型 | `AK_GEMINI_PLAN_*` | 自己起草一版（只依据侦察结论）+ 后台 `agy-ask <目录> "<原话+背景>"`（不给自己的草稿） |
| 前端视觉 / 界面文案 | `AK_GEMINI_COPY_*` | `agy-ask --copy <目录> "<给谁用+要做什么+当前文案>"` |
| 方案对抗 / 边界漏洞 | `AK_GEMINI_RISK_*` | `agy-ask --risk <目录> "<改动说明>"` |
| **前端代码编写（页面/组件/样式/交互）** | `AK_FRONTEND_*` | Orca 会话内：`orca-worker --frontend "<前端简报+可写目录+构建验收>"` |
| **后端 / 算法 / 排错代码编写** | `AK_WORKER_*` | Orca 会话内：`orca-worker "<任务+接口+验收>"`；外部终端：`codex-worker <工作树> "<任务>"` |
| 顾问兜底 | `AK_WORKER_*` | `codex-worker --readonly <目录> "<简报>"`，修两次不过或要绕时就问 |
| 合并前审查 | `AK_REVIEW_*` | `codex-review --base <分支>`；前后端一视同仁；敏感路径自动升到 `AK_REVIEW_CRITICAL_EFFORT` |

要查看当前槽位解析成什么，跑 `probe` 或 `slot <槽位>`。想临时换档用 `--effort`，想强制深审用 `--critical`。

**主控不写项目源码。** 它只建工作区、拼简报派活、跑壳命令（测试/构建/提交）并截断输出、汇报。
测试挂了或审查报 BLOCKER，回派给原来那个 worker（前端回 Antigravity，后端回 Codex），不自己改。

**按所在环境分两条路：**

- **Orca 会话内**（`ORCA_CLI_COMMAND` 非空）：用 `orca-worker`。默认 `new-child` 新建由 Orca 纳管的
  工作树与终端，Diff 面板和人工接管都在；跑完 Orca 唤醒主控，不要轮询。
  前端加 `--frontend`。
- **外部终端 / SSH**：用 `codex-worker`。运行时不可达时硬失败，不静默回退黑盒。

**全栈并行三条硬护栏：**

1. 先冻契约（接口类型、错误码、空状态、目录白名单、验收命令）再双开 worker；
   按 `contract-handoff` Skill 的模板写，两方都不得私自改契约。
2. 简报写明各自可写目录：前端只许前端目录，后端只许后端目录。
3. `agy-ask` 保持只读沙箱不动；写前端只走 `orca-worker --frontend`。

**只读咨询和合并前审查永远走脚本**：`agy-ask` 有 bwrap 内核只读，`codex-worker --readonly` 有
`codex exec -s read-only`，`codex-review` 有两轮上限、升档和 flock 审计。Orca worker 都没有。

规则：

- **所有代码改动都派给订阅层，没有「小改自己做」这条捷径。**
  主控的 Token 按量计费，Codex 与 Gemini 是包月订阅；让主控写字就是拿最贵的资源干最便宜的活。
- 派活前先侦察。不清楚涉及哪些文件时，先 `agy-ask --recon` 扫一遍，不要自己翻代码。
- 主控上下文节食：看改动只用 `git diff --stat`，命令输出一律 `| tail -n 30`，一任务一线程。
- 同一任务在同一个 worker 上失败两次，停下来整理简报问人，不要继续换法盲试。
  前端连续两次不过时，先 `codex-worker --readonly` 会诊，再决定是否升级给 Codex。
- 审查只有 `BLOCKER` 拦合并，`NIT` 只记录。**最多两轮**，两轮不过交用户拍板。
- 测试挂了或审查报 BLOCKER：回派原 worker（`orca-worker --resume` / `codex-worker --resume`）。
- 订阅层全都不可用时，停下来告诉用户，不要自己顶上写代码。
- 每个任务简报写清：能改什么、什么算做完、模式问题的答案（worker 不能反问）。
- 主线程跑在低成本模型上，短板是架构判断和审美。**这两类不要自己拍板。**
- **不私自合并或删除 Orca 工作树**：合并、`orca worktree rm` 由用户在 Orca 面板确认。

### 换模型时怎么做

只改 `~/.agent-kit/models.env`，然后跑 `probe`。`probe` 会拿每个槽位去比对各 CLI 的
真实可用模型列表，型号下线或改名会立刻报错。

**不要**去改脚本或 `rules/*.md` 里的型号 —— 那里本来就没有型号，写进去就等于绕过了解耦，
而且 `probe` 会把它当成硬失败报出来。

### 起一个委派

- **Orca**（`ORCA_CLI_COMMAND` 有值时，Orca 托管终端自动注入）：用 `orca-worker`。
  它从 `models.env` 取型号与档位，写简报进 `~/.agent-kit/state/orca/`，调用
  `orca orchestration worker-start --environment local --spec-file <brief> --worktree new-child --name <n> --agent <id> --model <m> --effort <e>`。
  起完就结束本轮，Orca 用 `worker_done` 叫醒你。
  追加 `orca-worker --resume <dispatch>`；读取 `orca-worker --read --dispatch`。
- **外部终端 / SSH**（没有 `ORCA_CLI_COMMAND`）：用 `codex-worker <工作树> "<任务>"`。
- 两条路都不需要手拼型号：`orca-worker` 和 `codex-worker` 都从 `models.env` 读。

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
| `feature, refactoring`, `bug-fix` | 纯前端 → 前端槽位（Antigravity）；其余 → 攻坚槽位（Codex） |
| `perf-issue`, `hillclimb` | 攻坚槽位 |
| `swarm workers`, 验证 | 按目录分：前端部分归前端槽位，其余归攻坚槽位 |
| `judgment and prose` | 总控，主线程 |
| `arena runners` | 各派一席：Gemini、Codex、另一个 Codex |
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
<!-- agent-kit:end -->
