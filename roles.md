# 三模型角色与边界（agent-kit）

本机三套引擎的真实能力，决定它们各自站在哪：

| 引擎 | 计费 | 接入方式 | 强项 | 短板 |
| --- | --- | --- | --- | --- |
| Claude Code（底层 DeepSeek API） | **按 Token 计费** | `claude` / Orca 会话里的 Claude 线程 | 意图理解、调度编排、汇报可读性、壳命令操作 | 复杂架构判断、前端视觉审美、UX 文案；读大文件烧钱 |
| Gemini Pro（Google Antigravity） | 包月订阅 | `agy` / `agy-ask` / Orca 的 antigravity worker | 方案发散、创意、界面文案、审美、仓库侦察 | 粗心，幻觉最多，Harness 一般，会自信地编 |
| ChatGPT Pro（Codex） | 包月订阅 | `codex` / `orca-worker` / `codex-worker` / `codex-review` | 严谨、全量编码、疑难排错、代码审查、浏览器操作 | 汇报难读、审美差 |

## 计费结构决定分工

**只有主控在花钱。** Codex 和 Gemini 都是包月订阅，用多少都不额外计费。
所以判据不是「谁做得更好」，而是 **「这份上下文和推理，必须花我的 Token 吗？」**

- **包月层做**：读代码找上下文、设计大方案、写全部代码（含几行小改）、写测试、修审查意见、
  修测试报错、界面文案与视觉。
- **主控只做**：建工作树、拼简报、派活、跑壳命令（测试/构建/提交）并截断输出、汇报。

## 站位

- **主控（Claude Code / DeepSeek）**：极薄调度器，唯一和用户对话的人。
  拆解、派活、验收、汇报。**不写项目源码**，不独自拍板架构，不独自定视觉方向。
- **军师（Gemini）**：出方案、改文案、挑刺，外加**仓库侦察**（派活前先扫出文件清单）。
  **永不写代码**（沙箱层面也做不到）。
- **执行（Codex）**：所有代码实现，不论大小。以及疑难排错、合并前审查、跨站浏览器操作。

## 派活通道

| 通道 | 作用 | 硬约束 | 型号来源 |
| --- | --- | --- | --- |
| `orca-worker`（Orca 会话内） | 攻坚实现、并行开发 | Orca 纳管工作树/终端/Diff；`worker_done` 回报；不轮询 | `AK_WORKER_*` + `AK_ORCA_AGENT` |
| `codex-worker`（外部终端） | 同上的无面板版本 | 固定 `workspace-write` 沙箱，不裸跑 `codex exec` | `AK_WORKER_*` |
| `agy-ask` | 侦察、方案、文案、挑刺 | bwrap 只读挂载，仓库写不进去；只读命令白名单 | `AK_GEMINI_{PLAN,COPY,RISK}_*` |
| `codex-review` | 合并前的分级审查 | `read-only` 沙箱；BLOCKER/NIT 两级；最多两轮；敏感路径升档 | `AK_REVIEW_*` |

`agy-ask` 和 `codex-review` 不迁进 Orca 编排：前者要内核级只读，后者要两轮上限和并发锁，
Orca worker 都没有。只读会诊固定走 `codex-worker --readonly`。

## 型号不写在这里

型号和思考强度只在 `models.env`。本文件和 `rules/*.md` 里写具体型号，就等于把解耦绕过去了 —
`probe` 会把它当硬失败报出来。换代时改 `models.env` 几行，再跑 `probe` 校验。

细节见 `~/.agent-kit/README.md`。
