#!/usr/bin/env bash
# lib.sh —— 被 bin/ 里的脚本 source。只放两件事：读模型配置，校验槽位。
#
# 设计原则：配置缺失或为空时**拒绝启动**，绝不静默退回某个内置默认值。
# 这是整套解耦的关键：悄悄退回默认档位，等于把「显式指定」这件事作废。

AK_ROOT="${AGENT_KIT:-$HOME/.agent-kit}"
AK_MODELS="${AGENT_KIT_MODELS:-$AK_ROOT/models.env}"

ak_die() { printf '%s: %s\n' "${AK_PROG:-agent-kit}" "$*" >&2; exit 1; }

# 读配置。文件不存在直接失败，不当成"用默认值"。
ak_load_models() {
  [ -f "$AK_MODELS" ] || ak_die "缺少模型配置：$AK_MODELS
  从模板建一份：cp $AK_ROOT/models.env.example $AK_MODELS"
  # shellcheck disable=SC1090
  . "$AK_MODELS" || ak_die "读取失败：$AK_MODELS"
  [ -n "${AK_EFFORT_LEVELS:-}" ] || ak_die "$AK_MODELS 里缺 AK_EFFORT_LEVELS"
  return 0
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

# 槽位名 → 型号变量与档位变量。orchestration 那层要按名字取槽位，
# 映射只写在这一处，`slot`、`orca-fanout`、`probe` 都从这里读，避免各写一份。
ak_slot_vars() {
  case "$1" in
    worker)      printf 'AK_WORKER_MODEL AK_WORKER_EFFORT\n' ;;
    hard)        printf 'AK_HARD_MODEL AK_HARD_EFFORT\n' ;;
    frontend)    printf 'AK_FRONTEND_MODEL AK_FRONTEND_EFFORT\n' ;;
    review)      printf 'AK_REVIEW_MODEL AK_REVIEW_EFFORT\n' ;;
    gemini-plan) printf 'AK_GEMINI_PLAN_MODEL AK_GEMINI_PLAN_EFFORT\n' ;;
    gemini-copy) printf 'AK_GEMINI_COPY_MODEL AK_GEMINI_COPY_EFFORT\n' ;;
    gemini-risk) printf 'AK_GEMINI_RISK_MODEL AK_GEMINI_RISK_EFFORT\n' ;;
    *) return 1 ;;
  esac
}

# 按槽位名取型号与档位，结果落在 AK_MODEL / AK_EFFORT。
ak_slot_by_name() {
  local vars mvar evar
  vars="$(ak_slot_vars "$1")" || ak_die "未知槽位 $1（可选：worker frontend review gemini-plan gemini-copy gemini-risk）"
  mvar="${vars% *}"
  evar="${vars#* }"
  ak_slot "$mvar" "$evar"
}

# 槽位对应的 Orca agent id。前端和 Gemini 槽位去 Antigravity，其余去 Codex。
ak_slot_agent() {
  case "$1" in
    frontend|gemini-*) printf '%s\n' "${AK_ORCA_GEMINI_AGENT:-}" ;;
    *)                 printf '%s\n' "${AK_ORCA_AGENT:-}" ;;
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

# 解析 Orca CLI。
# Orca 托管终端会注入 ORCA_CLI_COMMAND；外部终端里 Linux 的安装名常是 orca-ide
# （避免和 GNOME 屏幕阅读器 /usr/bin/orca 撞名）。
# 顺序：ORCA_CLI_COMMAND → orca → orca-ide。全找不到返回非零。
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

# Orca runtime 是否可达。用 `orca status --json` 的 app.running 与 runtime.reachable。
ak_orca_ready() {
  local bin out
  bin="$(ak_orca_bin)" || return 1
  command -v jq >/dev/null 2>&1 || return 1
  out="$(timeout 15 "$bin" status --json 2>/dev/null)" || return 1
  printf '%s' "$out" | jq -e '.result.app.running == true and .result.runtime.reachable == true' >/dev/null 2>&1
}

# Gemini 的档位写在模型 id 末尾，所以合起来。
# 基础名已经带档位后缀时以基础名为准，并检查两者是否打架。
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
# 合格 = 至少一行「判定：」后面跟着真实内容；占位符 <…> 和填充词不算。
AK_VERDICT_HINT='判定要写一条命令加通过阈值，例如：判定：pytest -q 全过，且 python bench.py 的 p95 低于 20ms
占位符 <…>、TODO / TBD / 待定 / 无 / 略 这类填充词不算。没有客观判据的任务别写成大目标。'

ak_has_verdict() {
  local v
  while IFS= read -r v; do
    v="$(sed -E 's/^[[:space:]>*-]*判定[*]{0,2}(:|：)[[:space:]]*//; s/[[:space:]]+$//' <<<"$v")"
    case "$v" in ''|'<'*) continue ;; esac
    grep -qiE '^(todo|tbd|tba|fixme|xxx)([^a-z0-9_]|$)|^(待定|待补|待填)|^(无|略|暂无|同上|见上|n/?a|none|-+|\.{3}|…+)[。.！!]?$' <<<"$v" && continue
    return 0
  done < <(grep -E '^[[:space:]>*-]*判定[*]{0,2}(:|：)' <<<"$1")
  return 1
}
