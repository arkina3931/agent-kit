# agent-kit — Orca 三模型工作流

一个主控负责范围、授权、预算和验收。Orca 管理派发、工作树与唤醒。具体分工可按本机可用工具和成本调整。

| 角色 | 默认职责 |
|---|---|
| Claude Code | 主控，核实关键上下文，委派项目源码改动，独立验证并交付 |
| Antigravity | 只读顾问，按需定位代码、提供独立意见，作为 worker 时实现前端 |
| Codex | 后端、算法、排错与合并前独立审查，覆盖前端和后端 |

优先使用已有订阅额度。配置、客户端可见的模型和实际执行结果分别核对，费用以本机账户及服务回执为准。

[计划验收与逐动作许可](docs/verification.md) · [研究检查示例](docs/research.md) · [项目安装](#装进某个项目)

## 目录

```text
~/.agent-kit/
├── models.env            随仓发布的型号和思考强度配置
├── lib.sh                读配置、校验槽位、解析 Orca CLI（被 bin/ source）
├── README.md             本文件
├── bin/
│   ├── agy-ask           Gemini 只读提问（侦察 / 普查 / 方案 / 文案 / 风险）
│   ├── orca-worker       Orca 会话内派活（worker-start，工作树由 Orca 纳管）
│   ├── orca-fanout       计划文件建 Task DAG，按依赖条件/验收与空位推进 worker（幂等对账）
│   ├── orca-accept       检查冻结候选，保存报告、动作申请和产物清单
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
└── state/                私有状态、调用摘要、验收记录和交接文件
```

**全局规则不建软链，按仓库注入；两个私有 Skill 由 `install.sh` 软链到用户级 Skill 目录。**
`~/.claude/CLAUDE.md`、`~/.codex/AGENTS.md`、`~/.gemini/GEMINI.md` 里没有本套件的规则软链，
所以 Orca 里那些没绑定目录的 Bot 不会被工程规范接管。只有跑过 `project-init` 的仓库才有规则。
共有的意思变了三份一起改，只针对一个模型的只写在它那份。

## 模型配置：一个文件，不写死任何地方

随仓 `models.env` 和 `models.env.example` 提供相同的发布槽位。需要个人覆盖时，将示例复制到仓库外的私有路径，用 `AGENT_KIT_MODELS` 指向该文件。脚本读取整份配置。`slot <槽位>` 显示请求值，`probe` 分开显示配置和客户端发现结果，Orca 实际生效值以启动回执中的 effective 字段为准。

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
| `probe` | 拿每个槽位去比对各 CLI 的真实可用模型列表 | 发现结果未知时提示核对，不能证明权限或额度 |

**配置缺失或为空时脚本直接拒绝启动**，退出码 1，绝不静默退回某个内置默认值。
悄悄退回默认档位，等于把「显式指定」这件事整个作废 —— 那才是最危险的失败模式。

`probe` 会调用 `rules-lint`，检查规则、模板、Skill 和 README 里有没有写回型号全名或代称（从 `models.env` 自动取），有就报硬失败。
所以解耦是被机制守住的，不是靠自觉。

`models.env` 按受限的 `KEY=VALUE` 格式解析，不当作 shell 执行：未知字段、重复键、命令替换、反引号和危险字符会被拒绝；缺项或档位不在阶梯里同样拒绝启动。切换配置后用 `probe` 复核。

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
正则非法会直接报错。命中时至少采用 `AK_REVIEW_CRITICAL_EFFORT`，
并把**请求档位、命中路径、实际档位、是否自动升档、升档原因、候选差异指纹**一起写进 `.git/agent-kit/review-state.json`。
事后想确认「这次到底是不是深审了」，看状态文件就是审计线索。

`--critical` 手动指定深审，`--effort` 覆盖请求档位。组合使用时取较高档位，手动指定不计作自动升级。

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

范围不明确或需要独立线索时用 `--recon` 返回文件、行号、签名和约束。主控核实关键证据后再派工。

关键设计：**只读与隔离靠内核和脚本保证，不靠模型自觉。** `bwrap` 只挂载必要的系统目录（只读）、
**只读的项目输入**（默认挂载和显式目录都递归遮蔽 `.env` / `*.pem` / `*.key` 等常见凭据文件，遮蔽 Git 元数据。用 `--include <相对路径>` 可进一步缩小范围）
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

### 依赖与证据

Task 完成后，从派发工作树产生独立证据。参见[配置、执行与恢复示例](docs/verification.md)。

| 依赖 | 调度器及 worker 启动前的要求 |
|---|---|
| `up` 或 `up:accepted` | 绑定当前项目、计划、Run、任务说明、唯一末次 Dispatch 和候选。检查按注册表的 `expectExit` 完成，输入与产物可重算 |
| `up:reported` | 有独立的非空文本报告，角色和摘要相符。负结果可交给汇总任务 |
| `up:approved` | 已通过精确验收，下游声明 `action`、`target`、`budget`、`unit`。独立决策匹配本次请求且未过期、未消费、未超额 |

`orca-accept --kind approved` 生成申请。`--approve-by` 文本没有授予权限的作用。审批和验收目录要由宿主隔离。未配决策通道时停在等待状态。真实外发和付费动作还需要执行服务独立授权。

上传简报含本次意图和交接路径。恢复时核对远端完整说明及依赖，丢回执且列表迟到或证据缺失时等待对账。下游开始前执行 `orca-accept --verify-handoff` 复核实际文件。任务、工作树和并发名额在启动前预留，回执不明时保留。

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
| 终态且明确退出，所有活性字段一致 | 还需核对整条尝试链及工作树 | 重派该 Task（`orca-worker --retry-of`），默认沿用原工作树并保留未提交改动，或交用户 |
| `escalation` + `stopReason=lost` | 不确定是否还活着 | **先 `worker-show`**。原 agent 可能还在跑，贸然重派会变成两个 worker 抢一个工作树 |
| `liveness=unverifiable` | 查不到活性 | 同上，**不授权**自动重派；把不确定说给用户 |

同一条 `--retry-of` 链上**三次起不来**就熔断（`circuit_broken`），Task 判失败。
这时不要换 Run／换 Task 绕过去，读回执交给用户。
Orca 的 `succeeded` 只表示委派做完了；finding、测试结果和下一阶段放行是独立的验收判断，
本地验收记录（`state/orca/evidence/`）未通过时下游保持等待。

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
Run、任务说明、重派归属和活性预检
都在切换 Run（`run-use`）之前完成；身份不明或回执缺 `dispatchId` 时不覆盖本地 Run 缓存，并在必要时恢复原绑定。

`codex-worker` 用规范化物理 Git 工作树根的内核 `flock` 持有写锁（从子目录与根目录启动以及 `worktree-new --remove` 均共用同一把锁）：
活跃写锁存在时直接拒绝，`--force-new` 也不会并发放行；进程被杀时锁自动释放。
续聊要求授权元数据完整（缺字段拒绝自动恢复），核对原工作树、沙箱、网络与累计耗时预算；失败、超时和没有返回新 ID 的续聊仍结算。`--schema` 按本地支持的 JSON Schema 子集校验，`$ref` 等未实现关键字会被拒绝，`--status` 核对进程活性。Bash 超时杀掉进程后**不要直接重跑**。

`codex-worker` 与 `agy-ask` 不长期保存原始 stderr。后台回复是私有产物，路径分别为 `state/codex/<run_id>.log.reply` 和 `state/agy/<run_id>.log.reply`，按敏感内容管理。

### codex-review — 合并前的最后一道关

```bash
codex-review                       # 审未提交改动（含未跟踪文件）
codex-review --staged              # 只审暂存区（未暂存/未跟踪会列为未覆盖）
codex-review --base main           # base 以来的提交 + 当前工作区改动
codex-review --commit <sha>
codex-review --critical            # 手动强制深审档
codex-review --effort max          # 临时指定请求档位
codex-review --allow-empty         # 仅预批准的无改动任务
codex-review --task-id "结算" --repro-check /opt/team-checks/repro
codex-review --verify --task-id "结算" --repro-check /opt/team-checks/repro
codex-review --json                # stdout 只输出结果 JSON，诊断走 stderr
```

关键设计：

- **范围与冻结快照一致。** 统一以物理 Git 工作树根目录定范围（从子目录与根目录启动结果一致）；默认包含未跟踪文件和删除/改名的两端；合并提交显式与第一父提交比较；空集前也先报告未覆盖的工作区改动。同一份冻结快照生成补丁、文件清单、二进制文件摘要与候选指纹，调用前与写回前各核验一次漂移。
- **凭据脱敏与保留期。** `.env` / `*.pem` / `*.key` 等凭据类文件进入清单、升档判定和候选指纹，但正文从保存的补丁与模型简报中脱敏省略并标为待人工核对；旧日志目录按保留期自动清理。
- **关闭阻断需要独立复现。** 两轮都传同一仓外绝对路径 `--repro-check`。程序以本轮变更文本的只读副本为工作目录，从 stdin 读取原 BLOCKER 的 JSON。退出 1 表示复现，0 表示未触发，其余保持待核。修复要求 1→0、同一文件有改动且证据指向已审查的内容。误报要求独立反证 0→0。未提供程序时，内建复算仅处理能完整解析的单条 Python 整数字面量除零问题。其他情况交独立复核，模型声明和无关变更不能关闭问题。
- **重大疑点单列。** `needs_check` 可在首轮提出，含凭据或二进制等未覆盖内容的审查也保留待核。独立验收失败不得由 NIT 放行。审查标准见 `rules/CODEX.md` 中的 `review-policy`。
- **同一任务互斥，范围分别记录。** v3 状态保存在工作树的 Git 目录 `agent-kit/review-state.json`。原始 UTF-8 任务 ID、工作树和审查范围参与身份。通过后封存，新周期重新计数。调用失败、超时或候选漂移只记录尝试。交付前用相同范围、任务和复现程序运行 `codex-review --verify`，不调用模型。旧格式记录无法证明当前候选通过。

- **高危自动升档**，正则和档位都来自 `models.env`；请求档位、命中路径、实际档位与理由分开记录，主动 `--critical` 不记成自动升档。`--reset` / `--round` 只接受本人终端 + `AK_HUMAN_OVERRIDE=1`。

退出码：`0` 通过，`2` 待核、并发忙或 Git/调用/协议错误（无可用结论），`3` 超时，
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

按角色和任务选择 Skill。主控保留调度、契约和手动澄清，前端按技术栈加载，后端和审查按需加载调试、测试和验证工具。避免与 Orca 重复管理工作树、合并和唤醒。`probe` 只检查候选路径和风险项，加载情况要在各端核实。详见 [Skill 清单与版本核对](skills/README.md)。

## 日常怎么用

1. 按项目安装并核对规则。直接提问照常回答，用户要求先看方案就停在方案。
2. 路径明确时只读最小上下文。需要独立意见、证据矛盾或风险较高时才并行起草方案或请文案顾问。普通分歧按事实收敛。
3. 由 worker 修改源码和测试。跨端并行或交接既有接口时用 `contract-handoff` 固定版本。依赖任务先预览计划，按事件推进，唤醒后先对账。
4. 交付前在同一候选上核对检查和审查。原失败样例交执行者修复，首次无进展改用独立诊断，无新证据、超预算或两轮仍阻断就暂停相关分支。
5. 分别汇报结果、验证、成本与缺口。提交、推送、发布、合并和删除等逐动作授权。

## 装进某个项目

在目标 Git 工作树运行 `project-init`，将三端规则写入仓库根目录。先预览，再写入，派工前到实际执行的工作树核对模板。

```bash
project-init --dry-run
project-init
project-init --check
```

| 文件 | 目标端 | 写入内容 |
|---|---|---|
| `AGENTS.md` | Codex、Antigravity | `templates/routing-block.md` 与 `rules/CODEX.md` 的执行纪律。审查分级由 `codex-review` 按需加载 |
| `GEMINI.md` | Antigravity | `rules/GEMINI.md` |
| `CLAUDE.md` | Claude Code | `rules/CLAUDE.md` |

`project-init --check` 只读比较三份托管块与当前模板，缺失或不一致时退出 2。它不接管已有文件，也无法证明客户端实际加载了这些规则。检查客户端的有效规则时还应考虑全局设置、子目录和本地覆盖。

**更新与卸载。** 重复运行 `project-init` 更新标记块。每个工作树在自己的 Git 管理目录下保存 `agent-kit/project-init.json`，其中包含安装 ID、原文件字节与权限、标记摘要和托管行。该记录按私有文件保管。切换分支后仍沿用同一记录。`project-init --remove` 恢复此次安装前的内容，保留块外手写内容、预存空文件及后来追加的同名清单行。缺少可信记录、托管块已改或归属不明时拒绝操作。提交过程中出错会尝试回滚，恢复失败时输出原件副本位置。

旧版按分支保存的记录保留供核对。旧项目直接卸载时若缺少新版记录会被拒绝。重新安装前先核对当前文件，首次新版安装以当时的完整内容作为原件，日后卸载会恢复当时已有的标记块。

### 子工作树如何取得规则

根据 [Orca 本地工作树配置文档](https://api.onorca.dev/docs/model/orca-yaml)，复制规则与源文件取自 Orca 登记的**主工作树**。创建子树时只复制主树中已存在且被 Git 忽略的匹配项，已有目标会保留。已跟踪的文件由 Git 按所选提交带入，因此主树里尚未提交的标记修改可能不会出现。建树后请在子树运行 `project-init --check`，并核对项目 Skill、实际检查程序与所用注册表的版本。

`project-init` 只维护 `.worktreeinclude` 中的三个字面路径 `AGENTS.md`、`GEMINI.md`、`CLAUDE.md`。Orca 还支持匹配模式和对模式匹配结果的排除规则。注释必须独立成行，行尾注释会成为路径的一部分。以下示例只选择已忽略的本地测试配置。

```text
# 无真实凭据的本地测试配置
config/local/*.toml
!config/local/private.toml
```

在主树用 `git check-ignore -- config/local/example.toml` 核对忽略状态。脚本不会自动更改所有工作树共享的 `info/exclude`。手写文件若被忽略，切换到跟踪同名文件的分支可能覆盖它，先确认已妥善保全。敏感凭据通过获准的渠道注入，不加入复制清单。

`orca.yaml` 的 `worktree.sharedDirectories` 也要求源目录存在且已被忽略。它创建指向主树的链接，写入会改变共享内容。只共享受到保护的只读数据或已有独立写入策略的缓存。各任务输出放在独立目录。使用项目 setup 时，核对的是**新树**中的 `orca.yaml` 和本地策略，`wait-for-setup` 只控制启用 setup 时的启动顺序。

### 外部终端建树

Orca 会话内由 Orca 纳管工作树。在外部终端使用 `worktree-new /path/to/repo feat-x`。创建失败会报告目标与分支现状，保留目录及分支，不做全局清理。

创建成功后，脚本只补缺失的普通规则文件，保留已跟踪的旧规则和手写文件。若主树使用了套件模板，会核对子树的托管块。它还比较主树与子树的三份规则、`.agents/skills/`、`.claude/skills/`、`scripts/check.sh` 和 `.agent-kit/checks.json`。发现差异或无法确认时退出 2，子树保留在错误输出所示位置。核对通过时标准输出仅含新树路径。其他项目自定义入口与仓外注册表需要单独核对。

## 按仓库挂载 Skill：`ccf-init`

默认目标是项目的 `.agents/skills/`，加 `--claude` 选择 `.claude/skills/`。先检查来源、附带脚本、许可和引用。安装后分别在实际客户端核对可见名称与正文版本，尤其留意同名的全局 Skill。详见 [Skill 选择与核对](skills/README.md)。

```bash
# 远程研究预设先预览。审核后将 REVIEWED_COMMIT 设为完整提交 ID
ccf-init --dry-run research
ccf-init --rev "$REVIEWED_COMMIT" research

# 其他来源可列出可用项，指定多个名称，或用 --all 明确选择全部
ccf-init owner/repo --list
ccf-init --dry-run --rev "$REVIEWED_COMMIT" 'owner/repo#skill-a,skill-b'

# 离线仓库从选定提交导出，先预览
ccf-init --dry-run --from-dir "$LOCAL_SOURCE" --rev "$REVIEWED_COMMIT" 'owner/repo#skill-a'

# 仅卸载当前目标端可证明归属且内容未改的项目
ccf-init --remove
```

默认的远程 `research` 预设只辅助项目梳理与低成本短跑。安装必须提供完整的 40 或 64 位提交 ID。自定义仓库的 `--rev` 可指定提交、标签或分支。离线 `--from-dir` 指向 Git 工作树根时，脚本通过 `git archive` 和 `tar` 只读导出所选提交的 `skills/`，默认选择 HEAD，不使用未提交修改。普通未版本化目录仅可在省略 `--rev` 时使用，记录为 `local-unversioned`。

**整批预检。** 在隔离目录核对每项的名称、包内 Markdown 相对引用、软链与脚本可读性，再校验全部目标路径与归属。缺一项、存在手写目录或托管内容被改时，整批不安装。更换来源需显式指定 `--allow-source-change`。预览不写目标目录或状态，静态校验不会执行第三方脚本。

目标目录下的最终暂存副本复核通过后才逐项替换。所有项目的版本、路径与逐文件摘要一并写入 `.ccf-init.state.json`。替换或状态写入失败会尝试回滚本批，无法安全恢复时保留原件并报告位置。多次目录替换无法保证其他进程看不到中间状态，避免在安装过程中同时加载或修改这些目录。旧版 `.ccf-init.state` 仅含名称，需人工核对。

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

## 离线检查

从仓库根目录运行 `scripts/check.sh` 做语法、规则、配置和关键路径检查。`scripts/check.sh --full` 另跑原有断言、第三轮附件用例、授权与恢复回归以及独立的审查、worker 和安装测试。Linux 环境需要 Bash、Python 3、Git、jq、flock、timeout、tar 等常见 GNU 工具。真实沙箱用例还需要可用的 bwrap。用 `python3 -I tests/round3.py . --only R08 R11 R16 R21` 可以复测指定场景。

测试使用临时 HOME、Git 仓库和模拟服务，不接真实模型。仓库 CI 入口仅手动触发，使用同一套完整检查。没有安装 hook、改分支保护或启用发布。`state/` 只保存本机运行所需的私有状态与证据，不提交。

## 审查周期

`codex-review` 的轮次是按**审查范围**记的，不是按 diff 内容。所以你修完之后再跑就是第 2 轮，
这是设计如此；通过后该轮封存，新范围从第 1 轮开始。如果改到一半换了整个方案，确实要重来，
由本人终端加 `AK_HUMAN_OVERRIDE=1` 传 `--reset`（脚本会拒绝非交互终端或没设环境变量的调用）。
空范围不会静默通过；只有明确批准无改动的任务才传 `--allow-empty`。
