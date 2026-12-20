#!/usr/bin/env bash
# lib.sh —— 被 bin/ 里的脚本 source。放共享的配置读取、槽位解析与 Orca 小工具。
#
# 设计原则：
#   1. 配置缺失或为空时**拒绝启动**，绝不静默退回某个内置默认值。
#   2. models.env 是受信任的控制文件，按受限的 KEY=VALUE 解析，不当作 shell 执行。
#   3. 槽位映射只写在这里一处，slot / probe / 派活脚本都从这里读，避免各写一份。

AK_ROOT="${AGENT_KIT:-$HOME/.agent-kit}"
AK_MODELS="${AGENT_KIT_MODELS:-$AK_ROOT/models.env}"

ak_die() { printf '%s: %s\n' "${AK_PROG:-agent-kit}" "$*" >&2; exit 1; }

# 允许出现在 models.env 里的键。新增键时同步加在这里。
AK_MODELS_KEYS='AK_EFFORT_LEVELS
AK_WORKER_MODEL AK_WORKER_EFFORT
AK_HARD_MODEL AK_HARD_EFFORT
AK_FRONTEND_MODEL AK_FRONTEND_EFFORT
AK_WORKER_BACKEND
AK_ORCA_AGENT AK_ORCA_GEMINI_AGENT
AK_REVIEW_MODEL AK_REVIEW_EFFORT AK_REVIEW_CRITICAL_EFFORT AK_REVIEW_CRITICAL_PATTERN
AK_GEMINI_PLAN_MODEL AK_GEMINI_PLAN_EFFORT
AK_GEMINI_COPY_MODEL AK_GEMINI_COPY_EFFORT
AK_GEMINI_RISK_MODEL AK_GEMINI_RISK_EFFORT'

ak_is_model_key() {
  local k
  for k in $AK_MODELS_KEYS; do [ "$k" = "$1" ] && return 0; done
  return 1
}

# 读配置：只接受 `KEY=VALUE`（单/双引号或无引号的简单值），拒绝未知字段、
# 重复键、命令替换、反引号、shell 元字符和可执行表达式。
# 不 source 文件：即使 models.env 被改坏或换成不可信内容，也不会执行其中的代码。
ak_load_models() {
  [ -f "$AK_MODELS" ] || ak_die "缺少模型配置：$AK_MODELS
  从模板建一份：cp $AK_ROOT/models.env.example $AK_MODELS"
  [ -r "$AK_MODELS" ] || ak_die "读不了模型配置：$AK_MODELS"

  local _k
  for _k in $AK_MODELS_KEYS; do unset "$_k" 2>/dev/null || true; done

  local line lineno=0 key val v seen=" "
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    # 去掉行首空白后再判断空行/注释
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in ''|'#'*) continue ;; esac

    case "$line" in *=*) ;; *) ak_die "$AK_MODELS:$lineno 不是 KEY=VALUE 格式：$line" ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    case "$key" in
      ''|*[!A-Za-z0-9_]*) ak_die "$AK_MODELS:$lineno 键名不合法：$key" ;;
    esac
    ak_is_model_key "$key" || ak_die "$AK_MODELS:$lineno 未知字段：$key"
    case "$seen" in
      *" $key "*) ak_die "$AK_MODELS:$lineno 重复定义：$key" ;;
    esac
    seen="$seen$key "

    # 值只取行内一段；引号外不允许行内注释以外的内容
    val="${val#"${val%%[![:space:]]*}"}"
    if [[ "$val" == \"* ]]; then
      if [[ "$val" =~ ^\"([^\"\\\$\`;|&<>()]*)\"[[:space:]]*(#.*)?$ ]]; then
        v="${BASH_REMATCH[1]}"
      else
        ak_die "$AK_MODELS:$lineno $key 的值不是合法的双引号字符串（禁止 \$、反引号、反斜杠转义和 shell 元字符）"
      fi
    elif [[ "$val" == \'* ]]; then
      if [[ "$val" =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
        v="${BASH_REMATCH[1]}"
      else
        ak_die "$AK_MODELS:$lineno $key 的值不是合法的单引号字符串"
      fi
    else
      # 无引号：只允许字母数字和少量路径/标识符字符，禁止 shell 元字符
      v="${val%%#*}"
      v="${v%"${v##*[![:space:]]}"}"
      if [[ ! "$v" =~ ^[A-Za-z0-9_./:@+-]*$ ]]; then
        ak_die "$AK_MODELS:$lineno $key 的值含不允许的字符，请加单引号并去掉可执行表达式：$val"
      fi
    fi
    if printf '%s' "$v" | grep -qF -e '$(' -e '`'; then
      ak_die "$AK_MODELS:$lineno $key 含可执行表达式片段，拒绝加载"
    fi
    printf -v "$key" '%s' "$v"
  done <"$AK_MODELS"

  [ -n "${AK_EFFORT_LEVELS:-}" ] || ak_die "$AK_MODELS 里缺 AK_EFFORT_LEVELS"
  return 0
}

# 槽位名 → 型号变量与档位变量。新增槽位只改这一处。
ak_slot_names() {
  printf '%s\n' worker hard frontend review review-critical gemini-plan gemini-copy gemini-risk
}

ak_slot_vars() {
  case "$1" in
    worker)          printf 'AK_WORKER_MODEL AK_WORKER_EFFORT\n' ;;
    hard)            printf 'AK_HARD_MODEL AK_HARD_EFFORT\n' ;;
    frontend)        printf 'AK_FRONTEND_MODEL AK_FRONTEND_EFFORT\n' ;;
    review)          printf 'AK_REVIEW_MODEL AK_REVIEW_EFFORT\n' ;;
    review-critical) printf 'AK_REVIEW_MODEL AK_REVIEW_CRITICAL_EFFORT\n' ;;
    gemini-plan)     printf 'AK_GEMINI_PLAN_MODEL AK_GEMINI_PLAN_EFFORT\n' ;;
    gemini-copy)     printf 'AK_GEMINI_COPY_MODEL AK_GEMINI_COPY_EFFORT\n' ;;
    gemini-risk)     printf 'AK_GEMINI_RISK_MODEL AK_GEMINI_RISK_EFFORT\n' ;;
    *) return 1 ;;
  esac
}

ak_slot_desc() {
  case "$1" in
    worker)          printf 'Codex 后端/日常（AK_WORKER_*）\n' ;;
    hard)            printf '攻坚档（AK_HARD_*）\n' ;;
    frontend)        printf 'AGY 前端实现（AK_FRONTEND_*）\n' ;;
    review)          printf 'Codex 审查常规档（AK_REVIEW_MODEL / AK_REVIEW_EFFORT）\n' ;;
    review-critical) printf 'Codex 审查深审档（AK_REVIEW_MODEL / AK_REVIEW_CRITICAL_EFFORT）\n' ;;
    gemini-plan)     printf 'Gemini 方案/侦察/普查（AK_GEMINI_PLAN_*）\n' ;;
    gemini-copy)     printf 'Gemini 文案（AK_GEMINI_COPY_*）\n' ;;
    gemini-risk)     printf 'Gemini 风险（AK_GEMINI_RISK_*）\n' ;;
    *) return 1 ;;
  esac
}

# 取一个槽位。用法：ak_slot <模型变量名> <档位变量名>
# 两个都必须非空，档位还必须在合法阶梯里。
ak_slot() {
  local mvar="$1" evar="$2" m e
  eval "m=\${$mvar:-}"
  eval "e=\${$evar:-}"
  [ -n "$m" ] || ak_die "$AK_MODELS 里 $mvar 为空。显式写上型号，别留空"
  [ -n "$e" ] || ak_die "$AK_MODELS 里 $evar 为空。显式写上思考强度，别留空"
  local lvl ok=0
  for lvl in $AK_EFFORT_LEVELS; do [ "$lvl" = "$e" ] && { ok=1; break; }; done
  [ "$ok" -eq 1 ] || ak_die "$AK_MODELS 里 $evar=$e 不在合法档位里（$AK_EFFORT_LEVELS）"
  AK_MODEL="$m"
  AK_EFFORT="$e"
  return 0
}

# 按槽位名取型号与档位，结果落在 AK_MODEL / AK_EFFORT。
ak_slot_by_name() {
  local vars mvar evar names
  if ! vars="$(ak_slot_vars "$1")"; then
    names="$(ak_slot_names | tr '\n' ' ')"
    ak_die "未知槽位 $1（可选：${names% }）"
  fi
  mvar="${vars% *}"
  evar="${vars#* }"
  ak_slot "$mvar" "$evar"
}

# 槽位对应的 Orca agent id。前端和 Gemini 槽位去 Antigravity，其余去 Codex。
ak_slot_agent() {
  case "$1" in
    frontend|gemini-plan|gemini-copy|gemini-risk)
      printf '%s\n' "${AK_ORCA_GEMINI_AGENT:-}" ;;
    *)
      printf '%s\n' "${AK_ORCA_AGENT:-}" ;;
  esac
}

# 从 orca 的 JSON 里摘一条人能读的失败原因。拿不到就退回原文前 300 字符。
ak_orca_error() {
  local out="$1" msg
  msg="$(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null)"
  [ -n "$msg" ] || msg="$(printf '%s' "$out" | head -c 300)"
  printf '%s\n' "$msg"
}

# 校验任意一个档位值。
ak_check_effort() {
  local e="$1" src="$2" lvl
  for lvl in $AK_EFFORT_LEVELS; do [ "$lvl" = "$e" ] && return 0; done
  ak_die "$src 的档位 '$e' 不合法（可选：$AK_EFFORT_LEVELS）"
}

# 解析 Orca CLI（ORCA_CLI_COMMAND → orca → orca-ide）。
ak_orca_bin() {
  local c
  for c in "${ORCA_CLI_COMMAND:-}" orca orca-ide; do
    [ -n "$c" ] || continue
    if command -v "$c" >/dev/null 2>&1; then
      command -v "$c"
      return 0
    fi
  done
  return 1
}

# Orca runtime 是否可达。
ak_orca_ready() {
  local bin out
  bin="$(ak_orca_bin)" || return 1
  command -v jq >/dev/null 2>&1 || return 1
  out="$(timeout 15 "$bin" status --json 2>/dev/null)" || return 1
  printf '%s' "$out" | jq -e '.result.app.running == true and .result.runtime.reachable == true' >/dev/null 2>&1
}

# 调一次 Orca orchestration 并固定 --environment local --json。
# 用法：ak_orca_orchestration <orca_bin> <timeout_sec> <subcommand...>
# stdout 永远是原始 JSON，stderr 留给调用方决定。
ak_orca_orchestration() {
  local bin="$1" t="$2" out rc
  shift 2
  out="$(timeout "$t" "$bin" orchestration "$@" --environment local --json 2>&1)"
  rc=$?
  printf '%s\n' "$out"
  return "$rc"
}

# 取当前会话围栏绑定的 Run。stdout 输出 runId（可能为空：没有绑定）。
# 返回 0 表示 Orca 明确答复；非 0 表示查询失败或响应结构异常，调用方不得把失败当成「没有绑定」。
ak_orca_bound_run() {
  local bin="$1" t="${2:-20}" out rc
  out="$(ak_orca_orchestration "$bin" "$t" run-current)"
  rc=$?
  [ "$rc" -eq 0 ] || { printf 'orca run-current 调用失败（exit %s）：%s\n' "$rc" "$(ak_orca_error "$out")" >&2; return 2; }
  if ! printf '%s' "$out" | jq -e '.ok == true and (.result | type == "object") and (.result | has("runId")) and (.result.runId == null or (.result.runId | type == "string"))' >/dev/null 2>&1; then
    printf 'orca run-current 返回错误或结构不完整：%s\n' "$(ak_orca_error "$out")" >&2
    return 2
  fi
  printf '%s' "$out" | jq -r '.result.runId // empty'
  return 0
}

# 校验 Orca 列表类响应：严格区分「空数组」与「缺字段/非数组」，防止把未知响应当成零。
ak_orca_check_list_response() { # <raw_json> <field_name>
  local raw="$1" field="$2"
  printf '%s' "$raw" | jq -e --arg f "$field" \
    '.ok == true and (.result | type == "object") and (.result | has($f)) and (.result[$f] | type == "array")' \
    >/dev/null 2>&1
}

# ---- 物理工作树身份、进程活性、凭据路径与 JSON Schema 校验 -----------------
# 规范化的物理 Git 工作树根：所有写入、锁与删除入口统一按此定位，不因从子目录启动而失配。
ak_worktree_root() { # <dir>
  local d="$1" top
  [ -d "$d" ] || return 1
  top="$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" || return 1
  (cd "$top" && pwd -P)
}

ak_worktree_lock_key() { # <dir>
  local root
  root="$(ak_worktree_root "$1")" || return 1
  printf '%s' "$root" | sha1sum | cut -c1-12
}

# 核对 PID 是否在本机存活（排除僵尸进程）。
# 返回：0 存活；1 确认已退出（同主机）；2 无法确认（跨主机或缺 PID）。
ak_pid_alive() { # <pid> [owner_host]
  local pid="$1" owner_host="${2:-}" cur_host
  cur_host="$(hostname 2>/dev/null || printf host)"
  [ -n "$pid" ] || return 2
  case "$pid" in ''|*[!0-9]*) return 2 ;; esac
  if [ -n "$owner_host" ] && [ "$owner_host" != "$cur_host" ]; then
    return 2
  fi
  if ! kill -0 "$pid" 2>/dev/null; then
    return 1
  fi
  # Linux /proc 核对僵尸态（Z/X 视为已退出）
  if [ -r "/proc/$pid/stat" ]; then
    local st
    st="$(awk -F') ' '{print substr($2,1,1)}' "/proc/$pid/stat" 2>/dev/null || true)"
    case "$st" in Z|X|x) return 1 ;; esac
  fi
  return 0
}

# 判断相对路径是否属于常见凭据/密钥文件（示例模板除外）。
ak_is_secret_path() { # <repo_rel_path>
  local p="$1" base lower
  base="${p##*/}"
  lower="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    .env.example|.env.sample|.env.template|.env.dist|*.example|*.sample|*.template)
      return 1 ;;
  esac
  if printf '%s' "$p" | grep -Eiq '(^|/)\.env(\.[^/]+)?$|(^|/)(id_rsa|id_ed25519|id_ecdsa|id_dsa)(\.[^/]+)?$|(^|/)(credentials|secrets?)\.(json|ya?ml|toml|env|ini|conf)$|\.(pem|key|p12|pfx|jks)$'; then
    return 0
  fi
  return 1
}

# 运行时 JSON Schema 校验（不依赖第三方包，直接用同一份 schema JSON 文件）。
# 用法：ak_validate_json_schema <schema_file> <data_file>
ak_validate_json_schema() {
  local schema_file="$1" data_file="$2"
  command -v python3 >/dev/null 2>&1 || { printf '缺少 python3，无法校验 JSON Schema\n' >&2; return 2; }
  python3 - "$schema_file" "$data_file" <<'PY'
import json, re, sys

schema_path, data_path = sys.argv[1], sys.argv[2]
try:
    with open(schema_path, "r", encoding="utf-8") as f:
        schema = json.load(f)
except Exception as exc:
    sys.stderr.write(f"schema 读取失败: {exc}\n")
    sys.exit(2)

try:
    with open(data_path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception as exc:
    sys.stderr.write(f"JSON 解析失败: {exc}\n")
    sys.exit(1)

def type_ok(val, expected):
    if expected == "object":
        return isinstance(val, dict)
    if expected == "array":
        return isinstance(val, list)
    if expected == "string":
        return isinstance(val, str)
    if expected == "boolean":
        return isinstance(val, bool)
    if expected == "integer":
        return isinstance(val, int) and not isinstance(val, bool)
    if expected == "number":
        return isinstance(val, (int, float)) and not isinstance(val, bool)
    if expected == "null":
        return val is None
    return True

def validate(val, sch, path="$"):
    if not isinstance(sch, dict):
        return []
    errs = []
    if "type" in sch:
        t = sch["type"]
        allowed = t if isinstance(t, list) else [t]
        if not any(type_ok(val, x) for x in allowed):
            errs.append(f"{path}: 类型不符，期望 {t}")
            return errs
    if "const" in sch and val != sch["const"]:
        errs.append(f"{path}: 值不等于常量 {sch['const']!r}")
    if "enum" in sch and val not in sch["enum"]:
        errs.append(f"{path}: 值 {val!r} 不在允许集合 {sch['enum']!r}")
    if isinstance(val, str):
        if "minLength" in sch and len(val) < sch["minLength"]:
            errs.append(f"{path}: 字符串长度小于 {sch['minLength']}")
        if "maxLength" in sch and len(val) > sch["maxLength"]:
            errs.append(f"{path}: 字符串长度大于 {sch['maxLength']}")
        if "pattern" in sch and not re.search(sch["pattern"], val):
            errs.append(f"{path}: 不匹配正则 {sch['pattern']}")
    if isinstance(val, (int, float)) and not isinstance(val, bool):
        if "minimum" in sch and val < sch["minimum"]:
            errs.append(f"{path}: 小于最小值 {sch['minimum']}")
        if "maximum" in sch and val > sch["maximum"]:
            errs.append(f"{path}: 大于最大值 {sch['maximum']}")
    if isinstance(val, dict):
        for req in sch.get("required", []):
            if req not in val:
                errs.append(f"{path}: 缺少必填字段 {req}")
        props = sch.get("properties", {})
        addl = sch.get("additionalProperties", True)
        for k, v in val.items():
            if k in props:
                errs.extend(validate(v, props[k], f"{path}.{k}"))
            elif addl is False:
                errs.append(f"{path}: 不允许额外字段 {k}")
            elif isinstance(addl, dict):
                errs.extend(validate(v, addl, f"{path}.{k}"))
    if isinstance(val, list):
        if "minItems" in sch and len(val) < sch["minItems"]:
            errs.append(f"{path}: 数组元素少于 {sch['minItems']}")
        if "maxItems" in sch and len(val) > sch["maxItems"]:
            errs.append(f"{path}: 数组元素多于 {sch['maxItems']}")
        if sch.get("uniqueItems"):
            seen = []
            for item in val:
                if item in seen:
                    errs.append(f"{path}: 数组含重复项")
                    break
                seen.append(item)
        if "items" in sch and isinstance(sch["items"], dict):
            for idx, item in enumerate(val):
                errs.extend(validate(item, sch["items"], f"{path}[{idx}]"))
    if "allOf" in sch:
        for sub in sch["allOf"]:
            errs.extend(validate(val, sub, path))
    if "anyOf" in sch:
        if not any(len(validate(val, sub, path)) == 0 for sub in sch["anyOf"]):
            errs.append(f"{path}: 不满足 anyOf 中任一条件")
    if "oneOf" in sch:
        matched = sum(1 for sub in sch["oneOf"] if len(validate(val, sub, path)) == 0)
        if matched != 1:
            errs.append(f"{path}: 必须恰好满足 oneOf 中的一个条件（命中 {matched} 个）")
    return errs

errors = validate(data, schema)
if errors:
    for e in errors[:20]:
        sys.stderr.write(e + "\n")
    sys.exit(1)
sys.exit(0)
PY
}

# Gemini 的档位写在模型 id 末尾，所以合起来。
ak_gemini_id() {
  local m="$1" e="$2"
  case "$m" in
    *-low|*-medium|*-high|*-xhigh|*-max)
      local got="${m##*-}"
      if [ "$got" != "$e" ]; then
        printf '%s: 注意 —— 型号已带档位 %s，与要求的 %s 冲突，按型号里的 %s 走\n' \
          "${AK_PROG:-agent-kit}" "$got" "$e" "$got" >&2
      fi
      AK_EFFORT="$got"
      printf '%s\n' "$m"
      ;;
    *) printf '%s-%s\n' "$m" "$e" ;;
  esac
}

# ---- 简报的「判定：」行 ----------------------------------------------------
# orca-worker / codex-worker / orca-fanout 共用这一条规则，只改这里。
# 合格 = 至少一行「判定：」同时写明可执行命令/可信检查编号与客观通过条件；
# 占位符 <…>、填充词、孤立无意义词（如 abc123）均不算。
AK_VERDICT_HINT='判定要写一条可执行命令（或可信检查编号 check:<id>）加客观通过条件，例如：判定：pytest -q 全过，且 python bench.py 的 p95 低于 20ms
占位符 <…>、TODO / TBD / 待定 / 无 / 略、或单个无条件词都不算。没有客观判据的任务别写成大目标。'

ak_has_verdict() {
  local v
  while IFS= read -r v; do
    v="$(sed -E 's/^[[:space:]>*-]*判定[*]{0,2}(:|：)[[:space:]]*//; s/[[:space:]]+$//' <<<"$v")"
    case "$v" in ''|'<'*) continue ;; esac
    # 占位词、空话不算判定
    grep -qiE '^(todo|tbd|tba|fixme|xxx)([^a-z0-9_]|$)|^(待定|待补|待填)|^(无|略|暂无|同上|见上|n/?a|none|-+|\.{3}|…+)[。.！!]?$' <<<"$v" && continue
    grep -qiE '^(看起来|看着|感觉|应该|大概|差不多|可以|行|好的|没问题|跑一下|试一下|先跑|看情况)[[:space:][:punct:]，。]*' <<<"$v" && continue
    # 必须是「可信检查编号 + 条件」或「可执行命令/路径 + 独立通过条件」（禁止单个孤立词如 abc123 蒙混过关）
    if printf '%s' "$v" | grep -qE '(^|[[:space:]])(check:[A-Za-z0-9_.-]+|检查编号[：:][[:space:]]*[A-Za-z0-9_.-]+)' \
       && printf '%s' "$v" | grep -qE '全过|通过|成功|退出|低于|高于|不超过|不少于|等于|一致|无报错|无错误|pass|ok|==|!=|<=|>=|<|>|='; then
      return 0
    fi
    # 至少包含空格或比较符分隔的两个独立部分（命令/入口 + 条件）
    if printf '%s' "$v" | grep -qE '[[:space:]]|==|!=|<=|>=|<|>|=' \
       && printf '%s' "$v" | grep -qE '(^|[[:space:]`])(\./[A-Za-z0-9_./-]+|[A-Za-z][A-Za-z0-9_.-]+([[:space:]]+-[A-Za-z0-9-]+|[[:space:]]+[A-Za-z0-9_./:-]+)?)' \
       && printf '%s' "$v" | grep -qE '全过|通过|成功|退出[[:space:]]*0|退出码|低于|高于|不超过|不少于|等于|一致|无报错|无错误|==|!=|<=|>=|<|>|=|\b(pass|passed|0 errors|0 failed)\b'; then
      return 0
    fi
  done < <(grep -E '^[[:space:]>*-]*判定[*]{0,2}(:|：)' <<<"$1")
  return 1
}

# 唯一的 worker 最终 spec 组装点：orca-worker 直接派活与 orca-fanout 建 Task 共用。
# 用法：ak_worker_spec <任务简报> <worker|hard|frontend> [declared_writes_csv]
ak_worker_spec() {
  local msg="$1" role="${2:-worker}" writes_csv="${3:-}"
  case "$role" in
    frontend)
      printf '角色：前端实现态（Orca worker / Antigravity）。遵守仓库根目录 GEMINI.md 的模式 B 边界：\n'
      printf '只改简报允许的前端目录，不碰后端，不改已冻结契约，不臆造后端字段，不引入未批准依赖。\n\n'
      ;;
    *)
      printf '角色：执行层 worker（Codex）。遵守仓库 AGENTS.md 的共享执行约束：\n'
      printf '只改简报允许的目录，不碰受保护文件；契约、锁死项与判定以下面简报为准。\n\n'
      ;;
  esac
  if [ -n "$writes_csv" ]; then
    printf '计划声明可写路径（writes）：%s（不得写入此范围之外的路径）\n\n' "$writes_csv"
  fi
  printf '%s\n' "$msg"
  printf '\n%s\n' '验收：用实证证明做完了。汇报的「验证」里写跑过的命令和关键输出（测试结果、基准数字、改动前后对比）；没跑写「未运行」，不写「应该没问题」。'
}
