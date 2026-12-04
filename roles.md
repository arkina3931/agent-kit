# 三模型角色与边界（agent-kit）

本机三套引擎的真实能力，决定它们各自站在哪：

| 引擎 | 计费 | 接入方式 | 强项 | 短板 |
| --- | --- | --- | --- | --- |
| Claude Code（底层 DeepSeek API） | **按 Token 计费** | `claude` / Orca 会话里的 Claude 线程 | 意图理解、调度编排、汇报可读性、壳命令操作 | 复杂架构判断、前端视觉审美、UX 文案；读大文件烧钱 |
| Gemini Pro（Google Antigravity） | 包月订阅 | `agy` / `agy-ask`（只读）/ `orca-worker --frontend`（写前端） | 方案发散、创意、界面文案、审美、仓库侦察；前端页面与样式实现 | 粗心，幻觉最多，Harness 一般，会自信地编；后端不可靠 |
| ChatGPT Pro（Codex） | 包月订阅 | `codex` / `orca-worker` / `codex-worker` / `codex-review` | 严谨、后端与算法编码、疑难排错、全代码审查、浏览器操作 | 汇报难读、审美差 |

## 计费结构决定分工

**只有主控在花钱。** Codex 和 Gemini 都是包月订阅，用多少都不额外计费。
所以判据不是「谁做得更好」，而是 **「这份上下文和推理，必须花我的 Token 吗？」**

- **包月层做**：读代码找上下文、设计大方案、写代码、写测试、修审查意见、修测试报错、
  界面文案与视觉。
- **主控只做**：建工作树、拼简报、派活、跑壳命令（测试/构建/提交）并截断输出、汇报。

## 站位

- **主控（Claude Code / DeepSeek）**：极薄调度器，唯一和用户对话的人。
  拆解、派活、验收、汇报。**不写项目源码**，不独自拍板架构，不独自定视觉方向。
- **军师 + 前端（Gemini/Antigravity）**：两种形态。
  - **只读顾问**（`agy-ask`，bwrap 沙箱）：出方案、改文案、挑刺、仓库侦察。物理上写不了文件。
  - **前端实现**（`orca-worker --frontend`，Orca 独立 worktree）：写页面、组件、样式、交互。
    只改前端目录，不碰后端，不改已冻结契约。
- **后端 + 审查（Codex）**：后端 API、数据模型、算法、基础设施、疑难排错；
  以及**合并前审查全部代码**，包括 Antigravity 写的前端。

## 派活通道

| 通道 | 作用 | 硬约束 | 型号来源 |
| --- | --- | --- | --- |
| `orca-worker --frontend`（Orca 会话内） | 前端页面 / 组件 / 样式 / 交互 | 只写前端目录；不改契约；跑前端构建 | `AK_FRONTEND_*` + `AK_ORCA_GEMINI_AGENT` |
| `orca-worker`（Orca 会话内） | 后端 / 算法 / 疑难排错 | Orca 纳管工作树/终端/Diff；`worker_done` 回报；不轮询 | `AK_WORKER_*` + `AK_ORCA_AGENT` |
| `orca-worker --hard`（Orca 会话内） | 重要问题攻坚：不可逆迁移、并发/状态机、安全边界、跨模块重构 | 必须显式传 `--hard`；拿不准就用日常档 | `AK_HARD_*` + `AK_ORCA_AGENT` |
| `orca-fanout`（Orca 会话内） | 有依赖顺序的多任务并行 | 先生成 Task DAG 再按层起 worker；顺序由 `deps` 守，不靠 worker 自律 | 各 Task 自己的槽位 |
| `orca-status`（Orca 会话内） | 看全局：worker / Task / 决策门 | 只读；主控不 parse 原始 JSON | 无（不派活） |
| `codex-worker`（外部终端） | 同上的无面板版本 | 固定 `workspace-write` 沙箱，不裸跑 `codex exec` | `AK_WORKER_*` |
| `agy-ask` | 侦察、方案、文案、挑刺 | bwrap 只读挂载，仓库写不进去；只读命令白名单 | `AK_GEMINI_{PLAN,COPY,RISK}_*` |
| `codex-review` | 合并前的分级审查 | `read-only` 沙箱；BLOCKER/NIT 两级；最多两轮；敏感路径升档 | `AK_REVIEW_*` |

**并行的单位是 Run，不是 worker。** 所有 worker 默认进同一个 Run，Task 列表、群组地址、
决策门才收得拢。一个 CLI 会话同一时刻只被围栏在一个 Run 上（跨 Run 写入会被
`consumer_fenced` 拒绝），所以 `orca-worker` 先跟着围栏走，只有显式 `--new-run` 才另起。

`agy-ask` 和 `codex-review` 不迁进 Orca 编排：前者要内核级只读，后者要两轮上限和并发锁，
Orca worker 都没有。只读会诊固定走 `codex-worker --readonly`。
前端写代码不要用 `agy-ask`（它写不了），要用 `orca-worker --frontend`。

## 型号不写在这里

型号和思考强度只在 `models.env`。本文件和 `rules/*.md` 里写具体型号，就等于把解耦绕过去了 —
`probe` 会把它当硬失败报出来。换代时改 `models.env` 几行，再跑 `probe` 校验。

细节见 `~/.agent-kit/README.md`。
