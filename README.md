# agent-kit — Orca 三模型工作流

本机三套引擎各干各的强项，总控只跟你一个人说话。

| 引擎 | 计费 | 位置 |
| --- | --- | --- |
| Claude Code | **按 Token 计费**（DeepSeek API） | 极薄调度器：侦察派活、跑壳命令、验收、汇报 |
| Gemini Pro | 包月订阅（Antigravity） | 军师 + 侦察兵 + **前端实现**：扫仓库、方案发散、视觉/文案、页面与组件 |
| ChatGPT Pro | 包月订阅（Codex CLI） | 执行层：**后端/算法/排错**，以及**全部代码的合并前审查** |

**计费结构决定分工。** 只有主控在花钱，另外两家都是包月订阅，
所以重上下文阅读、重推理编码全部下沉给订阅层，主控只保留最轻的调度与验收。
主控**不写项目源码** —— 包括几行的小改和修审查意见。

## 目录

```text
~/.agent-kit/
├── models.env            唯一真相来源：所有型号与思考强度都在这里
├── lib.sh                读配置、校验槽位、解析 Orca CLI（被 bin/ source）
├── roles.md              角色与边界（三模型的真实强弱项、计费分工）
├── README.md             本文件
├── bin/
│   ├── agy-ask           Gemini 只读提问（侦察 / 方案 / 文案 / 风险）
│   ├── orca-worker       Orca 会话内派活（worker-start，工作树由 Orca 纳管）
│   ├── orca-fanout       一条需求拆成 Task DAG，按依赖并行起多个 worker
│   ├── orca-status       当前 Run 里全部 worker / Task / 决策门的一张表（只读）
│   ├── codex-worker      外部终端派活（codex exec，内核沙箱）
│   ├── codex-review      合并前分级审查，最多两轮
│   ├── worktree-new      外部终端单开工作树（Orca 会话内拒绝，交给 Orca）
│   ├── project-init      按仓库注入四份规则（AGENTS.md / CODEX.md / GEMINI.md / CLAUDE.md）
│   ├── ccf-init         按仓库挂载 Skill（装进 .agents/skills/，给执行层）
│   ├── slot              把 models.env 的槽位翻译成 agent/model/effort JSON
│   └── probe             开工前探测：Orca 状态、槽位、脚本是否齐全
├── rules/                规则源文件，由 project-init 注入到各仓库
│   ├── CLAUDE.md         主控 + 路由表
│   ├── CODEX.md          执行与审查纪律
│   └── GEMINI.md         军师、文案与前端实现纪律
├── skills/
│   └── contract-handoff/ 前后端并行前的契约冻结模板（三端各一份软链）
├── schemas/review.json   审查输出的 JSON schema
├── templates/            路由块模板（写进仓库 AGENTS.md 用）
└── state/                每次调用的完整日志
```

**规则按仓库生效，不碰全局。** `~/.claude/`、`~/.codex/`、`~/.gemini/` 里没有本套件的软链，
所以 Orca 里那些没绑定目录的 Bot 不会被工程规范接管。只有跑过 `project-init` 的仓库才有规则。
共有的意思变了三份一起改，只针对一个模型的只写在它那份。

## 模型配置：一个文件，不写死任何地方

型号每两个月换一轮，所以**型号和思考强度只在 `models.env` 里出现一次**。
脚本和规则文件只认能力槽位，换代时改这几行、跑一次 `probe` 就完事。

```bash
AK_WORKER_MODEL="gpt-6.2-sol"         AK_WORKER_EFFORT="max"
AK_HARD_MODEL="gpt-6.2-astra"         AK_HARD_EFFORT="max"
AK_REVIEW_MODEL="gpt-6.2-sol"          AK_REVIEW_EFFORT="high"
AK_REVIEW_CRITICAL_EFFORT="xhigh"
AK_GEMINI_PLAN_MODEL="gemini-4-neon"   AK_GEMINI_PLAN_EFFORT="high"
AK_GEMINI_COPY_MODEL="gemini-4-neon"   AK_GEMINI_COPY_EFFORT="high"
AK_GEMINI_RISK_MODEL="gemini-4-neon"   AK_GEMINI_RISK_EFFORT="xhigh"
AK_REVIEW_CRITICAL_PATTERN='(^|/)(auth|billing|payment|...)'
```

三层各司其职：

| 层 | 写什么 | 为什么不写型号 |
| --- | --- | --- |
| `rules/*.md` | 只写语义动作：「审查前跑 `codex-review`」 | 规则文件跨代通用，免维护；写旧型号还会干扰模型自我定位 |
| `bin/*` | `source lib.sh` + `ak_slot`，支持 `--effort` / `--critical` 临时覆写 | 常规任务零心智负担，硬骨头随时升档 |
| `probe` | 拿每个槽位去比对各 CLI 的真实可用模型列表 | 型号下线/改名第一秒就红字报错，不会派活半途才炸 |

**配置缺失或为空时脚本直接拒绝启动**，退出码 1，绝不静默退回某个内置默认值。
悄悄退回默认档位，等于把「显式指定」这件事整个作废 —— 那才是最危险的失败模式。

`probe` 还会检查 `rules/` 和 `templates/` 里有没有人偷偷写回型号，有就报硬失败。
所以解耦是被机制守住的，不是靠自觉。

### 两档分工：sol max 日常，astra max 攻坚

执行层就两档，比例大约是「九成日常、一成攻坚」：

| 档位 | 型号 | 什么时候用 |
|---|---|---|
| **日常主力**（默认） | `gpt-6.2-sol` `max` | 绝大多数活儿：写接口、改逻辑、修 bug、写测试 |
| **攻坚**（`--hard`） | `gpt-6.2-astra` `max` | 不可逆迁移、并发/状态机、安全边界、跨模块重构、疑难排障、核心公共逻辑 |

```bash
orca-worker "<任务>"            # 日常 → AK_WORKER_*（sol max）
orca-worker --hard "<任务>"     # 攻坚 → AK_HARD_*（astra max）
slot hard                       # 查看攻坚档解析成什么
```

**升档不自动发生，必须显式传 `--hard`。** 这一点和 review 的敏感路径升档不同：
review 能用文件名正则判「这块是不是碰钱/权限」，而「这个需求难不难」是语义判断，
没有可靠的正则能表达。所以宁可不自动 —— 自动升档漏掉的那次会很贵，
自动降档多花的那次却很便宜，两者不对称，往安全的一边靠。

什么算「重要」：

| 传 `--hard` | 留在日常档 |
|---|---|
| 迁移、删数据、改 schema 这类**不可逆**动作 | 能直接 revert 的改动 |
| 并发、锁、状态机、失败重试 | 单线程直线逻辑 |
| 认证、权限、计费、对外发消息 | 内部工具、离线脚本 |
| 跨模块重构、动公共接口 | 单文件内的局部修改 |
| **已经修了两次还没修好** | 一次就过的常规 bug |

最后一条是经验：疑难排障时继续在原地用日常档试第三次，往往比一开始就升档更贵。
前端代码走 `--frontend`（Antigravity），与 `--hard` 互斥——一个是换档，一个是换人。

### 敏感路径自动升档### 敏感路径自动升档

`codex-review` 拿到 `git diff` 的文件名后，用 `AK_REVIEW_CRITICAL_PATTERN` 匹配；
命中就把档位从 `AK_REVIEW_EFFORT` 换成 `AK_REVIEW_CRITICAL_EFFORT`，
并把**型号、档位、是否升档、升档原因、命中的文件**一起写进 `.git/agent-kit/review-state.json`。
事后想确认「这次到底是不是深审了」，看状态文件就是审计线索。

`--critical` 手动强制深审，`--effort` 直接覆盖档位。

**自动升档关不掉 —— 这是故意的。** 有一个 `--no-escalate` 开关，但它只认本人：
必须同时满足「在交互终端里」和「显式设了 `AK_HUMAN_OVERRIDE=1`」，否则退出码 6。

```bash
# 只有你亲手敲才有用
AK_HUMAN_OVERRIDE=1 codex-review --no-escalate --base main
```

为什么这么设计：一旦 Agent 知道有个能跳过深审的开关，它迟早会在「第 1 轮被打回、
或者深审太慢」的时候自作聪明地传上去。把它藏进 `--help` 之外、再加一道人机判定，
这个口子就只有真正承担后果的人能开。

关掉时状态文件仍然记下 `escalated: 0` 和 `escalate_reason: 本人显式关闭（本应因敏感路径升档）`，
事后查账不会出现「看起来路径没命中」的空白。

## 三个派活脚本

### agy-ask — 侦察 / 方案 / 文案

```bash
agy-ask --recon <仓库> "定位实现 X 要改的文件、签名和约束"  # 派活前侦察，≤20 行事实
agy-ask <目录> "<用户原话 + 必要背景>"          # 大方案、架构、数据模型
agy-ask --copy <目录> "<给谁用+要做什么+当前文案>"  # 界面文案与交互
agy-ask --risk <目录> "<改动说明>"                # 专挑边界漏洞
agy-ask --resume <conversation_id> <目录> "<追加>"
agy-ask --bg ...                                  # 后台跑
```

`--recon` 是给主控省 Token 用的：主控按 Token 计费，读大文件很贵，
所以派活前先让订阅层的 Gemini 扫一遍，只带回「文件:行号 + 签名 + 约束」的清单。
实测一次侦察返回 12 条事实、路径全部真实存在。

关键设计：**只读靠内核保证，不靠模型自觉。** 用 `bwrap` 把根文件系统挂成只读，
只有 `~/.gemini`、`~/.cache` 和一个临时目录可写。实测即使加
`--dangerously-skip-permissions` 并明确命令它写文件，内核也返回
`read-only file system`。命令白名单只放只读命令，够它 `rg`、读文件、跑只读检查。

还有一条更重要：**主控不给它自己的草稿。** 两份独立方案放在一起才有互补价值，
喂了草稿就变成拿自己的答案去问第二个人。

### 攻坚任务走哪条路

| 你在哪 | 用什么 | 为什么 |
|---|---|---|
| Orca 会话内（`ORCA_CLI_COMMAND` 非空） | `orca-worker` | 工作树与 Diff 由 Orca 纳管，跑完自动唤醒，不用轮询 |
| 外部终端 / SSH（没有） | `codex-worker` | 脚本侧没有面板 |

```bash
# Orca 会话内（默认 new-child，Orca 自己建工作树）
orca-worker "<任务+接口+验收>"
orca-worker --current "<只读或轻量任务>"       # 共用当前工作树
orca-worker --resume <dispatch_id> "<追加>"
orca-worker --read <dispatch_id>

# 外部终端
worktree-new myrepo feat-x
codex-worker /path/to/repo.worktrees/feat-x "<任务>"
codex-worker --resume <threadId> <工作树> "<追加>"
codex-worker --readonly <目录> "<简报>"
```

型号和档位由脚本从 `models.env` 注入（`orca-worker` 传给 `--model/--effort`，
`codex-worker` 传给 `codex exec`），不需要手写。

`slot worker` 可以单独查看槽位解析结果：

```bash
slot worker        # {"agent":"codex","model":"...","effort":"..."}
slot --list        # 全部槽位
```

## 多 agent 协作：Run 是单位

派活单个 worker 只是「多开一个窗口」。真正并行时，问题变成三个：
**谁在做哪块、谁等谁、该我拍板时怎么被叫醒。** Orca 的编排层用四个对象回答：

| 对象 | 是什么 | 谁维护 |
|---|---|---|
| **Run** | 一个协作命名空间，Task、worker、决策门都挂在它下面 | `orca-worker` 自动沿用，`orca-fanout` 新建 |
| **Task** | 一件有身份的事，状态机守顺序（`pending → ready → dispatched → completed`） | 派活时建，依赖由 `--deps` 声明 |
| **Dispatch** | 一次派工尝试，一个 Task 可以换过几次 | 每次 `worker-start` 产生 |
| **Decision gate** | 必须人拍板才能继续 | worker 用 `ask`/gate 提出，你看 `orca-status` 回答 |

**关键：默认所有 worker 进同一个 Run。** 早期版本每个 worker 各开一个 Run，
等于三条互不相干的线：Task 列表看不全、群组地址喊不到人、决策门也收不拢。
现在 `orca-worker` 跟着会话当前的 Run 走，只有显式 `--new-run` 才另起一条。

### 一条命令看全局：`orca-status`

主控按 Token 计费，让它自己 parse 三份 JSON 再对齐 dispatch 和 task，
每看一次全局就烧一次钱。`orca-status` 把这活干掉，只回一张表：

```bash
orca-status                              # 当前 Run 的 worker / Task / 决策门
orca-status --mail                       # 顺带收未读消息（会标记已读）
orca-status --all                        # 本机所有 Run 的概况
orca-status --run <id> --json            # 结构化，给脚本吃
```

它**只读**，看一眼不会影响任何 worker。输出的三块分开打，因为
**Task 是责任、Dispatch 是尝试**，一个 Task 可能换过好几个 worker，
合成一张表会让人误以为一一对应。

### 有依赖的并行：`orca-fanout`

前后端并行时后端必须先定契约，审查必须等实现完 —— 这些顺序靠人记迟早会错。
`orca-fanout` 把顺序写成计划文件里的 `deps`，由 Orca 的 Task 状态机守：

```bash
orca-fanout --example > plan.conf     # 先看模板
orca-fanout plan.conf --dry-run       # 只建 Task DAG，不起 worker
orca-fanout plan.conf                 # 建 DAG + 按层并行起 worker
orca-fanout plan.conf --max-concurrent 2
```

```toml
[run]
objective = "实现结算页前后端"
base-branch = "origin/main"          # 可选：所有工作树同一个起点

[task.backend]
title  = "结算接口"
slot   = "worker"                    # worker | frontend
spec   = "backend.md"                # 相对计划文件
deps   = []

[task.frontend]
title  = "结算页 UI"
slot   = "frontend"                  # 自动切 Antigravity + AK_FRONTEND_*
spec   = "frontend.md"
deps   = ["backend"]                 # 后端没过，这个 Task 不会 ready
```

脚本做四件事：**校验**（依赖必须存在、不能成环、slot 必须认识、spec 文件必须真在）、
**拓扑分层**（同层并行、层间串行）、**建 Task 并接依赖**（Task 的 `--deps` 只在
create 阶段收，所以按层建，保证依赖的 ID 已经存在）、**按层起 worker**。

> 注意：`--deps` 是「建 Task 时」声明，Orca 事后没有改依赖的命令。
> 想改图就重建 Task，别指望改得动。

### worker 之间的协议

这套协议写在 `rules/CODEX.md` / `rules/GEMINI.md` 里，worker 自己遵守：

- **`worker_done` 只发一次**，带 `--task-id` 与 `--dispatch-id`。不发的话主控收到的是
  `escalation`（worker stopped without reporting），等于任务白跑。
- **进度写 `task-update --note`**，它不唤醒主控；`send` 会唤醒，别拿它发进度。
- **卡住用 `orca orchestration ask`**，然后结束本轮等答案。
- **决策门**用于「必须人拍板才能继续」：`gate-create` 建，
  `gate-resolve --id <id> --resolution "<选择>"` 解。`ask` 是暴露问题，gate 是记录结论。

### 失败了怎么收

Orca 把「Task 结果」「这次尝试」「进程还活着吗」分成三件事，别混：

| 现象 | 含义 | 该做什么 |
|---|---|---|
| `worker_done --outcome failed` | worker 自己报告没做成 | 是结论，**不许**把 Task 改成 completed |
| `escalation` + `stopReason=exited` | 确认进程退出 | 重派该 Task（`worker-start --retry-of`），或交用户 |
| `escalation` + `stopReason=lost` | 不确定是否还活着 | **先 `worker-show`**。原 agent 可能还在跑，贸然重派会变成两个 worker 抢一个工作树 |
| `liveness=unverifiable` | 查不到活性 | 同上，**不授权**自动重派；把不确定说给用户 |

同一条 `--retry-of` 链上**三次起不来**就熔断（`circuit_broken`），Task 判失败。
这时不要换 Run／换 Task 绕过去，读回执交给用户。

### 两条通道的能力边界

| 能力 | `orca-worker` | `codex-worker` |
|---|---|---|
| 面板可见 / Diff | ✅ Orca 纳管 | ❌ |
| 跑完自动唤醒 | ✅ `worker_done` | 同步等待 |
| Task / Run / 决策门 | ✅ | ❌ |
| **内核级只读** | ❌（`runtimeMode` 窄模式是「要审批」，不是只读） | ✅ `-s read-only` |
| 工作树沙箱 | Orca 纳管 | `workspace-write` 固定 |

所以：**只读会诊永远用 `codex-worker --readonly`**；写代码在 Orca 会话内优先 `orca-worker`。

`orca-worker` 在 Orca runtime 不可达时硬失败，不静默回退 —— 回退会让面板里看不到任务。
Run 围栏（`consumer_fenced`）挡住跨 Run 写入时，它先跑一次 `run-use` 迁移围栏；
迁不过去就停，不假装成功。

`codex-worker` 会拦住同工作树的并发派发：上一个 `codex exec` 还活着时直接拒绝，
确认它真的死了才用 `--force-new`。Bash 超时杀掉进程后**不要直接重跑**。

### codex-review — 合并前的最后一道关

```bash
codex-review                       # 审未提交改动
codex-review --staged              # 只审暂存区
codex-review --base main           # 审分支改动
codex-review --commit <sha>
codex-review --critical            # 强制深审档
codex-review --effort max          # 临时指定档位
```

关键设计：

- **两级，不是一锅端。** 只有丢数据、算错钱、越权、对外发错消息、能复现的崩溃算
  `BLOCKER`；风格、命名、抽象层次、防御性检查、「理论上」的并发问题全是 `NIT`，不拦合并。
- **最多两轮。** 轮次状态记在 `.git/agent-kit/review-state.json`。第二轮还不过就退出码 5，
  把阻断级原样交给你拍板。这一条是整套流程里最重要的刹车：第三轮开始基本都是第一轮的
  延伸，边际收益为零，只会卡死上线。
- **高危自动升档**，正则和两个档位都来自 `models.env`，脚本里不写死。
  每轮都重算：第 1 轮只改 `util.js` 走常规档，第 2 轮顺手加了 `auth/login.js`，会重新匹配并升档。
- **只读沙箱**，它交回的是判断，不是补丁。
- **并发安全**。状态文件按 `--absolute-git-dir` 定位，每个 worktree 一份；读改写全程 `flock`。
  （踩过一个坑：`flock 9` 写进 `$( )` 命令替换里拿不到 fd，会以 `Bad file descriptor`
  静默失败 —— 等于完全没锁。正确写法是 `( flock 9 ... ) 9>lock`。）

退出码：`0` 通过，`4` 有 BLOCKER 待修，`5` 两轮未过需人工拍板，`6` `--no-escalate` 被拒。

### 两轮没过时，按这个顺序查

`exit 5` 会直接把这张单子打给你，省得你在错的地方找原因：

1. **PR 粒度**。一次塞了太多耦合改动、修第 1 轮意见时又改出新边角，天然打满两轮。
   拆成两个 PR 往往就都过了。**这一层最常中。**
2. **BLOCKER 判据**。对照 `rules/CODEX.md` 的三类灰区（业务容错、缺省值、数值边界），
   看它是不是把「防御性建议」当成了「功能回归」。
3. **敏感路径正则**。确认 `AK_REVIEW_CRITICAL_PATTERN` 有没有把无关业务文件误升到深审档。
   **只有排到第 3 条才需要改 `models.env`。**

关键前提：**误报和升档是两件独立的事，常规档位下照样会误报。**
`mean()` 那次浮点溢出误报发生在 `low` 档、`stats.js` 也不匹配敏感正则 —— 当时根本没升档。
所以「两轮被卡 → 放宽正则」这个因果链是错的，别顺着它改配置。

调这套标准花的时间最多，因为「拦什么」直接决定流程是帮手还是路障。实测踩到两次，都写进简报里了：

- 第一版太宽：`mean()` 先求和再除，它拿 `mean([1e308, 1e308])` 报 BLOCKER。这是浮点极端，不是业务问题。
- 收得太窄又会漏：求和从 `price` 改成 `price*qty`，缺 `qty` 时算出 `NaN`，这是**语义回归**，
  但它以「仓库里没搜到调用方」为由降级成了 NIT。
- 现在的分界是**输入是不是这一类函数本来就该处理的**：极端数值、并发窗口是 NIT；
  导出的函数改了对正常业务输入的返回语义是 BLOCKER。
- 最后加了不对称原则：拿不准一律选 NIT。漏一个 NIT 只是记一笔，误报一个 BLOCKER 会卡死上线。
- 后来把三类最常出事的灰区单独写进 `rules/CODEX.md`：业务容错、缺省值、数值边界。
  判据细到「改动新增了对可缺失字段的依赖 → 语义回归 BLOCKER」和
  「改动前就依赖该字段 → 不是本次回归 NIT」，因为这两者最容易混。

## Skill 安装纪律

**Skill 元信息常驻上下文。** 主控按 Token 计费，多一个 Skill 每轮都在花钱；
流程型 Skill 还会强制自建分支、抢写代码、自行合并，和 Orca 托管直接打架。
所以按角色装，不按「越多越强」装：

| Agent | 适合装 | 不要装 |
|---|---|---|
| Claude Code（主控） | 调度类：`orchestration`、`contract-handoff` | 编码/框架/Git 流程类（frontend-design、react 规范、TDD、using-git-worktrees、executing-plans 等） |
| AGY（前端实现 + 只读顾问） | 前端设计类：frontend-design、web-design-guidelines，以及对应技术栈的性能规范 | 后端架构、数据库迁移、Git 合并类 |
| Codex（后端 + 审查） | systematic-debugging、test-driven-development、verification-before-completion | 视觉/UI 类；using-git-worktrees、finishing-a-development-branch、subagent-driven-development、using-superpowers |

`agy-ask` 用 `--disable-slash-commands` 禁止斜杠命令和 Skill 展开，技能正文不会被注入；
但元信息仍会出现在上下文里，所以只读顾问不是零成本。真正想写文件或拉起浏览器的技能
由 bwrap 挡住，前端施工类 Skill 只留给 Orca 里的 Antigravity worker。

`probe` 的「Skill 可见性」小节只报数字和风险名单，不判失败：claude 超过 3 个、
出现编码类，codex 出现 Git 流程类，gemini 出现合并类，都会打 warn。
装什么最终由人拍板。

三端共用的私有 Skill 是 `contract-handoff`（`skills/contract-handoff/SKILL.md`）：
前后端并行前按固定模板冻结接口、错误码、空态、目录白名单和验收命令，
主控据此写两份简报，AGY 和 Codex 据此对账，谁也不许私自改契约。

第三方 Skill 的按栈选择、安装命令和「明确不要装」名单在 `skills/README.md`。

## 日常怎么用

1. **新仓库先 `project-init`**：不跑这一步，这个仓库里三端都不会加载工程规范。
2. **你在 Orca 里只盯一条主线程**（Claude Code）。它是调度器，**不写代码**。
3. **派活前先侦察**：不清楚涉及哪些文件时，它先 `agy-ask` 扫仓库拿一份 ≤20 行的文件与接口清单。
4. **大方案**：它自己写一版，同时后台 `agy-ask` 让 Gemini 独立出一版，
   然后核实 Gemini 的「推测项」，合成【共识 / 采纳 / 分歧】给你拍板。
5. **前端和文案**：它先出一版，再用 `agy-ask --copy` 请 Gemini 当顾问改。
   视觉规范和文案定了之后，前端页面/组件/样式用 `orca-worker --frontend` 派给 Antigravity。
6. **代码改动**：前端用 `orca-worker --frontend`，后端用 `orca-worker`（默认 new-child，
   Orca 自动建树并纳管）；外部终端用 `worktree-new` + `codex-worker`。
   测试、构建、装依赖、提交由主控执行，但输出只留末尾 30 行。
7. **一次要并行好几块**：有先后依赖的写 `orca-fanout plan.conf` 建 DAG 再按层起；
   没依赖的直接连发几个 `orca-worker`。随时 `orca-status` 扫一眼全局，别自己 parse JSON。
8. **合并前**：`codex-review`。两轮不过就弹给你。
9. **测试挂了或审查报 BLOCKER**：回派给原 Codex worker（`orca-worker --resume` / `codex-worker --resume`），主控不自己改。
10. **被纠正过的错**：让 Codex 当场写成类型检查、Linter 规则或守卫测试，而不是往提示词里再堆一句。

## 装进某个项目

规则是**仓库级**的：只有跑过这条命令的仓库才加载工程规范。

```bash
cd <你的仓库>
project-init              # 写 AGENTS.md / CODEX.md / GEMINI.md / CLAUDE.md
project-init --remove     # 卸掉
project-init --dry-run    # 只看会改什么
```

三个 CLI 各读各的文件名，`project-init` 一次都写好：

| 文件 | 谁读 | 内容 |
|---|---|---|
| `AGENTS.md` | Codex、Antigravity 都读 | 只有路由块（三端共享） |
| `CODEX.md` | Codex | `CODEX.md` 全文 |
| `GEMINI.md` | Antigravity | `GEMINI.md` 全文 |
| `CLAUDE.md` | Claude Code | `CLAUDE.md` 全文 |

**为什么不把 `CODEX.md` 塞进 `AGENTS.md`：** 实测 Antigravity 也会读 `AGENTS.md`，
塞进去等于把 Codex 专属规则交给 Google 模型。所以 `AGENTS.md` 只放三端都该知道的
路由块，各家纪律各写各的文件。

只动标记块之间的内容，标记外一个字都不动；重复运行就地替换，不会叠加。
这和 orchestration-kit 的 `<!-- orchestration-kit:start -->` 机制一致，两边可以共存。

**不自动改 `.git/info/exclude`。** 试过三轮才确认这条思路不安全：exclude 是全仓库
**所有工作树共享**的一份，A 树写进去的 `/GEMINI.md` 会让 B 树同样被忽略，而 B 树里
有人手写的未跟踪文件一旦被忽略，`git switch` 到跟踪同名文件的分支时 Git 会静默覆盖它，
Git 里没有可恢复副本。所以脚本写完文件后只把实况打出来，加不加 ignore 由你决定。

**子工作树自动继承。** 未跟踪文件不会随 `git worktree add` 过来，所以 `project-init`
把这三份文件名写进 `.worktreeinclude`，Orca 的 `new-child` 建树时会照它拷贝；
外部终端走 `worktree-new`，脚本自己也拷一份。两边都验证过：子工作树里文件在位。

`.worktreeinclude` 本身要不要进版本库也是你定：不忽略它，`git status` 会一直显示它；
忽略它，又只影响所有工作树共享的那份 exclude。想让新工作树自动继承又不想看见它，
最省事的是把 `.worktreeinclude` 提交进仓库。

### Orca 下的其他项目配置（可选）

`.worktreeinclude` 也可以放别的每树独立副本的本地配置（`.env`、本地路径配置），
一行一个字面路径（不支持 glob）。`project-init` 只增删它管的三行，其余行原样保留：

```text
.env
config/local.yaml
```

大体积、且多个工作树可以共用的目录（缓存、只读数据集）放进 `orca.yaml` 的
`worktree.sharedDirectories`。注意 Linux 下它是软链接：不要对共享目录跑 `git add -A`，
也不要让两个工作树同时往里写。

`~/.claude/settings.json` 里的 Orca hooks 由 Orca 自己维护；如果还有别的工具也写 hooks，
迁移前后 `diff` 一次，确认是合并而不是覆盖。

## 按仓库挂载 Skill：`ccf-init`

规则管**怎么干**，Skill 管**会什么**。业务强相关的 Skill（论文复现、某个数据库栈、
某个知识库工具）只对某个仓库有意义，装到全局等于让别的项目也背上它的元信息。
`ccf-init` 把它装进**当前仓库**：

```bash
cd <你的仓库>
ccf-init                    # 装默认预设 research（论文复现的两个）
ccf-init --list             # 先看远端有哪些
ccf-init --remove           # 只删本脚本记录过的，手写的不动
ccf-init --dry-run          # 只看会做什么

ccf-init research           # 写全也一样
ccf-init owner/repo#skill-a,skill-b     # 指定仓库里的某几个
ccf-init owner/repo --all               # 整仓全部（要显式 --all）
ccf-init owner/repo --list              # 只列出，不装
```

落点由实测决定，不是推测：

| 目录 | 谁读 | 何时用 |
|---|---|---|
| `.agents/skills/` | Codex、Antigravity | 默认。执行层的活归它们 |
| `.claude/skills/` | Claude Code | `--claude`。主控侧，按 Token 计费，慎装 |

实测确认两端都真的会加载：装完后让 `codex exec` 和 `agy -p` 列出可见 Skill，
`repo-intake-and-plan` 与 `minimal-run-and-audit` 都出现在列表里，`agy` 还能读出正文内容。

**为什么不做成全局安装。** 全局 `~/.agents/skills` 是 AGY 和 Codex 共享的，
放进去等于让前端 worker 也背上论文复现流程；而且换项目还甩不掉。

装完落盘的东西要不要进版本库，`ccf-init` 只把实况打出来，加不加 ignore 由你决定，
理由和 `project-init` 那三份文件一样。卸载只删 `.ccf-init.state` 里记过的条目。

## 安装

`install.sh` 做四件事：建目录树、**清理旧的全局规则软链**、把 `contract-handoff` Skill
软链到三端、把 `bin/` 加进 PATH，最后跑一次 `probe`。
它不写全局规则（那是 `project-init` 按仓库干的事），也不改任何已有文件的内容。

```bash
bash ~/.agent-kit/install.sh
```

从旧版本升级时它会移除指向 `~/.agent-kit/rules/` 的全局软链，之后各仓库要重新跑一次
`project-init` 才有规则。

新机器从仓库拉一份：

```bash
git clone https://github.com/arkina3931/agent-kit.git ~/.agent-kit
bash ~/.agent-kit/install.sh
cd <你的代码仓库> && project-init
```

`state/` 是本机调用日志，不在版本库里，`install.sh` 会自己建。`models.env` 进仓库的是出厂
配置，本机按额度调过之后 `git status` 会显示它已修改，那属正常。

## 唯一需要你注意的坑

`codex-review` 的轮次是按**审查范围**记的，不是按 diff 内容。所以你修完之后再跑就是第 2 轮，
这是设计如此。如果改到一半换了整个方案，用 `--reset` 从第 1 轮重新开始。
