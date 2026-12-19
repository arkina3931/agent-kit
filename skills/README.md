# 私有 Skill 与第三方 Skill

## 本套件自带的

| 目录 | 装到哪 | 作用 |
|---|---|---|
| `contract-handoff/` | Claude、Gemini、Codex 三端 | 前后端并行前冻结接口契约的单一模板 |
| `grill-local/` | Claude 一端（手动触发） | 动工前只拷问方向/授权/不可逆/预算决策；契约字段另走 `contract-handoff` |

`install.sh` 会把它们软链出去，源码只有这一份。

研究预设里装的两个外部 Skill（`repo-intake-and-plan`、`minimal-run-and-audit`）只当辅助：它们依赖的说明/引用可能超出单个 Skill 目录，安装前要核对固定提交、相对引用和附带脚本是否都在包内，不能凭「装了两个目录」就认定完整研究流程可用。长训练、恢复与科学判定仍由项目自己的检查和预算控制。

`grill-local` 只装主控：它要跟用户来回对话，而 worker 的规矩是「`ask` 完就结束本轮」，
装到 Codex 上会直接打架。它带 `disable-model-invocation: true`，只能手动触发。

它是 `mattpocock` 的 `grilling` 的本地变体：把原版「dispatch sub-agent 去 filesystem 找事实」
换成走 `agy-ask --recon`，既接进现有侦察链路，也不引入那条第三方内容暴露的审计告警。
原版 `grilling` / `grill-me` / `grill-with-docs` 因此都不装（见下方不装名单）。

## 第三方 Skill 装法

原则：**只装到它该待的端**。Claude Code 是极薄主控，不装编码、框架、Git 流程类 Skill；
只读顾问态（`agy-ask`）用 `--disable-slash-commands` 禁止 Skill 展开与斜杠命令，
但元信息仍在上下文里，不是零成本。

### 两条路：`npx skills add` 或手工复制

`npx skills add` 会跑 skills.sh 的 Snyk 审计并在安装前把风险打出来，比手工复制多一层检查，
但**它的 `-a` 目标目录和本套件的目录不是一回事**（见下），所以装完往往还要搬一次。
手工复制快，但审计得自己看。两条路的共同前提：

- **先打开 SKILL.md 读一遍再装。** 确认里面没有自动建分支、合并、删用户文件、
  写目录外文件、自动装依赖的指令。审计报 CRITICAL 的一律不装。
- **Node ≥ 22.20。** `skills` CLI 从 1.6.0 起硬要求这个版本，低于它连 `--help` 都跑不起来
  （`fs/promises` 没有 `glob` 导出）。

### `-a` 指向的目录与本套件的目录不一致

`npx skills add -a <agent> -g` 写到哪，是从 CLI 的 agent 注册表里读出来的，和本套件用的目录不同：

| `-a` | CLI 全局目录 | 本套件实际读的目录 | 结果 |
|---|---|---|---|
| `claude-code` | `~/.claude/skills` | 同左 | ✅ 一致 |
| `codex` | `~/.agents/skills`（**共享目录**） | `~/.codex/skills` | ⚠️ 装完要搬，否则 AGY 也会看到 |
| `antigravity` / `antigravity-cli` | `~/.gemini/antigravity/skills` | `~/.gemini/config/skills` | ❌ `agy` 完全看不到 |

`~/.agents/skills` 是 AGY 和 Codex 共用的加载路径（`probe` 把两边合并去重统计）。
后端类 Skill 装到那里等于让前端 worker 也加载后端架构规范，所以装完要 `mv` 到 `~/.codex/skills/`。

`antigravity` 那条更要注意：目录根本不存在，装完不报错但 `agy` 读不到，只能手工复制到
`~/.gemini/config/skills/`。

### AGY（前端实现 + 只读军师）

```bash
TMP="$(mktemp -d)"
git clone --depth 1 --filter=blob:none --sparse https://github.com/anthropics/skills.git "$TMP/anthropic"
git -C "$TMP/anthropic" sparse-checkout set skills/frontend-design
git clone --depth 1 --filter=blob:none --sparse https://github.com/vercel-labs/agent-skills.git "$TMP/vercel"
git -C "$TMP/vercel" sparse-checkout set skills/react-best-practices skills/web-design-guidelines

cp -a "$TMP/anthropic/skills/frontend-design" "$HOME/.gemini/config/skills/"
cp -a "$TMP/vercel/skills/react-best-practices" "$HOME/.gemini/config/skills/vercel-react-best-practices"
cp -a "$TMP/vercel/skills/web-design-guidelines" "$HOME/.gemini/config/skills/"
```

交互手感与微交互动画加一个 `emil-design-eng`（`emilkowalski/skills`，作者是 Sonner / Vaul 的作者）：

```bash
TMP="$(mktemp -d)"; cd "$TMP"
npx skills add https://github.com/emilkowalski/skills --skill emil-design-eng -a claude-code -y
cp -a "$TMP/.claude/skills/emil-design-eng" "$HOME/.gemini/config/skills/"
```

先装到临时目录再复制，是为了绕开 `-a antigravity` 那个错位的目录。这个 Skill 是单个 28 KB
的 SKILL.md，无脚本、无外部依赖、没有 `disable-model-invocation`，所以它能被模型自动触发。

- React 项目装 `vercel-react-best-practices`；Vue 项目换成对应的 Vue 规范，不要留 React 版。
- 可选：`vercel-composition-patterns`（组件布尔 props 爆炸）、`webapp-testing`（Playwright 实测）。

### Codex（后端 + 全代码审查）

从 `obra/superpowers` 只取三件：

```bash
TMP="$(mktemp -d)"
git clone --depth 1 https://github.com/obra/superpowers.git "$TMP/superpowers"
for s in systematic-debugging test-driven-development verification-before-completion; do
  cp -a "$TMP/superpowers/skills/$s" "$HOME/.codex/skills/"
done
```

本机 Codex 的插件缓存里也有一份同样的目录（`~/.codex/.tmp/plugins/plugins/superpowers/skills/`），
不想联网时可以从那里复制，内容以缓存版本为准。

架构防退化再补一个 `codebase-design`（深模块 / 接口深度 / seam 的共同词汇表）：

```bash
TMP="$(mktemp -d)"; cd "$TMP"
npx skills add https://github.com/mattpocock/skills --skill codebase-design -a codex -y
mv "$HOME/.agents/skills/codebase-design" "$HOME/.codex/skills/"
```

**装完必须 `mv`。** `-a codex` 写的是 `~/.agents/skills`（AGY 与 Codex 的共享路径），
后端架构规范装在那里会被前端 worker 一起加载。搬完之后 `~/.agents/skills` 只留
`orchestration` 这类三端通用的东西。

#### 明确不装的 mattpocock 条目

| Skill | 为什么不装 |
|---|---|
| `resolving-merge-conflicts` | **已归档**。v1.3.0 起从插件移除，仓库里只剩 `docs/engineering/` 下的说明页，开头写「Nothing replaces it」。skills.sh 上的 55 万安装是历史存量，装不到东西。冲突交给 Codex，按 `rules/CLAUDE.md` 派活。 |
| `domain-modeling` | Snyk 判 **CRITICAL**：`ADR-FORMAT.md` 指示 agent「delete the old ADR」「delete any ADR that fails the bar」，**不询问用户**。与本套件「删除不可逆数据先请用户批准」直接冲突。 |
| `grilling` / `grill-me` / `grill-with-docs` | **位置不对，不是风险高。** `grilling` 全文 31 行无网络无删除指令，W011 只是对第 28 行「dispatch a sub-agent 去 filesystem 找事实」的通用静态告警。真问题是它要求「逐轮提问、等用户回答、确认后才动工」，而 `rules/CODEX.md` 规定 worker 必须「不轮询、不等待，`ask` 完结束本轮」—— 装到 Codex 会直接打架。同时 `grill-me` / `grill-with-docs` 正文只有一行 `Call the Skill tool with "grilling".`，**装它们而不装 `grilling` 等于装死指针**。需求对齐改由本套件的 `grill-local` 承担（只装主控）。 |
| `improve-codebase-architecture` | 5.9 KB 的编排壳，正文要求 `xdg-open` 起浏览器写 HTML 报告、spawn 子代理，还依赖上面那个 `domain-modeling` 和 `grilling`。深模块的词汇表已经由 `codebase-design` 提供，不需要这层壳。 |
| `handoff` / `claude-handoff` | `claude-handoff` 会 `claude --bg` 起后台 agent，与 Orca 的 worker 托管抢活。跨窗口交接用 Orca 的 `orca-worker --resume` / `--read`。 |
| `git-guardrails-claude-code` | 拦 `git push` / `reset --hard` / `clean -f` / `branch -D`；本套件里提交/推送只在用户明确授权后由主控执行，这类钩子语义重叠且容易挡掉已授权操作，还写 `~/.claude/settings.json`，与「规则按仓库注入」相反。 |
| `code-review` | 双轴并行子代理，依赖 issue tracker 和 `/setup-matt-pocock-skills`。与 `codex-review` 的 BLOCKER/NIT 两级 + 两轮上限 + 敏感路径升档是两套判据，同时装着会出两份互不相通的结论，并把刹车绕开。 |

许可：`frontend-design` 是 Apache-2.0；`superpowers` 是 MIT；
Vercel 的 React 与 composition 两个 Skill 在 frontmatter 里标明 MIT。

**不要装**：`using-superpowers`（全局钩子会劫持流程）、`using-git-worktrees`、
`finishing-a-development-branch`、`subagent-driven-development`、`dispatching-parallel-agents`
——它们会和 Orca 的工作树、分支和合并权打架。

### Claude Code（极薄主控）

除 `orchestration`、`contract-handoff` 和手动触发的 `grill-local` 外不装。编码、框架、Git 流程类 Skill
会让主控自己动手写代码或私建工作树，既烧 Token 又绕开 Orca。

## 装完检查

```bash
probe
```

「Skill 可见性」一节会统计三端数量并列出风险名单。它只报警告，不判失败。

计数分成两类，形如 `claude=4(+1 manual)`：

| 类别 | 判据 | 成本 | 阈值 |
|---|---|---|---|
| 自动触发类 | frontmatter 里**没有** `disable-model-invocation: true` | 元信息常驻上下文，每轮都在花 Token | 主控超过 **3** 个就 warn（只告警，不判失败） |
| 手动触发类（`+N manual`） | 有 `disable-model-invocation: true` | 只有你敲斜杠或明确指令时才发生 | 不设阈值 |

这个区分是必须的：手动类模型不会自己触发，多放几个不改变日常成本，用总数去卡阈值
会把「想用的时候才用」的 Skill 误判成常驻负担。`grill-local` 是手动类；
`contract-handoff` 没有 `disable-model-invocation`，按自动触发类计入（需常驻元信息）。

主控出现编码 / Git 类，或 Codex 出现 Git 流程类，仍然是风险名单，该回头看一眼。

装完还要自己确认一遍**落到哪个目录**，因为 `npx skills add -a` 的路径可能和本套件不一致：

```bash
ls -1 ~/.codex/skills/ ~/.gemini/config/skills/ ~/.agents/skills/ ~/.claude/skills/
```

`~/.agents/skills` 只该放三端通用的东西（`orchestration` 这类）。出现后端或前端专属的
Skill，说明 `-a codex` 装到了共享目录，要 `mv` 回各自的家。

**查榜单不等于装榜单。** LinklyAI 的 `best-100` 是 skills.sh + ClawHub + 腾讯 SkillHub 的跨平台
合并榜（实测 100 条里 ClawHub 37、腾讯 38、skills.sh 只有 25），前排混着视频生成、营销自动化
和平台商业套件；`social-buzz` 又偏向讨论热度。按「它解决什么痛点」挑，不按名次挑。
榜单地址：`https://raw.githubusercontent.com/LinklyAI/best-skills/main/data/latest/rankings/<list>.csv`。
