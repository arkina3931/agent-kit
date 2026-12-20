# agent-kit — Orca 三模型工作流

本机三套引擎各干各的强项，总控只跟你一个人说话。

| 引擎 | 计费 | 位置 | 短板 |
| --- | --- | --- | --- |
| Claude Code | **按 Token 计费**（实际提供商按本机配置） | 极薄调度器：侦察派活、跑壳命令、验收、汇报；核心改动的关键文件按需自己精读核验 | 复杂架构判断、视觉审美、UX 文案；读大文件烧钱 |
| Gemini Pro | 包月订阅（Antigravity） | 军师 + 侦察兵 + **前端实现**：扫仓库、方案发散、视觉/文案、页面与组件 | 粗心、幻觉最多，会自信地编；后端不可靠 |
| ChatGPT Pro | 包月订阅（Codex CLI） | 执行层：**后端/算法/排错**，以及**全部代码的合并前审查** | 汇报难读、审美差 |

**计费结构决定分工。** 只有主控在花钱，另外两家都是包月订阅，
所以重上下文阅读、重推理编码全部下沉给订阅层，主控只保留最轻的调度与验收。
唯一的例外是核心改动的关键文件：主控在拍板或交付验收前按需精读对应片段，不靠二手摘要下结论。
主控**不写项目源码** —— 包括几行的小改和修审查意见。

## 目录

```text
~/.agent-kit/
├── models.env            唯一真相来源：所有型号与思考强度都在这里
├── lib.sh                读配置、校验槽位、解析 Orca CLI（被 bin/ source）
├── README.md             本文件
├── bin/
│   ├── agy-ask           Gemini 只读提问（侦察 / 普查 / 方案 / 文案 / 风险）
│   ├── orca-worker       Orca 会话内派活（worker-start，工作树由 Orca 纳管）
│   ├── orca-fanout       计划文件建 Task DAG，按依赖条件/验收与空位推进 worker（幂等对账）
│   ├── orca-accept       独立验收/报告/批准证据与只读上游产物快照生成器
│   ├── orca-status       当前 Run 里全部 worker / Task / 决策门的一张表（只读）
│   ├── codex-worker      外部终端派活（codex exec，显式沙箱与写锁）
│   ├── codex-review      合并前分级审查，最多两轮（按范围审、复审逐项核对）
│   ├── worktree-new      外部终端单开工作树（Orca 会话内拒绝，交给 Orca）
│   ├── project-init      按仓库注入三份规则（AGENTS.md / GEMINI.md / CLAUDE.md）
│   ├── ccf-init          按仓库挂载 Skill（校验、摘要归属、原子替换）
│   ├── rules-lint        规则文字的机器校验（型号、标题、编号、参数、相对链接）
│   ├── slot              把 models.env 的槽位翻译成 agent/model/effort JSON
│   └── probe             开工前探测：Orca 状态、槽位、脚本是否齐全
├── tests/                离线自测（假 CLI 回执，不接真实模型/训练）
├── .ccf-init.state.json  ccf-init 的逐文件摘要与来源记录（按仓库生成，可忽略）
├── rules/                规则源文件，由 project-init 注入到各仓库
│   ├── CLAUDE.md         主控：路由表与调度规则（→ 仓库 CLAUDE.md）
│   ├── CODEX.md          Codex：后端边界、实验纪律、审查分级（→ 拼进仓库 AGENTS.md）
│   └── GEMINI.md         Antigravity：只读顾问与前端实现两种模式（→ 仓库 GEMINI.md）
├── skills/
│   ├── contract-handoff/ 前后端并行前的契约冻结模板（三端各一份软链）
│   └── grill-local/      动工前逐轮拷问需求（只装主控，手动触发）
├── schemas/review.json   审查输出的 JSON schema
├── templates/            执行层通用规矩：分工、写边界、实证验收、Orca 协议、汇报骨架（拼进仓库 AGENTS.md）
├── docs/HISTORY.md       设计取舍与踩坑经过（人看，不注入）
└── state/                每次调用的完整日志
```

**全局规则不建软链，按仓库注入；两个私有 Skill 由 `install.sh` 软链到用户级 Skill 目录。**
`~/.claude/CLAUDE.md`、`~/.codex/AGENTS.md`、`~/.gemini/GEMINI.md` 里没有本套件的规则软链，
所以 Orca 里那些没绑定目录的 Bot 不会被工程规范接管。只有跑过 `project-init` 的仓库才有规则。
共有的意思变了三份一起改，只针对一个模型的只写在它那份。

## 模型配置：一个文件，不写死任何地方

型号每两个月换一轮，所以**型号和思考强度只在 `models.env` 里出现一次**。
脚本和规则文件只认能力槽位，换代时改这几行、跑一次 `probe` 就完事。

```bash
# 每个槽位一对：型号 + 思考强度。真实值只在 models.env，这里不抄；查看用 slot --list
AK_WORKER_MODEL=…     AK_WORKER_EFFORT=…     # 日常执行
AK_HARD_MODEL=…       AK_HARD_EFFORT=…       # 攻坚（--hard）
AK_FRONTEND_MODEL=…   AK_FRONTEND_EFFORT=…   # 前端实现（--frontend）
AK_REVIEW_MODEL=…     AK_REVIEW_EFFORT=…     # 审查常规档
AK_REVIEW_CRITICAL_EFFORT=…                  # 审查深审档
AK_GEMINI_{PLAN,COPY,RISK}_MODEL / _EFFORT   # 只读顾问三个槽位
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

`probe` 会调用 `rules-lint`，检查规则、模板、Skill 和 README 里有没有写回型号全名或代称（从 `models.env` 自动取），有就报硬失败。
所以解耦是被机制守住的，不是靠自觉。

`models.env` 按受限的 `KEY=VALUE` 格式解析，不当作 shell 执行：未知字段、重复键、命令替换、反引号和危险字符会被拒绝；缺项或档位不在阶梯里同样拒绝启动。`models.env.example` 是出厂模板，`models.env` 是本机生效值；换代时改 `models.env` 后跑一次 `probe`。

### 两档分工：日常档与攻坚档

执行层就两档，比例大约是「九成日常、一成攻坚」：

| 档位 | 槽位 | 什么时候用 |
|---|---|---|
| **日常主力**（默认） | `AK_WORKER_*` | 绝大多数活儿：写接口、改逻辑、修 bug、写测试 |
| **攻坚**（`--hard`） | `AK_HARD_*` | 不可逆迁移、并发/状态机、安全边界、跨模块重构、疑难排障、核心公共逻辑 |

```bash
orca-worker "<任务>"            # 日常 → AK_WORKER_*
orca-worker --hard "<任务>"     # 攻坚 → AK_HARD_*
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

### 敏感路径自动升档

`codex-review` 拿到**本次审查范围的实际文件清单**（含未跟踪文件、删除与重命名的旧/新两端）后，用 `AK_REVIEW_CRITICAL_PATTERN` 匹配；
正则非法会直接报错，不会静默降档。命中就把档位升到 `AK_REVIEW_CRITICAL_EFFORT`，
并把**请求档位、命中路径、实际档位、是否自动升档、升档原因、候选差异指纹**一起写进 `.git/agent-kit/review-state.json`。
事后想确认「这次到底是不是深审了」，看状态文件就是审计线索。

`--critical` 手动强制深审，`--effort` 覆盖请求档位；两者都按实际结果分别记录，不会把主动选高档记成自动升级。

**自动升档关不掉 —— 这是故意的。** 有一个 `--no-escalate` 开关，但它只认本人：
必须同时满足「在交互终端里」和「显式设了 `AK_HUMAN_OVERRIDE=1`」，否则退出码 6。
`--reset` 和 `--round` 同样有这个限制，Agent 不能自己重置轮次或跳过上限。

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

### agy-ask — 侦察 / 普查 / 方案 / 文案

```bash
agy-ask --recon <仓库> "定位实现 X 要改的文件、签名和约束"  # 派活前侦察，讲透一条链路的事实清单
agy-ask --census <仓库> "<要改的事实>"            # 同类一并改普查，路径:行号 清单，不限行数
agy-ask <目录> "<用户原话 + 必要背景>"          # 大方案、架构、数据模型
agy-ask --copy <目录> "<给谁用+要做什么+当前文案>"  # 界面文案与交互
agy-ask --risk <目录> "<改动说明>"                # 专挑边界漏洞
agy-ask --resume <conversation_id> <目录> "<追加>"
agy-ask --bg ...                                  # 后台跑
```

`--recon` 是给主控省 Token 用的：主控按 Token 计费，读大文件很贵，
所以派活前先让订阅层的 Gemini 扫一遍，只带回「文件:行号 + 签名 + 约束」的清单。

关键设计：**只读与隔离靠内核和脚本保证，不靠模型自觉。** `bwrap` 只挂载必要的系统目录（只读）、
**只读的项目输入**（默认自动用只读空文件遮蔽 `.env` / `*.pem` / `*.key` 等常见凭据文件，也可用 `--include <相对路径>` 只挂载获准子路径）
和本次会话专属的沙箱 HOME；会话历史按项目物理根隔离（`state/agy/projects/<key>/`），不同项目历史不互通；
宿主 HOME 的其他文件、MCP 配置、历史、其他凭据和全局规则都不进沙箱。
模型认证所需文件按需复制进沙箱、用完即删；环境变量先清空再只传白名单（PATH/locale/代理/证书/模型 API key）。
缓存与临时目录按会话独立，项目即使加了 `--dangerously-skip-permissions` 也写不进去。
只读顾问态在缺少仓库 `GEMINI.md` 时仅补充 `rules/GEMINI.md` 中的模式 A 顾问约束，不混入前端施工规则。
模型调用仍需要网络：bwrap 无法在无代理层的情况下按端点限流，因此命令白名单只放只读本地命令（不放 curl/wget/解释器）。
沙箱是跑 `agy-ask` 的硬前提，缺 `bwrap` 直接拒绝启动。

还有一条更重要：**主控不给它自己的草稿。** 两份独立方案放在一起才有互补价值，
喂了草稿就变成拿自己的答案去问第二个人。
`agy-ask --bg` 只返回受理回执和追踪 ID（`--status <run>` 会核对进程活性，进程已死但无完成记录时返回 `orphaned` 与非零退出码），非零退出或非成功状态即使有残留回复也不算成功。

### 攻坚任务走哪条路

| 你在哪 | 用什么 | 为什么 |
|---|---|---|
| Orca 会话内（`ORCA_CLI_COMMAND` 非空） | `orca-worker` | 工作树与 Diff 由 Orca 纳管，跑完自动唤醒，不用轮询 |
| 外部终端 / SSH（没有） | `codex-worker` | 脚本侧没有面板 |

```bash
# Orca 会话内（默认 new-child，Orca 自己建工作树）
orca-worker "<任务+接口+验收>"
orca-worker --hard "<重要问题升档>"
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
`codex-worker` 传给 `codex exec`），不需要手写。`orca-worker` 挂已有 Task 时不再另发
一份 spec：`orca-fanout` 在 `task-create` 前已经生成唯一最终 spec，启动前核对 Run 与 spec 摘要。
`codex-worker --readonly` 只读；写任务默认禁用外网，确需下载依赖时用显式 `--network` 的准备步骤，
测试阶段保持离线；同一工作树有写锁时拒绝第二个写者。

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
| **Run** | 一个协作命名空间，Task、worker、决策门都挂在它下面 | `orca-worker` 默认沿用当前绑定（`--new-run` 新建），`orca-fanout` 默认新建（`--run <id>` 汇入既有 Run） |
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
orca-status --mail                       # 顺带 peek 未读消息（不消费邮箱）
orca-status --all                        # 本机所有 Run 的概况
orca-status --run <id> --json            # 结构化，给脚本吃
```

它**只读**，看一眼不会影响任何 worker。`--mail` 只做 `--peek`，不标记已读、不消费邮箱；
收到唤醒时由主控按当前协议的说明处理消息。Run 解析顺序是显式 `--run` > 当前围栏绑定 > 本地记录，
会标明来源；查询失败返回 unknown/非零，不假装空列表，也不据此增派、批准或清理。
输出把 worker、Task、决策门分开打，因为 **Task 是责任、Dispatch 是尝试**，一个 Task 可能换过
好几个 worker，合成一张表会让人误以为一一对应。

### 有依赖的并行：`orca-fanout`

前后端并行时后端必须先定契约，审查必须等实现完 —— 这些顺序靠人记迟早会错。
`orca-fanout` 把顺序写成计划文件里的 `deps`，由 Orca 的 Task 状态机守：

```bash
orca-fanout --example > plan.conf     # 先看模板
orca-fanout plan.conf --dry-run       # 本地预览（零写入、不要求 Orca 在线）
orca-fanout plan.conf --create-only   # 只建（或复用）Run + Task，不起 worker
orca-fanout plan.conf                 # 建图/恢复原图 + 按空位推进一次
orca-fanout plan.conf --max-concurrent 2
```

```toml
[run]
objective = "实现结算页前后端"
# base-branch = "origin/main"        # 可选：所有工作树同一个起点

[task.backend]
title  = "结算接口"
slot   = "worker"                    # worker | hard | frontend
spec   = "backend.md"                # 相对计划文件目录，不能越界
deps   = []
writes = ["api/", "db/"]             # 可选：写集，冲突会在预览前报错

[task.frontend]
title  = "结算页 UI"
slot   = "frontend"                  # 自动切 Antigravity + AK_FRONTEND_* 槽位
spec   = "frontend.md"
deps   = ["backend"]                 # 后端没过，这个 Task 不会 ready
writes = ["frontend/"]
```

脚本分三步：**本地校验**（未知字段、重复任务、未闭合引号、未知依赖、环、越界 spec、
`review`/`gemini-*` 等未实现槽位、写集规范化后的路径分量冲突、越界/别名软链，以及默认拒绝无依赖并发任务省略 `writes`——确需放行须显式 `--allow-unscoped-parallel`；计划只声明数据，不执行命令）、
**按计划摘要建图或恢复原图**（建 Run/Task 前先写意图，丢回执后重跑会按唯一匹配对账认领、无法唯一认领则停下待对账、绝不重复建；建 Task 前组装唯一最终 spec 并带入 `writes` 边界）、
**按项目 + Run 持锁推进一次**（严格校验列表响应结构、区分进程活性与任务终态，按依赖条件核对独立验收证据与上游只读产物可读性，按 `--max-concurrent` 跨计划共享名额补派；分类输出 `completed` / `pendingVerification` / `failedTasks` / `waiting` / `pendingCapacity` / `dispatched`）。

> **依赖条件与独立验收（`orca-accept`）**：Orca 的 Task `completed` 只代表委派结束，不等于成果可使用。
> `deps` 默认按 `:accepted` 语义拦截下游（`["backend"]` 等价于 `["backend:accepted"]`），要求存在由 `orca-accept`
> 在 worker 不可覆盖位置（`state/orca/acceptance/<task_id>.json`）原子写入且绑定当前 `(runId, taskId, dispatchId, specSha256)`
> 的通过记录，并核验声明产物的可读性与 SHA-256 摘要；重派或产物漂移会使旧验收自动失效。
> 若下游只消费报告或负结果分析（例如缺陷分析、负结果论文汇总），声明 `["up:reported"]`；高成本扩算或对外发布声明 `["up:approved"]`。
> 传递上游成果使用 `orca-accept --snapshot-tree` 生成的只读不可变补丁/清单或声明产物，不擅自提交、合并或共享可写目录。

> 注意：`--deps` 是「建 Task 时」声明，Orca 事后没有改依赖的命令。
> 想改图就改计划（摘要变化会建新图）或重建 Task，别指望改得动旧 Task。

### worker 之间的协议

这套协议写在 `templates/routing-block.md` 里（拼进仓库 `AGENTS.md`，Codex 与 Antigravity 都读），worker 自己遵守：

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
| `escalation` + `stopReason=exited` | 确认进程退出 | 重派该 Task（`orca-worker --retry-of`），默认沿用原工作树并保留未提交改动，或交用户 |
| `escalation` + `stopReason=lost` | 不确定是否还活着 | **先 `worker-show`**。原 agent 可能还在跑，贸然重派会变成两个 worker 抢一个工作树 |
| `liveness=unverifiable` | 查不到活性 | 同上，**不授权**自动重派；把不确定说给用户 |

同一条 `--retry-of` 链上**三次起不来**就熔断（`circuit_broken`），Task 判失败。
这时不要换 Run／换 Task 绕过去，读回执交给用户。
Orca 的 `succeeded` 只表示委派做完了；finding、测试结果和下一阶段放行是独立的验收判断，
本地验收记录（`state/orca/acceptance/`）未通过时下游保持等待。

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
所有只读预检（Run 可用性、Task 归属与摘要、重派的同 Run/同 Task 归属与明确退出证据 `liveness=exited`/`stopReason=exited`）
都在切换 Run（`run-use`）之前完成；身份不明或回执缺 `dispatchId` 时不覆盖本地 Run 缓存，并在必要时恢复原绑定。

`codex-worker` 用规范化物理 Git 工作树根的内核 `flock` 持有写锁（从子目录与根目录启动以及 `worktree-new --remove` 均共用同一把锁）：
活跃写锁存在时直接拒绝，`--force-new` 也不会并发放行；进程被杀时锁自动释放。
续聊要求授权元数据完整（缺字段拒绝自动恢复），核对原工作树、沙箱、网络与累计耗时预算；`--schema` 按真实 JSON Schema 校验输出，`--status` 核对进程活性。Bash 超时杀掉进程后**不要直接重跑**。

### codex-review — 合并前的最后一道关

```bash
codex-review                       # 审未提交改动（含未跟踪文件）
codex-review --staged              # 只审暂存区（未暂存/未跟踪会列为未覆盖）
codex-review --base main           # base 以来的提交 + 当前工作区改动
codex-review --commit <sha>
codex-review --critical            # 手动强制深审档
codex-review --effort max          # 临时指定请求档位
codex-review --allow-empty         # 仅预批准的无改动任务
codex-review --json                # stdout 只输出结果 JSON，诊断走 stderr
```

关键设计：

- **范围与冻结快照一致。** 统一以物理 Git 工作树根目录定范围（从子目录与根目录启动结果一致）；默认包含未跟踪文件和删除/改名的两端；合并提交显式与第一父提交比较；空集前也先报告未覆盖的工作区改动。同一份冻结快照生成补丁、文件清单、二进制文件摘要与候选指纹，调用前与写回前各核验一次漂移。
- **凭据脱敏与保留期。** `.env` / `*.pem` / `*.key` 等凭据类文件进入清单、升档判定和候选指纹，但正文从保存的补丁与模型简报中脱敏省略并标为待人工核对；旧日志目录按保留期自动清理。
- **运行时 Schema 与证据核验。** 直接按同一份 `schemas/review.json` 校验响应；拒绝缺必填字段（含 `previous`）、空白证据、重复/未知引用与计数矛盾。关闭旧阻断标为 `fixed` 要求候选内容确有变化且引用位置真实存在；候选未变仅在确属误报时允许以 `false_positive` 附可复核反证关闭。
- **两级，不是一锅端。** 审查标准只在 `rules/CODEX.md` 的 `review-policy` 块维护一份；`schemas/review.json` 不重复判级细则。
- **单在途、按周期归档、尝试与有效轮次分账。** 状态记在 `.git/agent-kit/review-state.json`（v2）：同一范围锁内只允许一轮在途审查，后续并发直接返回忙；通过封存后旧轮次表只读归档，新周期用空轮次表重新计数；调用失败、超时或候选漂移记入 `attempts`，不消耗两轮有效审查上限，也绝不抹掉上次有效发现。
- **高危自动升档**，正则和档位都来自 `models.env`；请求档位、命中路径、实际档位与理由分开记录，主动 `--critical` 不记成自动升档。`--reset` / `--round` 只接受本人终端 + `AK_HUMAN_OVERRIDE=1`。

退出码：`0` 通过，`2` 参数/Git/调用/协议错误（无可用结论），`3` 超时，
`4` 有 BLOCKER 待修，`5` 两轮未过需人工拍板，`6` 本人覆盖开关被拒。

### 两轮没过时，按这个顺序查

`exit 5` 会直接把这张单子打给你，省得你在错的地方找原因：

1. **PR 粒度**。一次塞了太多耦合改动、修第 1 轮意见时又改出新边角，天然打满两轮。
   拆成两个 PR 往往就都过了。**这一层最常中。**
2. **BLOCKER 判据**。对照 `rules/CODEX.md` 的三类灰区（业务容错、缺省值、数值边界），
   看它是不是把「防御性建议」当成了「功能回归」。
3. **敏感路径正则**。确认 `AK_REVIEW_CRITICAL_PATTERN` 有没有把无关业务文件误升到深审档。
   **只有排到第 3 条才需要改 `models.env`。**

误报和升档是两件独立的事，常规档也会误报，别一卡住就去放宽正则。BLOCKER 判据是怎么调出来的见 `docs/HISTORY.md`。

## Skill 安装纪律

**Skill 元信息常驻上下文。** 主控按 Token 计费，多一个 Skill 每轮都在花钱；
流程型 Skill 还会强制自建分支、抢写代码、自行合并，和 Orca 托管直接打架。
所以按角色装，不按「越多越强」装：

| Agent | 适合装 | 不要装 |
|---|---|---|
| Claude Code（主控） | 调度类：`orchestration`、`contract-handoff`；手动触发的 `grill-local` | 编码/框架/Git 流程类（frontend-design、react 规范、TDD、using-git-worktrees、executing-plans 等） |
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
3. **派活前先侦察**：不清楚涉及哪些文件时，它先 `agy-ask` 扫仓库拿一份文件、接口与调用链清单（按复杂度展开，不硬凑行数）。
4. **大方案**：它自己写一版，同时后台 `agy-ask` 让 Gemini 独立出一版，
   然后核实 Gemini 的「推测项」，合成【共识 / 采纳 / 分歧】给你拍板。
5. **前端和文案**：它先出一版，再用 `agy-ask --copy` 请 Gemini 当顾问改。
   视觉规范和文案定了之后，前端页面/组件/样式用 `orca-worker --frontend` 派给 Antigravity。
6. **代码改动**：前端用 `orca-worker --frontend`，后端用 `orca-worker`（默认 new-child，
   Orca 自动建树并纳管）；外部终端用 `worktree-new` + `codex-worker`。
   测试、构建、装依赖由主控执行（输出先留原始退出码，展示留关键部分）；提交、推送、合并各自需要用户授权。
7. **一次要并行好几块**：有先后依赖的写 `orca-fanout plan.conf` 先 `--dry-run` 看拓扑，
   再建图/按空位推进；重复执行会复用原图，不重复派发。没依赖的直接连发几个 `orca-worker`。
   随时 `orca-status` 扫一眼全局，别自己 parse JSON。
8. **合并前**：`codex-review`。两轮不过就弹给你。
9. **测试挂了或审查报 BLOCKER**：回派给原 Codex worker（`orca-worker --resume` / `codex-worker --resume`），主控不自己改。
10. **被纠正过的错**：让 Codex 当场写成类型检查、Linter 规则或守卫测试，而不是往提示词里再堆一句。

## 装进某个项目

规则是**仓库级**的：只有跑过这条命令的仓库才加载工程规范。

```bash
cd <你的仓库>
project-init              # 写 AGENTS.md / GEMINI.md / CLAUDE.md
project-init --remove     # 卸掉
project-init --dry-run    # 只看会改什么
```

三个 CLI 各读各的文件名，`project-init` 一次都写好：

| 文件 | 谁读 | 内容 |
|---|---|---|
| `AGENTS.md` | Codex、Antigravity 都读 | `templates/routing-block.md` + `rules/CODEX.md` 执行纪律（审查分级仅在 `codex-review` 时按需加载） |
| `GEMINI.md` | Antigravity | `GEMINI.md` 全文 |
| `CLAUDE.md` | Claude Code | `CLAUDE.md` 全文 |

**为什么 `CODEX.md` 拼进 `AGENTS.md`：** Codex 只读 `AGENTS.md`，不认 `CODEX.md`；
Antigravity 也读 `AGENTS.md`，两者都不认文件内分段。为减轻常驻上下文负担，`project-init` 注入 `AGENTS.md` 时会自动剥离 `review-policy` 审查分级块（仅在运行 `codex-review` 时加载）。
原件备份独立于临时清理清单，回滚校验失败会保留原件并报告位置；同时记录原始存在状态、尾换行与托管行，卸载不会删除预存空文件、不改无尾换行字节、保留用户新增的重复 `.worktreeinclude` 行。

只动标记块之间的内容，标记外一个字都不动；重复运行就地替换，不会叠加。
这和 orchestration-kit 的 `<!-- orchestration-kit:start -->` 机制一致，两边可以共存。

**不自动改 `.git/info/exclude`。** exclude 是全仓库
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

`.worktreeinclude` 也可以放别的每树独立副本的本地配置，一行一个字面路径（不支持 glob）。
`project-init` 只增删它管的三行并记录归属，不凭摘要变化改动用户行：

```text
config/check.toml          # 版本化、无秘密的检查配置
```

不要把含真实值的 `.env` 当可复制示例；秘密走用户授权的注入，不随工作树复制。
大体积、且多个工作树可以共用的目录（只读数据集、按语义版本分区的缓存）放进 `orca.yaml` 的
`worktree.sharedDirectories`。注意 Linux 下它是软链接：数据集只读，缓存按语义版本分区，
输出目录按任务隔离；不要对共享目录跑 `git add -A`，也不要让两个工作树同时往里写。
`worktree-new` 只复制三份规则文件；项目 Skill 与验证入口请提交进仓库，子工作树里要实测生效。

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
ccf-init --rev <ref>        # 固定到指定分支/标签/提交，并记录解析后的 commit
ccf-init --from-dir <dir>   # 离线模式：从本地已检出目录校验与安装
ccf-init --remove           # 只删本脚本记录过且摘要未变的内容，手写的不动
ccf-init --dry-run          # 只校验并预演，不建目标目录、不写状态，输出固定提交命令
```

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
理由和 `project-init` 那三份文件一样。创建、上锁、替换与移除前均校验全部祖先链与最终归属，拒绝通过软链越出仓库根目录；
每个目标端在 `.ccf-init.state.json` 记录来源、固定提交、名称、相对路径与逐文件摘要；
默认拒绝覆盖非托管、已修改或来自不同仓库的同名目录（跨来源替换需显式 `--allow-source-change`）。
校验在独立与最终暂存目录执行（拦截逃出 Skill 目录的 `../` 相对引用与越界软链）；内容与归属清单共同提交，二者确认后再清备份，失败整体回滚。
旧版 `.ccf-init.state` 只有名字没有摘要，脚本会保留并提示人工核对。

## 安装

`install.sh` 建目录树、清理旧的全局规则软链、把私有 Skill 软链到各端，然后跑一次 `probe`。
它不写全局规则（那是 `project-init` 按仓库干的事），也不覆盖手写目录或指向别处的软链；
冲突与 probe 失败返回非零。`--dry-run` 是纯预览（不建目录、不 chmod、不改 `~/.bashrc`）；
PATH 不再隐式修改，需要时显式加 `--with-path`。自定义安装根目录（`AGENT_KIT`）会按实际
`$KIT/bin` 写入建议与链接。

```bash
bash ~/.agent-kit/install.sh --dry-run
bash ~/.agent-kit/install.sh --with-path
```

从旧版本升级时它会移除指向 `~/.agent-kit/rules/` 的全局软链，之后各仓库要重新跑一次
`project-init` 才有规则。

新机器从仓库拉一份：

```bash
git clone https://github.com/arkina3931/agent-kit.git ~/.agent-kit
bash ~/.agent-kit/install.sh
cd <你的代码仓库> && project-init
```

`state/` 是本机调用日志，不在版本库里，`install.sh` 会自己建。`models.env.example` 是出厂模板，
`models.env` 是本机生效值；按额度调过之后 `git status` 会显示修改，那属正常。离线自测用
`bash tests/run-tests.sh`（假 CLI，不调用付费模型、不启动训练）。

## 唯一需要你注意的坑

`codex-review` 的轮次是按**审查范围**记的，不是按 diff 内容。所以你修完之后再跑就是第 2 轮，
这是设计如此；通过后该轮封存，新范围从第 1 轮开始。如果改到一半换了整个方案，确实要重来，
由本人终端加 `AK_HUMAN_OVERRIDE=1` 传 `--reset`（脚本会拒绝非交互终端或没设环境变量的调用）。
空范围不会静默通过；只有明确批准无改动的任务才传 `--allow-empty`。
