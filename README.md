# agent-kit — T3 Code 三模型工作流

本机三套引擎各干各的强项，总控只跟你一个人说话。

| 引擎 | 计费 | 位置 |
| --- | --- | --- |
| Claude Code | **按 Token 计费**（DeepSeek API） | 极薄调度器：侦察派活、跑壳命令、验收、汇报 |
| Gemini Pro | 包月订阅（Antigravity） | 军师 + 侦察兵：扫仓库、方案发散、视觉方向、界面文案 |
| ChatGPT Pro | 包月订阅（Codex CLI） | 执行层：**全部代码编写**、疑难排错、合并前审查 |

**计费结构决定分工。** 只有主控在花钱，另外两家都是包月订阅，
所以重上下文阅读、重推理编码全部下沉给订阅层，主控只保留最轻的调度与验收。
主控**不写项目源码** —— 包括几行的小改和修审查意见。

## 目录

```text
~/.agent-kit/
├── models.env            唯一真相来源：所有型号与思考强度都在这里
├── lib.sh                读配置、校验槽位（被 bin/ source）
├── roles.md              角色与边界（三模型的真实强弱项、派活成本线）
├── README.md             本文件
├── bin/
│   ├── agy-ask           Gemini 只读提问（方案 / 文案 / 风险）
│   ├── codex-worker      Codex 工作树沙箱执行
│   ├── codex-review      合并前分级审查，最多两轮
│   ├── worktree-new      为一次派活单开工作树
│   ├── project-init      把路由块写进某个仓库（AGENTS.md + CLAUDE.md 指针）
│   ├── slot              把 models.env 的槽位翻译成 delegate_task 的 target JSON
│   └── probe             开工前探测：槽位是否还指向真实可用的模型
├── rules/
│   ├── CLAUDE.md         → ~/.claude/CLAUDE.md（主控 + 路由表）
│   ├── CODEX.md          → ~/.codex/AGENTS.md（执行与审查纪律）
│   └── GEMINI.md         → ~/.gemini/GEMINI.md（军师与文案纪律）
├── schemas/review.json   审查输出的 JSON schema
├── templates/            路由块模板（写进仓库 AGENTS.md 用）
└── state/                每次调用的完整日志
```

规则文件用软链生效，共有的意思变了三份一起改，只针对一个模型的只写在它那份。

## 模型配置：一个文件，不写死任何地方

型号每两个月换一轮，所以**型号和思考强度只在 `models.env` 里出现一次**。
脚本和规则文件只认能力槽位，换代时改这几行、跑一次 `probe` 就完事。

```bash
AK_WORKER_MODEL="gpt-6.2-astra"        AK_WORKER_EFFORT="xhigh"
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

### 敏感路径自动升档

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
| T3 托管线程（有 `delegate_task`） | `delegate_task` | 原生父子线程树，手机可见，完成自动唤醒，不用轮询 |
| 外部终端 / SSH（没有） | `codex-worker` | 脚本侧没有别的路 |

`delegate_task` 的 `target` **不要手写型号**，用桥接脚本：

```bash
slot worker        # {"providerInstanceId":"codex","model":"...","options":{"reasoningEffort":"..."}}
slot review --model
slot --list        # 全部槽位
```

`slot` 读的是 `models.env`，所以「delegate 会绕开单点真相」这个问题被堵上了。
`probe` 仍会扫描 `rules/` 和 `templates/` 里有没有人把型号写回去。

T3 里派攻坚时记住三条：

- `isolation: "worktree"` —— 需要独立工作树时必须传。不传默认 `shared`，和父线程抢同一份文件。
- 默认异步，**别加 `mode: "wait"`**。工具自己写着：完成会唤醒本线程，不要等、不要轮询。
- `role` 按性质填：`implementation` / `research` / `review` / `design` / `test` / `general`。

`agy-ask` 和 `codex-review` **不迁**：前者靠 bwrap 内核只读，后者靠两轮上限、升档和 flock，
`delegate_task` 一个都给不了。

### codex-worker — 外部终端让 Codex 干活

```bash
worktree-new myrepo feat-x          # 先单开一个工作树
codex-worker /path/to/repo.worktrees/feat-x "<任务+接口+验收>"
codex-worker --resume <threadId> <工作树> "<追加>"
codex-worker --no-wait <工作树> "<长任务>"          # 起了线程就返回
codex-worker --direct <工作树> "<任务>"             # 单次走黑盒
codex-worker --readonly <目录> "<简报>"             # 只读会诊（强制 direct）
```

**默认走 T3 通道。** 线程落在 T3 Code 面板里，手机上能实时看进度、翻 Diff、随时接管。
型号和档位仍由 `models.env` 通过 `--model` 和 `--option reasoningEffort` 显式传，
所以「面板可见」和「单点锁型号」两全。

分两段跑，这是避开 Bash 超时的关键：

1. `t3 thread start` 不带 `--wait`，**2 秒内**拿回 threadId（实测）
2. 轮询 `t3 thread show` 直到 `status=completed`，取最后一条 assistant 消息

直接 `--wait` 会把整个攻坚任务塞进一次调用，`xhigh` 跑 15 分钟必然撞超时。

关键设计：**绝不裸跑 `codex exec`。** 它默认完全访问。

| 通道 | 只读保护 | 面板可见 | 何时用 |
|---|---|---|---|
| `t3`（默认） | 只有 provider 自己的权限模式 | 有 | 常规攻坚，尤其是你要在手机上盯 |
| `direct` | **内核级** `-s read-only` / `workspace-write` | 无 | `--readonly` 会诊、SSH 无头、T3 没起 |

`--readonly` 会自动切到 `direct` —— T3 里没有内核级只读保护，不能让「只读」变成「可写」。

**T3 不可达时硬失败，绝不回退。** 配置说 `t3` 却没连上，脚本 `exit 1` 并告诉你端口。
静默退回黑盒，你在手机上会以为任务还在跑。

简报里强制要求它改完自己跑一遍验证，并按「做了什么 / 验证 / 没做」三段汇报。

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

## 日常怎么用

1. **你在 T3 Code 里只盯一条主线程**（Claude Code）。它是调度器，**不写代码**。
2. **派活前先侦察**：不清楚涉及哪些文件时，它先 `agy-ask` 扫仓库拿一份 ≤20 行的文件与接口清单。
3. **大方案**：它自己写一版，同时后台 `agy-ask` 让 Gemini 独立出一版，
   然后核实 Gemini 的「推测项」，合成【共识 / 采纳 / 分歧】给你拍板。
4. **前端和文案**：它先出一版，再用 `agy-ask --copy` 请 Gemini 当顾问改。
   视觉规范和文案定了之后，落地派给 Codex。
5. **所有代码改动**（含几行小改、修审查意见）：`worktree-new` 开工作树，派给 Codex。
   测试、构建、装依赖、提交由主控执行，但输出只留末尾 30 行。
6. **合并前**：`codex-review`。两轮不过就弹给你。
7. **测试挂了或审查报 BLOCKER**：回派给原 Codex 线程（`--resume` / `t3 thread send`），主控不自己改。
8. **被纠正过的错**：让 Codex 当场写成类型检查、Linter 规则或守卫测试，而不是往提示词里再堆一句。

## 装进某个项目

全局规则对所有仓库生效。某个仓库需要自己的约定时，把路由块写进去：

```bash
project-init <仓库>       # 写 AGENTS.md 和 CLAUDE.md 指针，只动标记块之间的内容
project-init --remove     # 卸掉
```

重复运行就地替换，不会叠加；标记外的内容一个字都不动。这和 orchestration-kit 的
`<!-- orchestration-kit:start -->` 机制一致，所以两边可以共存。

## 安装

`install.sh` 做了这些事：建目录树、软链三份规则、把 `bin/` 加进 PATH、跑一次 `probe`。
它不改任何已有文件的内容，只加软链和 PATH 行（重复运行是幂等的）。

```bash
bash ~/.agent-kit/install.sh
```

新机器从仓库拉一份：

```bash
git clone https://github.com/arkina3931/agent-kit.git ~/.agent-kit
bash ~/.agent-kit/install.sh
```

`state/` 是本机调用日志，不在版本库里，`install.sh` 会自己建。`models.env` 进仓库的是出厂
配置，本机按额度调过之后 `git status` 会显示它已修改，那属正常。

## 唯一需要你注意的坑

`codex-review` 的轮次是按**审查范围**记的，不是按 diff 内容。所以你修完之后再跑就是第 2 轮，
这是设计如此。如果改到一半换了整个方案，用 `--reset` 从第 1 轮重新开始。
