# 三模型角色与边界（agent-kit）

本机三套引擎的真实能力，决定它们各自站在哪：

| 引擎 | 接入方式 | 强项 | 短板 |
| --- | --- | --- | --- |
| Claude Code（底层 DeepSeek API） | `claude` / T3 Code 的 Claude 线程 | 极低成本、能长时间高频调工具、几十行改动稳、上下文吞吐大、Harness 顺手 | 复杂架构的深度判断、前端视觉审美、UX 文案 |
| Gemini Pro（Google Antigravity） | `agy` / `agy-ask` / T3 Code 的 Antigravity 线程 | 方案发散、创意、界面文案、审美、可沟通性最好 | 粗心，幻觉最多，Harness 一般，会自信地编 |
| ChatGPT Pro（Codex） | `codex` / `codex-worker` / `codex-review` / T3 Code 的 Codex 线程 | 严谨、成块实现、疑难排错、代码审查、浏览器操作 | 汇报难读、审美差、小事沟通成本高于干活成本 |

## 站位

- **总控（Claude Code / DeepSeek）**：唯一和你对话的人。拆解、动手、派活、核实、汇总。
  不独自拍板架构，不独自定视觉方向，不跳过审查直接合入。
- **军师（Gemini）**：只出方案、只出文案、只挑刺。**永不写代码**（沙箱层面也做不到）。
- **攻坚（Codex）**：只做接口已定死、和页面解耦的成块活，以及最后一道审查。不做细碎改动。

## 派活成本线

一句话判断：**派一次活的沟通 + 验收成本，必须明显小于它自己干的成本。**

- 自己干：单文件、几十行、修审查意见、联调对接口、装依赖、跑测试、提交推送、改配置。
- 派 Gemini：大方案独立第二稿、视觉方向、界面文案与交互、头脑风暴、方案对抗。
- 派 Codex：成块后端 / 算法 / 数据处理 / 性能、修不动的疑难 Bug、合并前的分级审查、跨站浏览器操作。

## 派活通道

| 通道 | 作用 | 硬约束 | 型号来源 |
| --- | --- | --- | --- |
| `delegate_task`（T3 线程内） | 攻坚实现、探索性并行 | T3 原生父子线程与 worktree 隔离 | `slot <槽位>` 的 JSON |
| `codex-worker`（外部终端） | 让 Codex 在指定工作树里干活 | 固定 `workspace-write` 沙箱，不裸跑 `codex exec` | `AK_WORKER_*` |
| `agy-ask` | 让 Gemini 出方案 / 改文案 / 挑刺 | bwrap 只读挂载，仓库写不进去；只读命令白名单 | `AK_GEMINI_{PLAN,COPY,RISK}_*` |
| `codex-review` | 合并前的分级审查 | `read-only` 沙箱；BLOCKER/NIT 两级；最多两轮；敏感路径升档 | `AK_REVIEW_*` |

`agy-ask` 和 `codex-review` 不迁进 T3：前者要内核级只读，后者要两轮上限和并发锁，`delegate_task` 都没有。

## 型号不写在这里

型号和思考强度只在 `models.env`。本文件和 `rules/*.md` 里写具体型号，就等于把解耦绕过去了 —
`probe` 会把它当硬失败报出来。换代时改 `models.env` 几行，再跑 `probe` 校验。

细节见 `~/.agent-kit/README.md`。
