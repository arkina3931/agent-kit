# 计划任务的验收与授权

## 信任边界

这些脚本核对本地 Orca 的派发、文件和决策记录。运行前请将 kit、模板、检查注册表、检查程序、期望值和决策目录置于 worker 无权修改的位置。允许下游只读所需的交接文件。验收目录的私有权限、内容摘要和只读副本能减少误操作，无法防止同一系统用户改写目录或替换程序。真实发布工具、数据权限和算力上限还要由宿主或服务端独立执行。没有隔离条件时只生成待确认清单，不给 worker 外发或计费权限。

`orca-accept` 面向本版本 `orca-fanout` 创建的计划任务。独立的命令行检查可以直接运行，不能凭裸布尔值导入计划。该版本按当前候选放行，没有历史快照放行开关。请使用相同的主工作树、kit 状态目录和本地 Orca 环境恢复原图。

## 从检查到交接

给生产者声明 `check-id = "smoke"`，也可在简报写 `判定：check:smoke 全过`。两处同时填写时须一致。旧式命令判定仍可用，由主控负责选择并审定对应的注册表检查。脚本不解析或执行简报里的指令。把注册表放在项目和候选树之外，下面是一个示例。

```json
{
  "version": "1",
  "checks": {
    "smoke": {
      "argv": ["python3", "-I", "/opt/team-checks/smoke.py"],
      "files": ["expected.json"],
      "expectExit": 0
    }
  }
}
```

`files` 列出其他固定依赖，相对路径从注册表所在目录解析。程序、绝对文件参数和这些依赖都参与版本核对。解释器动态导入、远端数据和间接读取的环境依赖需由检查维护者另行固定。`expectExit` 允许 0 到 255 的整数，默认 0。超时、无法调用或被信号终止均无法满足预期退出条件。

先预览，再派工。收到完成事件后，使用实际的 Run、Task、Dispatch 和派发工作树。以下变量由调度回执与项目设定提供。

```bash
orca-fanout --dry-run plan.conf
orca-fanout --json plan.conf

orca-accept --run "$RUN" --task "$UPSTREAM" --dispatch "$DISPATCH" \
  --tree "$TREE" --registry "$REGISTRY" --check-id smoke \
  --input "$DATA" --artifact "$RESULT" --snapshot-tree --json

orca-accept --kind reported --run "$RUN" --task "$UPSTREAM" \
  --dispatch "$DISPATCH" --tree "$TREE" --report-file "$REPORT" --json

orca-fanout --json plan.conf
```

- `accepted` 需要独立检查通过。`--tree` 必填。检查目录包含 Git 已跟踪和未忽略的新文件，排除受保护路径，不带 Git 元数据。软链和子模块需先单独核实。检查程序只得到精简环境，可将临时输出写入 `AK_CHECK_OUTPUT`，不应修改候选。`--input` 和 `--artifact` 逐个绑定已有文件，允许重复。本地检查没有网络或进程级隔离，只使用可信入口和获准数据。原始标准输出与错误输出不进入记录。
- `reported` 要求 `--report-file` 是可读、非空白、无 NUL 的 UTF-8 文本。业务检查可以失败，仍可交付负结果。有效报告与实现验收分别保存。内容的真实性、输入范围和缺口仍需独立核对。
- 记录写在 `state/orca/evidence/<planKey>/<taskId>/<kind>/`。相同任务每次另存摘要文件，原子更新该类的 `current`。旧版 `acceptance/` 不改写也不自动授权。`--snapshot-tree` 另存按内容寻址的只读补丁和清单。变更涉及常见凭据、无法确定归属的改名或二进制时，过滤相应文件并设置 `needsCheck=true`。即使不生成补丁，依赖也会暂停。路径过滤无法发现普通文件里硬编码的秘密，应在授权输入上先做数据检查。
- `orca-accept` 成功写入符合目标的记录返回 0。检查未通过或报告无效返回 4。参数、前提、系统或查询错误返回 1 或 2。`passed` 只指业务检查，调度还会核对 `needsCheck`、版本、归属和实物。
- 调度时核对最新且唯一的派发链、终态和退出信息、候选、输入、检查版本、角色及完整文件摘要。交接路径在原始 spec 中固定。支持协调者预告的版本还需成功写入说明。对仅活跃 worker 可写进度的版本，直接使用简报中约定的只读清单。具体参数以本机 `orca orchestration task-update --help` 和 [Orca 编排文档](https://api.onorca.dev/docs/cli/orchestration) 为准。
- 启动前 `orca-worker` 会重新核对证据。下游在**自己的工作树**中运行 `orca-accept --verify-handoff "$MANIFEST" --run "$RUN" --task "$CONSUMER"`。命令重新查询派发链，复核候选、检查、输入、产物和补丁基线。对于已批准的动作，还会比对决策和消费回执，不会再次扣减额度。执行环境需要对相关记录、原候选和已授权输入的只读访问权。若无法复核、许可已撤销或到期，停止并报告。命令不会应用补丁、合并或提交。

## 一份决定只对应一个动作

下面的计划片段以 `up` 为已验收的上游。一次动作只能有一个批准来源，可同时有其他验收或报告前提。预算使用正整数，不能跨单位换算。

```toml
[task.scale]
title = "小规模扩算"
slot = "worker"
spec = "scale.md"
deps = ["up:approved"]
writes = ["results/pilot/"]
action = "scale"
target = "pilot"
budget = 2
unit = "jobs"
```

`orca-fanout` 在前提满足时生成 `state/orca/requests/<requestId>.json`，尚未批准时列入 `waiting`。也可显式申请。

```bash
orca-accept --kind approved --run "$RUN" --task "$UPSTREAM" --dispatch "$DISPATCH" \
  --consumer "$CONSUMER" --action scale --target pilot --budget 2 --unit jobs --json
```

`--consumer` 填实际 Task ID。`--approve-by` 只作备注。缺少消费者时只返回待补全的申请。申请 ID 是规范化申请内容的 SHA-256，绑定项目、计划、Run、上游 Task、Dispatch、精确验收、下游 Task 与简报、动作、目标和预算。

受信的人工审批流程先核对申请原文，在控制端 `~/.config/agent-kit/decisions/<requestId>.json` 提供独立决定。文件必须是当前用户或 root 所有的普通文件，禁止软链及组或其他用户访问，例如权限 0600。下例故意使用已过期的时间，`expiresAt` 为 Unix 秒。禁止执行者自行生成决定。

```json
{
  "requestId": "<已核对的完整申请摘要>",
  "decisionId": "<独立决定编号>",
  "approved": true,
  "unit": "jobs",
  "maxBudget": 2,
  "expiresAt": 0,
  "useLimit": 1
}
```

派发前再次核验许可，原子创建 `state/orca/consumed/<requestId>/`，随后才调用服务。启动失败或回执不明保留占用，禁止自动重发。换目标、换验收、过期或超预算均需重新核对。套件约束已声明动作的派发，不能识别任意自然语言中的隐藏动作，也不能代替实际外部工具的权限控制。

## 恢复与升级

项目物理路径和本地环境参与计划身份。发出的 spec 和对账字节一致，包含随机创建标识。丢回执时只认领与创建意图和依赖精确匹配的新对象。查不到、缺字段或多候选时保留现场。任务及工作树预留与远端记录合并核对，活性冲突或后继不可见时不重派。旧图无法提供新绑定时，请先保留并核对原始图、任务与回执。已经存在同一计划旧图的情况下，脚本拒绝静默创建第二份。

验收要求最后一次派发已成功结束，业务检查结果另记。若服务返回非空 `nextCursor`，当前版本会拒绝把这一页当成完整列表。大 Run 需要分批安排或人工核对所有分页。

涉及审批、注册表、测试期望值、schema 和检查脚本的改动需独立复核。按项目授权运行 `scripts/check.sh` 或 `scripts/check.sh --full`。仓库没有安装 Stop hook。若另行接入，只在有相关变化且确实交付时触发，等待任务、提问、决策、规划或无变化时正常让出控制权。记录尝试并遵守预算，避免反复唤醒。
