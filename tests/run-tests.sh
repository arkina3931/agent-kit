#!/usr/bin/env bash
# 离线回归测试：假 orca / codex / agy，不接真实模型、不启动训练、不写真实 HOME。
# 用法：bash tests/run-tests.sh

set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/agent-kit-tests.XXXXXX")"
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT

# 用仓库副本做被测 kit，保留随仓配置，隔离宿主的个人配置
WORKKIT="$TMP/kit"
mkdir -p "$WORKKIT"
cp -a "$SRC/." "$WORKKIT/"
rm -rf "$WORKKIT/.git" "$WORKKIT/state"
chmod +x "$WORKKIT/bin/"* "$WORKKIT/install.sh" "$WORKKIT/tests/fake-orca" 2>/dev/null || true

HOME_DIR="$TMP/home"
mkdir -p "$HOME_DIR/.gemini/antigravity-cli/cache" "$HOME_DIR/.config/antigravity" \
         "$HOME_DIR/.cache/antigravity/bin" "$TMP/bin"
BIN="$TMP/bin"
cp "$WORKKIT/tests/fake-orca" "$BIN/orca"
chmod +x "$BIN/orca"
export HOME="$HOME_DIR"
export CODEX_HOME="$HOME_DIR/.codex"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset AGENT_KIT_MODELS
export AGENT_KIT="$WORKKIT"
export PATH="$BIN:/usr/bin:/bin:/usr/local/bin"
export ORCA_CLI_COMMAND="$BIN/orca"
export FAKE_ORCA_STATE="$TMP/orca-state.json"
export FAKE_ORCA_CALLS="$TMP/orca-calls.log"

pass=0; failed=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { failed=$((failed + 1)); printf '  FAIL %s\n' "$1"; }
assert_eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3（got=$1 want=$2）"; fi; }
assert_rc() { if [ "$1" -eq "$2" ]; then ok "$3"; else bad "$3（rc=$1 want=$2）"; fi; }
assert_contains() { if printf '%s' "$1" | grep -qF -- "$2"; then ok "$3"; else bad "$3（缺：$2）"; fi; }
assert_not_contains() { if printf '%s' "$1" | grep -qF -- "$2"; then bad "$3（不应含：$2）"; else ok "$3"; fi; }
assert_file() { if [ -e "$1" ]; then ok "$2"; else bad "$2（不存在：$1）"; fi; }
assert_no_file() { if [ ! -e "$1" ]; then ok "$2"; else bad "$2（仍存在：$1）"; fi; }

section() { printf '\n== %s ==\n' "$1"; }

new_repo() {
  local d
  d="$(mktemp -d "$TMP/repo.XXXXXX")"
  git -C "$d" init -q
  git -C "$d" config user.email test@example.com
  git -C "$d" config user.name test
  printf 'x=1\n' >"$d/a.py"
  git -C "$d" add a.py
  git -C "$d" commit -qm init
  printf '%s\n' "$d"
}

orca_reset() {
  rm -f "$FAKE_ORCA_STATE" "$FAKE_ORCA_CALLS"
}

# 默认假 codex：可配置输出、计数、参数日志、睡眠、退出码
write_fake_codex() {
  cat >"$BIN/codex" <<'EOF'
#!/usr/bin/env bash
[ -n "${FAKE_CODEX_ARGS_LOG:-}" ] && printf '%s\n' "$*" >>"$FAKE_CODEX_ARGS_LOG"
[ -n "${FAKE_CODEX_SLEEP:-}" ] && sleep "$FAKE_CODEX_SLEEP"
[ -n "${FAKE_CODEX_MUTATE:-}" ] && printf 'mutated=1\n' >>"$FAKE_CODEX_MUTATE"
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then out="$a"; fi
  prev="$a"
done
count=0
if [ -n "${FAKE_CODEX_COUNT:-}" ]; then
  count="$(cat "$FAKE_CODEX_COUNT" 2>/dev/null || echo 0)"
  count=$((count + 1))
  printf '%s\n' "$count" >"$FAKE_CODEX_COUNT"
fi
payload="${FAKE_CODEX_JSON:-}"
[ -n "$payload" ] || payload='{"verdict":"pass","round":1,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[]}'
if [ -n "${FAKE_CODEX_PLAIN:-}" ]; then payload="$FAKE_CODEX_PLAIN"; fi
if [ -n "${FAKE_CODEX_SEQ_DIR:-}" ] && [ -f "$FAKE_CODEX_SEQ_DIR/$count.payload" ]; then
  payload="$(cat "$FAKE_CODEX_SEQ_DIR/$count.payload")"
fi
if [ -n "$out" ]; then printf '%s\n' "$payload" >"$out"; fi
printf '{"type":"thread.started","thread_id":"%s"}\n' "${FAKE_CODEX_SID:-sid-test}"
exit "${FAKE_CODEX_RC:-0}"
EOF
  chmod +x "$BIN/codex"
}

write_fake_orca_state() {
  local content="$1"
  printf '%s\n' "$content" >"$FAKE_ORCA_STATE"
}

# ===========================================================================
section "基础：语法与规则检查"
for f in "$WORKKIT/lib.sh" "$WORKKIT/install.sh" "$WORKKIT/bin/"*; do
  bash -n "$f" 2>/dev/null || bad "bash -n $(basename "$f")"
done
bash -n "$WORKKIT/tests/run-tests.sh" 2>/dev/null || bad "bash -n run-tests.sh"
ok "脚本语法检查"
if AGENT_KIT="$WORKKIT" "$WORKKIT/bin/rules-lint" >/dev/null 2>&1; then ok "rules-lint 通过"; else bad "rules-lint 失败"; fi

# ===========================================================================
section "models.env 解析与槽位"
cat >"$TMP/good.env" <<'EOF'
AK_EFFORT_LEVELS="low medium high xhigh max"
AK_WORKER_MODEL="m-one"
AK_WORKER_EFFORT="max"
AK_HARD_MODEL="m-two"
AK_HARD_EFFORT="max"
AK_FRONTEND_MODEL="g-one"
AK_FRONTEND_EFFORT="high"
AK_WORKER_BACKEND="orca"
AK_ORCA_AGENT="codex"
AK_ORCA_GEMINI_AGENT="antigravity"
AK_REVIEW_MODEL="m-one"
AK_REVIEW_EFFORT="medium"
AK_REVIEW_CRITICAL_EFFORT="max"
AK_REVIEW_CRITICAL_PATTERN='(^|/)(auth|migrations?)(/|\.|$)'
AK_GEMINI_PLAN_MODEL="g-one"
AK_GEMINI_PLAN_EFFORT="high"
AK_GEMINI_COPY_MODEL="g-one"
AK_GEMINI_COPY_EFFORT="high"
AK_GEMINI_RISK_MODEL="g-one"
AK_GEMINI_RISK_EFFORT="high"
EOF
rc=0
AGENT_KIT_MODELS="$TMP/good.env" AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_load_models; ak_slot_by_name review-critical; printf "%s %s\n" "$AK_MODEL" "$AK_EFFORT"' >"$TMP/slot.out" 2>"$TMP/slot.err" || rc=$?
assert_rc "$rc" 0 "合法 models.env 可加载"
assert_eq "$(cat "$TMP/slot.out")" "m-one max" "review-critical 槽位解析正确"
for badcase in 'EVIL=1' 'AK_WORKER_MODEL=$(touch /tmp/pwned)' "AK_WORKER_MODEL='\$(touch /tmp/pwned2)'" 'AK_REVIEW_CRITICAL_PATTERN=`id`' 'AK_WORKER_MODEL="a;b"' 'AK_WORKER_EFFORT="high"
AK_WORKER_EFFORT="low"'; do
  printf '%s\nAK_EFFORT_LEVELS="low high"\n' "$badcase" >"$TMP/bad.env"
  rc=0
  AGENT_KIT_MODELS="$TMP/bad.env" AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_load_models' >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then ok "拒绝非法配置：$(printf '%s' "$badcase" | head -1)"; else bad "未拒绝非法配置：$badcase"; fi
done
assert_no_file /tmp/pwned "配置解析不执行命令替换"
for vague in "看起来可以" "跑一下" "TODO" "abc123"; do
  if AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_has_verdict "判定：$1"' _ "$vague"; then
    bad "判定不该接受空话或孤立词：$vague"
  else ok "判定拒绝空话/孤立词：$vague"; fi
done
if AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_has_verdict "判定：pytest -q 全过，且 bench.py 的 p95 低于 20ms"'; then
  ok "判定接受可执行命令+阈值"
else bad "判定误拒可执行命令"; fi
if AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_has_verdict "判定：wc -l 数量等于 2"'; then
  ok "判定接受短命令 wc -l + 条件"
else bad "判定误拒短命令 wc -l"; fi
if AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_has_verdict "判定：check:eval-recompute 通过"'; then
  ok "判定接受可信检查编号 + 条件"
else bad "判定误拒可信检查编号"; fi
want_hard_model="$(AGENT_KIT_MODELS="$WORKKIT/models.env" AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_load_models; printf "%s" "$AK_HARD_MODEL"')"
if [ "$(AGENT_KIT="$WORKKIT" "$WORKKIT/bin/slot" hard --model)" = "$want_hard_model" ]; then ok "slot hard --model"; else bad "slot hard --model"; fi
slot_list="$(AGENT_KIT="$WORKKIT" "$WORKKIT/bin/slot" --list)"
assert_contains "$slot_list" "review-critical" "slot --list 来自 lib.sh"
if AGENT_KIT="$WORKKIT" "$WORKKIT/bin/slot" nope >/dev/null 2>&1; then bad "未知槽位应失败"; else ok "未知槽位被拒绝"; fi

# ===========================================================================
section "codex-review 范围、协议与两轮"
write_fake_codex
export FAKE_CODEX_ARGS_LOG="$TMP/codex-args.log"
export FAKE_CODEX_COUNT="$TMP/codex-count"
rm -f "$FAKE_CODEX_COUNT" "$FAKE_CODEX_ARGS_LOG"

R="$(new_repo)"
cd "$R"
printf 'new=1\n' >new_file.py
out="$("$WORKKIT/bin/codex-review" --json 2>"$TMP/cr.err")"; rc=$?
assert_rc "$rc" 0 "codex-review 未提交改动通过"
if printf '%s' "$out" | jq -e '.verdict=="pass" and .round==1' >/dev/null 2>&1; then ok "JSON stdout 只有结果对象"; else bad "JSON 输出不合法：$out"; fi
state_json="$R/.git/agent-kit/review-state.json"
log_dir="$(jq -r '.[].rounds["1"].log_dir // empty' "$state_json" 2>/dev/null)"
assert_file "$log_dir/files.txt" "状态记录日志目录"
assert_contains "$(cat "$log_dir/files.txt" 2>/dev/null)" "new_file.py" "未跟踪文件纳入审查范围"
assert_contains "$(jq -r '.[].effective_effort' "$state_json" 2>/dev/null)" "medium" "常规档未误升档"

# 空范围
E="$(new_repo)"; cd "$E"
"$WORKKIT/bin/codex-review" --json >"$TMP/e.out" 2>"$TMP/e.err"; rc=$?
assert_rc "$rc" 2 "空范围默认拒绝"
out="$("$WORKKIT/bin/codex-review" --allow-empty --json 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "预批准空范围通过"
if printf '%s' "$out" | jq -e '.verdict=="pass" and .round==0' >/dev/null; then ok "--allow-empty 输出合法"; else bad "--allow-empty 输出不合法"; fi

# 审查期间候选内容变化 -> 本轮作废
MU="$(new_repo)"; cd "$MU"; printf 'm=1\n' >>a.py
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_MUTATE="$MU/a.py" FAKE_CODEX_PLAIN="" "$WORKKIT/bin/codex-review" --json >/dev/null 2>"$TMP/mut.err"; rc=$?
assert_rc "$rc" 2 "候选内容在审查期间变化返回 2"
assert_contains "$(cat "$TMP/mut.err")" "候选内容发生变化" "候选变化有明确提示"

# 提交模式（无可批注工作区改动时不报错）
CM="$(new_repo)"; cd "$CM"; printf 'c=2\n' >>a.py; git commit -qam second
rm -f "$FAKE_CODEX_COUNT"
out="$("$WORKKIT/bin/codex-review" --commit HEAD --json 2>"$TMP/cm.err")"; rc=$?
assert_rc "$rc" 0 "--commit 模式可运行"
assert_not_contains "$(cat "$TMP/cm.err")" "No such file" "commit 模式无多余错误"

# staged 未覆盖提示 + base 包含工作区
S="$(new_repo)"; cd "$S"
base_branch="$(git rev-parse --abbrev-ref HEAD)"
git checkout -qb feat
printf 'v=2\n' >a.py; git commit -qam change
printf 'w=3\n' >work.py
out="$("$WORKKIT/bin/codex-review" --base "$base_branch" --json 2>"$TMP/base.err")" || true
if printf '%s' "$out" | jq -e '.verdict=="pass"' >/dev/null 2>&1; then ok "--base 覆盖提交+工作区"; else bad "--base 运行失败：$out"; fi
logfs="$(ls -td "$WORKKIT/state/codex"/review-* | head -1)/files.txt"
assert_contains "$(cat "$logfs" 2>/dev/null)" "work.py" "--base 包含未跟踪工作区文件"
printf 'z=4\n' >staged.py; git add staged.py
out="$("$WORKKIT/bin/codex-review" --staged --json 2>"$TMP/staged.err")" || true
if printf '%s' "$out" | jq -e '.verdict=="pass"' >/dev/null 2>&1; then ok "--staged 可运行"; else bad "--staged 运行失败"; fi
assert_contains "$(cat "$TMP/staged.err")" "未覆盖" "--staged 列出未覆盖工作区改动"

# 敏感路径：删除 auth、新增 migrations/001.py（无 .sql）；升档与字段记录
A="$(new_repo)"; cd "$A"
mkdir -p auth migrations
printf 'k=1\n' >auth/login.py; git add .; git commit -qm add
rm auth/login.py; printf 'm=1\n' >migrations/001.py
: >"$FAKE_CODEX_ARGS_LOG"
"$WORKKIT/bin/codex-review" --json >"$TMP/a.json" 2>"$TMP/a.err" || true
assert_contains "$(cat "$TMP/a.err")" "命中敏感路径" "删除 auth 与 migrations 触发升档"
assert_contains "$(cat "$FAKE_CODEX_ARGS_LOG")" "model_reasoning_effort=max" "敏感路径实际用深审档"
st="$A/.git/agent-kit/review-state.json"
if jq -e '.[].requested_effort=="medium" and .[].effective_effort=="max" and .[].escalated==true and (.[].path_hit_files|index("migrations/001.py"))' "$st" >/dev/null 2>&1; then
  ok "请求档位/实际档位/命中路径分开记录"
else bad "升档记录不完整：$(cat "$st")"; fi

# --critical 不算自动升档
C="$(new_repo)"; cd "$C"; printf 'q=1\n' >>a.py
"$WORKKIT/bin/codex-review" --critical --json >/dev/null 2>&1 || true
if jq -e '.[].escalated==false and (.[].escalation_reason|contains("--critical"))' "$C/.git/agent-kit/review-state.json" >/dev/null 2>&1; then
  ok "--critical 记为手动而非自动升档"
else bad "--critical 记录错误"; fi

# 非法正则
sed "s|^AK_REVIEW_CRITICAL_PATTERN=.*|AK_REVIEW_CRITICAL_PATTERN='['|" "$WORKKIT/models.env" >"$TMP/badpat.env"
rc=0
AGENT_KIT_MODELS="$TMP/badpat.env" "$WORKKIT/bin/codex-review" --json >/dev/null 2>"$TMP/pat.err" || rc=$?
[ "$rc" -ne 0 ] && ok "非法敏感路径正则拒绝运行" || bad "非法正则未报错"

# 协议矛盾 / 非零退出 / 超时
P="$(new_repo)"; cd "$P"; printf 'p=1\n' >>a.py
mkdir -p "$TMP/fcseq"
cat >"$TMP/fcseq/1.payload" <<'EOF'
{"verdict":"pass","round":1,"scope":"x","blockers":1,"nits":0,"findings":[{"severity":"BLOCKER","title":"t","where":"a.py:1","trigger":"t","impact":"i","fix":"f","runnable":false}],"previous":[]}
EOF
rm -f "$FAKE_CODEX_COUNT"; FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --json >/dev/null 2>"$TMP/contra.err"; rc=$?
assert_rc "$rc" 2 "verdict 与 blockers 矛盾按协议错误"
cat >"$TMP/fcseq/1.payload" <<'EOF'
{"verdict":"block","round":1,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[]}
EOF
rm -f "$FAKE_CODEX_COUNT"; FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --json >/dev/null 2>"$TMP/contra2.err"; rc=$?
assert_rc "$rc" 2 "block 但无 BLOCKER 按协议错误"
NR="$(new_repo)"; cd "$NR"; printf 'n=1\n' >>a.py; rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_RC=3 "$WORKKIT/bin/codex-review" --json >/dev/null 2>"$TMP/rc.err"; rc=$?
assert_rc "$rc" 2 "codex 非零退出即使有结果也失败"
T="$(new_repo)"; cd "$T"; printf 't=1\n' >>a.py; rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SLEEP=2 "$WORKKIT/bin/codex-review" --timeout 1 --json >/dev/null 2>"$TMP/to.err"; rc=$?
assert_rc "$rc" 3 "超时返回 3"

# 两轮：第二轮未证明修复仍阻塞；第三轮不再调用模型
B="$(new_repo)"; cd "$B"; printf 'b=1\n' >>a.py
rm -rf "$TMP/fcseq"; mkdir -p "$TMP/fcseq"
cat >"$TMP/fcseq/1.payload" <<'EOF'
{"verdict":"block","round":1,"scope":"x","blockers":1,"nits":0,"findings":[{"severity":"BLOCKER","title":"bad null","where":"a.py:1","trigger":"call f()","impact":"crash","fix":"handle","runnable":true}],"previous":[]}
EOF
cat >"$TMP/fcseq/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"still_present","evidence":"a.py:1 unchanged"}]}
EOF
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --json >"$TMP/r1.json" 2>/dev/null; rc=$?
assert_rc "$rc" 4 "首轮 BLOCKER 返回 4"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --json >"$TMP/r2.json" 2>/dev/null; rc=$?
assert_rc "$rc" 5 "复审未修复仍阻断返回 5"
if jq -e '.verdict=="block" and .blockers>=1 and (.findings[]|select(.title|contains("未关闭")))' "$TMP/r2.json" >/dev/null 2>&1; then ok "复审未关闭项合成阻断 finding"; else bad "复审结果缺未关闭项：$(cat "$TMP/r2.json")"; fi
n_before="$(cat "$FAKE_CODEX_COUNT")"
"$WORKKIT/bin/codex-review" --json >/dev/null 2>"$TMP/r3.err"; rc=$?
assert_rc "$rc" 5 "两轮后第三次拒绝"
assert_eq "$(cat "$FAKE_CODEX_COUNT")" "$n_before" "第三次不再调用模型"
rc=0; "$WORKKIT/bin/codex-review" --reset --json >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 6 "非交互终端 --reset 被拒"
rc=0; "$WORKKIT/bin/codex-review" --round 1 --json >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 6 "非交互终端 --round 被拒"
rc=0; "$WORKKIT/bin/codex-review" --no-escalate --json >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 6 "非交互终端 --no-escalate 被拒"

# 正确修复（正例实际修改候选文件）与反例（候选未变：空证据、错误位置、硬标 fixed、合法误报反证）
cat >"$TMP/check-guard" <<'EOF'
#!/usr/bin/env bash
grep -qx 'guard = True' a.py
EOF
chmod +x "$TMP/check-guard"
F="$(new_repo)"; cd "$F"; printf 'f=1\n' >>a.py
rm -rf "$TMP/fcseq"; mkdir -p "$TMP/fcseq"
cat >"$TMP/fcseq/1.payload" <<'EOF'
{"verdict":"block","round":1,"scope":"x","blockers":1,"nits":0,"findings":[{"severity":"BLOCKER","title":"bad","where":"a.py:1","trigger":"t","impact":"i","fix":"f","runnable":false}],"previous":[]}
EOF
cat >"$TMP/fcseq/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"fixed","evidence":"a.py:3 added guard"}]}
EOF
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json >/dev/null 2>&1 || true
# 正例：真正修改候选文件后再复审
printf 'guard = True\n' >>a.py
out="$(FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "复审修改候选并给出有效位置证据后通过"
if printf '%s' "$out" | jq -e '.verdict=="pass" and .round==2 and (.["previous"][0].status=="fixed")' >/dev/null; then ok "复审输出记录 previous"; else bad "复审输出异常：$out"; fi

# 反例 1：候选未变且硬标 fixed -> 拒绝通过（exit 5）
FU="$(new_repo)"; cd "$FU"; printf 'f=1\n' >>a.py
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json >/dev/null 2>&1 || true
FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json >"$TMP/fu2.json" 2>/dev/null; rc=$?
assert_rc "$rc" 5 "候选未变声称 fixed 被拦截"
assert_contains "$(cat "$TMP/fu2.json")" "候选未变" "候选未变拦截给出明确原因"

# 反例 2：修改候选但证据引用不存在文件/越界行号 -> 拦截
FB="$(new_repo)"; cd "$FB"; printf 'f=1\n' >>a.py
rm -rf "$TMP/fcseq_badloc"; mkdir -p "$TMP/fcseq_badloc"
cp "$TMP/fcseq/1.payload" "$TMP/fcseq_badloc/1.payload"
cat >"$TMP/fcseq_badloc/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"fixed","evidence":"missing.py:99 fixed"}]}
EOF
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_badloc" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json >/dev/null 2>&1 || true
printf 'guard = True\n' >>a.py
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_badloc" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json >"$TMP/fb2.json" 2>/dev/null; rc=$?
assert_rc "$rc" 5 "修复证据引用不存在位置被拦截"

# 反例 3：候选未变但提供可核验的误报反证（false_positive）-> 允许关闭并记录
FP="$(new_repo)"; cd "$FP"; printf 'guard = True\n' >>a.py
rm -rf "$TMP/fcseq_fp"; mkdir -p "$TMP/fcseq_fp"
cp "$TMP/fcseq/1.payload" "$TMP/fcseq_fp/1.payload"
cat >"$TMP/fcseq_fp/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"false_positive","evidence":"a.py:2 guard already enabled"}]}
EOF
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_fp" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json >/dev/null 2>&1 || true
out="$(FAKE_CODEX_SEQ_DIR="$TMP/fcseq_fp" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-guard" --json 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "候选未变但提供可核验误报反证允许关闭"
if printf '%s' "$out" | jq -e '.verdict=="pass" and .previous[0].status=="false_positive"' >/dev/null 2>&1; then ok "误报反证保留在 previous 中"; else bad "误报输出异常：$out"; fi

# 合并提交（无冲突合并）不当作空集；二进制文件单列摘要；.env 凭据脱敏不进补丁
MG="$(new_repo)"; cd "$MG"
main_br="$(git rev-parse --abbrev-ref HEAD)"
git checkout -qb feat-merge
printf 'feat=1\n' >feat.py
git add feat.py && git commit -qm "add feat"
git checkout -q "$main_br"
printf 'main=2\n' >main_only.py
git add main_only.py && git commit -qm "add main_only"
git merge --no-ff -qm "merge feat" feat-merge
rm -f "$FAKE_CODEX_COUNT"
out="$("$WORKKIT/bin/codex-review" --commit HEAD --json 2>"$TMP/mg.err")"; rc=$?
assert_rc "$rc" 0 "无冲突合并提交可按第一父提交审查"
mg_log="$(jq -r '.[].log_dir' "$MG/.git/agent-kit/review-state.json")"
assert_contains "$(cat "$mg_log/files.txt")" "feat.py" "合并提交纳入合入文件"

# 二进制文件 + .env 凭据脱敏（使用无害假标记）
SB="$(new_repo)"; cd "$SB"
printf 'DUMMY_TOKEN=fixture-secret-marker-999\n' >.env
python3 -c 'open("blob.bin","wb").write(b"\x00\x01\x02\x03binarydata")'
rm -f "$FAKE_CODEX_COUNT"
out="$("$WORKKIT/bin/codex-review" --json 2>"$TMP/sb.err")"; rc=$?
assert_rc "$rc" 2 "含 .env 与二进制文件的改动需独立核对"
if jq -e '.verdict=="needs_check" and (.needs_check|length)==2' <<<"$out" >/dev/null; then
  ok "脱敏和二进制文件各有待核项"
else bad "待核项缺失：$out"; fi
sb_log="$(jq -r '.[].log_dir' "$SB/.git/agent-kit/review-state.json")"
assert_contains "$(cat "$sb_log/files.txt")" ".env" ".env 保留在审查文件清单中"
assert_not_contains "$(cat "$sb_log/diff.patch")" "fixture-secret-marker-999" ".env 凭据内容已从补丁脱敏"
assert_contains "$(cat "$sb_log/diff.patch")" "REDACTED SECRET FILE" "补丁记录脱敏占位"
if jq -e '.[].escalated==true' "$SB/.git/agent-kit/review-state.json" >/dev/null 2>&1; then ok ".env 触发敏感升档"; else bad ".env 未触发升档"; fi
if jq -e 'length==1 and .[0].path=="blob.bin" and (.[0].sha256|length)==64' "$sb_log/binary-files.json" >/dev/null 2>&1; then
  ok "二进制文件单列摘要与 sha256"
else bad "二进制摘要异常：$(cat "$sb_log/binary-files.json" 2>/dev/null)"; fi

# T02-T07 回归并入主测试集：子目录范围一致、缺 previous 拒绝、空白证据拒绝、两周期归档、并发互斥、调用失败保留阻断
SD="$(new_repo)"; mkdir -p "$SD/src" "$SD/auth"; printf 'x=2\n' >"$SD/a.py"; printf 'flag=1\n' >"$SD/auth/new.py"
rm -f "$FAKE_CODEX_COUNT"
out="$(cd "$SD/src" && "$WORKKIT/bin/codex-review" --json 2>"$TMP/sd.err")"; rc=$?
assert_rc "$rc" 0 "子目录启动审查成功"
sd_log="$(jq -r '.[].log_dir' "$SD/.git/agent-kit/review-state.json")"
assert_contains "$(cat "$sd_log/files.txt")" "auth/new.py" "子目录启动仍纳入仓库根相对路径与未跟踪敏感文件"
if jq -e '.[].escalated==true' "$SD/.git/agent-kit/review-state.json" >/dev/null 2>&1; then ok "子目录启动同样触发敏感路径升档"; else bad "子目录启动未升档"; fi

MP="$(new_repo)"; cd "$MP"; printf 'x=2\n' >a.py
FAKE_CODEX_JSON='{"verdict":"pass","round":1,"scope":"x","blockers":0,"nits":0,"findings":[]}' "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1; rc=$?
assert_rc "$rc" 2 "缺少必填 previous 字段按 Schema 拒绝"

BL="$(new_repo)"; cd "$BL"; printf 'x=2\n' >a.py
rm -rf "$TMP/fcseq_bl"; mkdir -p "$TMP/fcseq_bl"
cp "$TMP/fcseq/1.payload" "$TMP/fcseq_bl/1.payload"
cat >"$TMP/fcseq_bl/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"fixed","evidence":"   "}]}
EOF
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_bl" "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1 || true
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_bl" "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1; rc=$?
assert_rc "$rc" 2 "空白修复证据拒绝且不覆盖旧阻断"

cat >"$TMP/check-value" <<'EOF'
#!/usr/bin/env bash
grep -qx x=3 a.py
EOF
chmod +x "$TMP/check-value"
CY="$(new_repo)"; cd "$CY"; printf 'x=2\n' >a.py
rm -rf "$TMP/fcseq_cy"; mkdir -p "$TMP/fcseq_cy"
cp "$TMP/fcseq/1.payload" "$TMP/fcseq_cy/1.payload"
cat >"$TMP/fcseq_cy/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"fixed","evidence":"a.py:1 guard"}]}
EOF
cp "$TMP/fcseq/1.payload" "$TMP/fcseq_cy/3.payload"
cp "$TMP/fcseq/1.payload" "$TMP/fcseq_cy/4.payload"
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_cy" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-value" --json >/dev/null 2>&1; r1=$?
printf 'x=3\n' >a.py
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_cy" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-value" --json >/dev/null 2>&1; r2=$?
printf 'x=4\n' >a.py
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_cy" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-value" --json >/dev/null 2>&1; r3=$?
FAKE_CODEX_SEQ_DIR="$TMP/fcseq_cy" "$WORKKIT/bin/codex-review" --repro-check "$TMP/check-value" --json >/dev/null 2>&1; r4=$?
assert_eq "$r1,$r2,$r3,$r4" "4,0,4,5" "两周期独立计数且退出序为 4,0,4,5"
assert_eq "$(jq -r '.[].verdict' "$CY/.git/agent-kit/review-state.json")" "block" "周期二阻断不被周期一 pass 覆盖"
assert_eq "$(jq -r '.[].archive | length' "$CY/.git/agent-kit/review-state.json")" "1" "周期一已只读归档"

CC="$(new_repo)"; cd "$CC"; printf 'x=2\n' >a.py
FAKE_CODEX_SLEEP=1.2 FAKE_CODEX_JSON="$(cat "$TMP/fcseq/1.payload")" "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1 &
cc_p1=$!
sleep 0.25
"$WORKKIT/bin/codex-review" --json >/dev/null 2>&1; cc_r2=$?
wait "$cc_p1"; cc_r1=$?
assert_rc "$cc_r1" 4 "并发首轮正常返回阻断 4"
assert_rc "$cc_r2" 2 "同范围并发次轮被互斥拦截"
assert_eq "$(jq -r '.[].verdict' "$CC/.git/agent-kit/review-state.json")" "block" "并发次轮未篡改顶层判定"

EF="$(new_repo)"; cd "$EF"; printf 'x=2\n' >a.py
FAKE_CODEX_JSON="$(cat "$TMP/fcseq/1.payload")" "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1; ef1=$?
FAKE_CODEX_RC=3 "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1; ef2=$?
ef3_out="$("$WORKKIT/bin/codex-review" --json 2>/dev/null)"; ef3=$?
assert_eq "$ef1,$ef2,$ef3" "4,2,5" "调用失败另记尝试且不抹掉旧阻断"
if printf '%s' "$ef3_out" | jq -e '.blockers >= 1' >/dev/null 2>&1; then ok "调用失败后复试仍保留未关闭阻断数"; else bad "旧阻断丢失：$ef3_out"; fi

# ===========================================================================
section "codex-worker 沙箱参数、进程失败与写锁"
write_fake_codex
export FAKE_CODEX_ARGS_LOG="$TMP/cw-args.log"; : >"$FAKE_CODEX_ARGS_LOG"
export FAKE_CODEX_COUNT="$TMP/cw-count"; rm -f "$FAKE_CODEX_COUNT"
export FAKE_CODEX_PLAIN="final reply"
export FAKE_CODEX_SID="sid-cw1"
W="$(new_repo)"; cd "$W"
out="$("$WORKKIT/bin/codex-worker" "$W" "目标：x
判定：pytest -q 全过" 2>"$TMP/cw.err")"; rc=$?
assert_rc "$rc" 0 "codex-worker 正常完成"
assert_contains "$(cat "$FAKE_CODEX_ARGS_LOG")" "sandbox_workspace_write.network_access=false" "默认禁用外网"
assert_contains "$(cat "$FAKE_CODEX_ARGS_LOG")" "-s workspace-write" "写沙箱显式指定"
assert_contains "$out" "SESSION=sid-cw1" "记录会话 ID"
meta="$(ls -t "$WORKKIT/state/codex/meta-"*.json | head -1)"
if jq -e '.sandbox=="workspace-write" and .network==false and (.tree|length>0)' "$meta" >/dev/null 2>&1; then ok "元数据记录权限与树"; else bad "元数据异常：$meta"; fi

rc=0; "$WORKKIT/bin/codex-worker" "$W" "没有判定行" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 1 "缺判定行拒绝派出"

: >"$FAKE_CODEX_ARGS_LOG"
FAKE_CODEX_SID="sid-ro" FAKE_CODEX_RC=2 "$WORKKIT/bin/codex-worker" --readonly "$W" "看看" >/dev/null 2>"$TMP/cwrc.err"; rc=$?
assert_rc "$rc" 2 "非零退出即使有残留回复也失败"
assert_contains "$(cat "$TMP/cwrc.err")" "非零退出" "非零退出有提示"

# 续聊：校验工作树/沙箱/网络
rc=0; FAKE_CODEX_SID="sid-cw1" "$WORKKIT/bin/codex-worker" --resume sid-cw1 --network "$W" "继续
判定：无" >/dev/null 2>"$TMP/res1.err" || rc=$?
assert_eq "$rc" 1 "续聊不能扩大网络权限"
rc=0; "$WORKKIT/bin/codex-worker" --resume sid-cw1 --readonly "$W" "继续" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 1 "续聊不能改变沙箱"
W2="$(new_repo)"
rc=0; "$WORKKIT/bin/codex-worker" --resume sid-cw1 "$W2" "继续" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 1 "续聊不能换工作树"
rc=0; FAKE_CODEX_SID="sid-cw1" "$WORKKIT/bin/codex-worker" --resume sid-cw1 "$W" "继续" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "同树同权限续聊可继续"

# 后台只回执 + 状态查询 + 写锁防并发
: >"$FAKE_CODEX_COUNT"
out="$(FAKE_CODEX_SLEEP=1 FAKE_CODEX_SID="sid-bg" "$WORKKIT/bin/codex-worker" --bg "$W" "目标：bg
判定：pytest -q 全过" 2>"$TMP/bg.err")"; rc=$?
assert_rc "$rc" 0 "后台派发返回受理"
run_id="$(printf '%s' "$out" | sed -n 's/.*run=\([^ ]*\).*/\1/p' | head -1)"
[ -n "$run_id" ] && ok "后台返回追踪 ID" || bad "后台缺追踪 ID"
rc=0
FAKE_CODEX_SID="sid-conflict" "$WORKKIT/bin/codex-worker" "$W" "目标：y
判定：pytest -q 全过" >/dev/null 2>"$TMP/lock.err" || rc=$?
assert_rc "$rc" 4 "同工作树活跃写者被写锁拒绝"
for i in $(seq 1 30); do [ -f "$WORKKIT/state/codex/done-$run_id.json" ] && break; sleep 0.1; done
assert_file "$WORKKIT/state/codex/done-$run_id.json" "后台完成后写 done 标记"
out="$("$WORKKIT/bin/codex-worker" --status "$run_id" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "后台 status 查询成功"
rc=0
FAKE_CODEX_SID="sid-after" "$WORKKIT/bin/codex-worker" "$W" "目标：z
判定：pytest -q 全过" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "写者退出后锁自动释放"

# T12：子目录写者持物理工作树根锁时，同子目录与根目录再次启动均拒绝
mkdir -p "$W/sub"
out="$(FAKE_CODEX_SLEEP=1 FAKE_CODEX_SID="sid-sub" "$WORKKIT/bin/codex-worker" --bg "$W/sub" "目标：sub
判定：pytest -q 全过" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "子目录后台写者启动成功"
sub_run_id="$(printf '%s' "$out" | sed -n 's/.*run=\([^ ]*\).*/\1/p' | head -1)"
rc=0; "$WORKKIT/bin/codex-worker" "$W/sub" "目标：y
判定：pytest -q 全过" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 4 "子目录写者存活时同子目录再写被拒"
rc=0; "$WORKKIT/bin/codex-worker" "$W" "目标：y
判定：pytest -q 全过" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 4 "子目录写者存活时根目录再写同样被拒"
for i in $(seq 1 30); do [ -f "$WORKKIT/state/codex/done-$sub_run_id.json" ] && break; sleep 0.1; done

# C02/C04：残缺会话元数据拒绝恢复；--schema 真正校验 Schema；--status 核对已死孤儿进程
mkdir -p "$WORKKIT/state/codex/sessions"
printf '{"tree":"%s"}\n' "$W" >"$WORKKIT/state/codex/sessions/sid-incomplete.json"
rc=0; "$WORKKIT/bin/codex-worker" --resume sid-incomplete "$W" "继续" >/dev/null 2>"$TMP/cw-inc.err" || rc=$?
assert_eq "$rc" 1 "残缺授权元数据拒绝自动恢复"
cat >"$TMP/bool.schema.json" <<'EOF'
{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}
EOF
rc=0; FAKE_CODEX_PLAIN='{}' "$WORKKIT/bin/codex-worker" --readonly --schema "$TMP/bool.schema.json" "$W" "检查" >/dev/null 2>"$TMP/cw-sch.err" || rc=$?
assert_rc "$rc" 2 "--schema 拒绝不满足必填布尔字段的空对象"
rc=0; FAKE_CODEX_PLAIN='{"ok":true}' "$WORKKIT/bin/codex-worker" --readonly --schema "$TMP/bool.schema.json" "$W" "检查" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "--schema 接受合规 JSON"
jq -nc --arg host "$(hostname 2>/dev/null || printf host)" '{runId:"dead-run",pid:999999,host:$host}' >"$WORKKIT/state/codex/meta-dead-run.json"
out="$("$WORKKIT/bin/codex-worker" --status dead-run 2>/dev/null)"; rc=$?
assert_rc "$rc" 2 "已退出无 done 标记的 run 返回非零"
assert_contains "$out" '"state":"orphaned"' "--status 识别孤儿已退出进程"

# ===========================================================================
section "agy-ask 最小沙箱与进程判定"
cat >"$HOME_DIR/.gemini/antigravity-cli/antigravity-oauth-token" <<'EOF'
{"token":"test"}
EOF
chmod 600 "$HOME_DIR/.gemini/antigravity-cli/antigravity-oauth-token"
printf 'topsecret\n' >"$TMP/secret.txt"
A="$(new_repo)"; cd "$A"
write_fake_agy() {
  local script="$1"
  {
    printf '#!/bin/sh\n'
    printf '%s\n' "$script"
  } >"$BIN/agy"
  chmod +x "$BIN/agy"
}
write_fake_agy 'secret=hidden; [ -e "'"$TMP/secret.txt"'" ] && secret=visible
proj=no; [ -w "$PWD" ] && proj=yes
tmp=no; [ -w "$TMPDIR" ] && tmp=yes
auth=no; [ -s "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" ] && auth=yes
echo "{\"response\":\"secret=$secret projwrite=$proj tmpwrite=$tmp auth=$auth home=$HOME orca=${ORCA_MCP_TOKEN:-unset} test=${TEST_SECRET:-unset}\",\"conversation_id\":\"c1\",\"status\":\"SUCCESS\"}"'
out="$(TEST_SECRET=leak "$WORKKIT/bin/agy-ask" --raw "$A" "侦察任务" 2>"$TMP/agy.err")"; rc=$?
assert_rc "$rc" 0 "agy-ask 沙箱内返回成功"
assert_contains "$out" "secret=hidden" "宿主其他文件不可见"
assert_contains "$out" "projwrite=no" "项目目录只读"
assert_contains "$out" "tmpwrite=yes" "会话临时目录可写"
assert_contains "$out" "auth=yes" "按需复制模型认证"
assert_contains "$out" "home=/sandbox/home" "HOME 使用会话沙箱"
assert_contains "$out" "orca=unset" "无关宿主凭据不传入"
assert_contains "$out" "test=unset" "清空环境后只传白名单"

write_fake_agy 'echo "{\"response\":\"stale\",\"conversation_id\":\"c2\",\"status\":\"SUCCESS\"}"
exit 2'
rc=0; "$WORKKIT/bin/agy-ask" --raw "$A" "任务" >/dev/null 2>"$TMP/agyrc.err" || rc=$?
assert_rc "$rc" 2 "agy 非零退出不因残留回复放行"
write_fake_agy 'echo "{\"response\":\"err\",\"conversation_id\":\"c3\",\"status\":\"ERROR\"}"
exit 0'
rc=0; "$WORKKIT/bin/agy-ask" --raw "$A" "任务" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "非 SUCCESS 状态失败"

write_fake_agy 'sleep 0.6
echo "{\"response\":\"bg done\",\"conversation_id\":\"c4\",\"status\":\"SUCCESS\"}"'
out="$("$WORKKIT/bin/agy-ask" --bg "$A" "任务" 2>"$TMP/agyrun.err")"; rc=$?
assert_rc "$rc" 0 "agy-ask 后台受理"
run_id="$(printf '%s' "$out" | sed -n 's/.*run=\([^ ]*\).*/\1/p' | head -1)"
[ -n "$run_id" ] && ok "agy-ask 后台返回追踪 ID" || bad "agy-ask 后台缺追踪 ID"
for i in $(seq 1 40); do [ -f "$WORKKIT/state/agy/done-$run_id.json" ] && break; sleep 0.1; done
assert_file "$WORKKIT/state/agy/done-$run_id.json" "agy-ask 后台写 done 标记"
rc=0; "$WORKKIT/bin/agy-ask" --status "$run_id" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "agy-ask --status 查询成功"

# C01/C04/D08：按项目隔离历史、屏蔽 .env、--include 最小挂载、孤儿状态检测、不混入模式 B 规则
printf 'TOP_SECRET=dummy-env-val\n' >"$A/.env"
mkdir -p "$A/allowed" "$A/other"
printf 'yes\n' >"$A/allowed/ok.txt"
printf 'no\n' >"$A/other/hide.txt"
write_fake_agy 'env_len="$(wc -c < "$PWD/.env" 2>/dev/null | tr -d " ")"
other_vis=no; [ -e "$PWD/other/hide.txt" ] && other_vis=yes
allow_vis=no; [ -e "$PWD/allowed/ok.txt" ] && allow_vis=yes
prompt_arg="$1"
prompt_file="${prompt_arg#--print=@}"
has_mode_b=no; grep -q "模式 B" "$prompt_file" 2>/dev/null && has_mode_b=yes
echo "{\"response\":\"env_len=$env_len other=$other_vis allow=$allow_vis modeb=$has_mode_b\",\"conversation_id\":\"c5\",\"status\":\"SUCCESS\"}"'
out="$("$WORKKIT/bin/agy-ask" --raw "$A" "侦察" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "agy-ask 自动屏蔽 .env 且不混入模式 B"
assert_contains "$out" "env_len=0" "沙箱内 .env 内容被屏蔽"
assert_contains "$out" "modeb=no" "未初始化目录只补模式 A 顾问规则"
out="$("$WORKKIT/bin/agy-ask" --raw --include allowed "$A" "只看获准目录" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "agy-ask --include 成功"
assert_contains "$out" "allow=yes" "--include 获准子路径可读"
assert_contains "$out" "other=no" "--include 未授权同级目录不可见"
A2="$(new_repo)"
"$WORKKIT/bin/agy-ask" --raw "$A2" "项目二" >/dev/null 2>&1
proj_stores="$(find "$WORKKIT/state/agy/projects" -maxdepth 1 -mindepth 1 -type d | wc -l | tr -d ' ')"
if [ "$proj_stores" -ge 2 ]; then ok "agy-ask 按项目物理根隔离会话存储"; else bad "agy-ask 未隔离项目历史（$proj_stores）"; fi
jq -nc --arg host "$(hostname 2>/dev/null || printf host)" '{runId:"agy-dead",pid:999999,host:$host}' >"$WORKKIT/state/agy/meta-agy-dead.json"
out="$("$WORKKIT/bin/agy-ask" --status agy-dead 2>/dev/null)"; rc=$?
assert_rc "$rc" 2 "agy-ask --status 识别已退出孤儿进程"
assert_contains "$out" '"state":"orphaned"' "agy-ask --status 输出 orphaned"

# ===========================================================================
section "project-init 校验、事务与归属"
write_fake_codex
P="$(new_repo)"; cd "$P"
printf 'my rule\nno newline' >CLAUDE.md; chmod 644 CLAUDE.md
"$WORKKIT/bin/project-init" --dry-run . >"$TMP/pi-dry.out" 2>&1; rc=$?
assert_rc "$rc" 0 "project-init dry-run 成功"
assert_no_file "$P/AGENTS.md" "dry-run 不创建文件"
assert_no_file "$P/.git/agent-kit" "dry-run 不创建状态目录"
assert_eq "$(cat CLAUDE.md)" "$(printf 'my rule\nno newline')" "dry-run 不改内容"
"$WORKKIT/bin/project-init" . >"$TMP/pi-add.out" 2>&1; rc=$?
assert_rc "$rc" 0 "project-init 写入成功"
assert_file "$P/AGENTS.md" "生成 AGENTS.md"
assert_not_contains "$(cat "$P/AGENTS.md")" "三类灰区" "AGENTS.md 剥离审查分级块（D06）"
assert_file "$P/GEMINI.md" "生成 GEMINI.md"
assert_eq "$(grep -c 'agent-kit:start' CLAUDE.md)" "1" "CLAUDE.md 有一个标记块"
assert_eq "$(stat -c '%a' CLAUDE.md)" "600" "现有规则权限收紧到 600"
assert_contains "$(cat "$TMP/pi-add.out")" "644 → 600" "权限变化明示"
assert_contains "$(cat .worktreeinclude)" "AGENTS.md" ".worktreeinclude 记录规则文件"
"$WORKKIT/bin/project-init" . >/dev/null 2>&1; rc=$?
assert_rc "$rc" 0 "project-init 幂等重跑"
assert_eq "$(grep -c 'agent-kit:start' CLAUDE.md)" "1" "重跑不叠加标记块"
"$WORKKIT/bin/project-init" --remove . >/dev/null 2>&1; rc=$?
assert_rc "$rc" 0 "project-init --remove 成功"
assert_no_file "$P/AGENTS.md" "卸载删除注入文件"
assert_not_contains "$(cat CLAUDE.md)" "agent-kit:start" "卸载清掉标记块"
# C09：无尾换行原文件安装再卸载后逐字节还原（不多出换行！）
if python3 -c 'import sys; assert open(sys.argv[1],"rb").read() == b"my rule\nno newline"' "$P/CLAUDE.md"; then
  ok "无尾换行原文件安装再卸载逐字节还原"
else bad "无尾换行原文件卸载后字节变化"; fi
assert_no_file "$P/.worktreeinclude" "卸载删除本脚本创建的 .worktreeinclude"

# C09：预存空文件卸载后不消失；用户后来新增的重复 .worktreeinclude 行保留
Q="$(new_repo)"; cd "$Q"
: >CLAUDE.md
printf 'custom.txt\n' >.worktreeinclude; chmod 644 .worktreeinclude
"$WORKKIT/bin/project-init" . >/dev/null 2>&1
assert_eq "$(head -1 .worktreeinclude)" "custom.txt" "已有 .worktreeinclude 首行保留"
assert_eq "$(wc -l <.worktreeinclude | tr -d ' ')" "4" "追加三行规则文件"
assert_eq "$(stat -c '%a' .worktreeinclude)" "644" ".worktreeinclude 权限保持不变"
printf 'AGENTS.md\n' >>.worktreeinclude
"$WORKKIT/bin/project-init" --remove . >/dev/null 2>&1
assert_file "$Q/CLAUDE.md" "预存空文件卸载后保留不删除"
assert_eq "$(wc -c <"$Q/CLAUDE.md" | tr -d ' ')" "0" "预存空文件恢复为空字节"
assert_eq "$(grep -cxF 'AGENTS.md' "$Q/.worktreeinclude")" "1" "用户后来新增的重复 .worktreeinclude 行被保留"
assert_file "$Q/.worktreeinclude" "原已存在的 .worktreeinclude 不整份删除"

# 坏标记 / 软链拒绝且不写其它文件
X="$(new_repo)"; cd "$X"
printf '<!-- agent-kit:start -->\nfoo\n<!-- agent-kit:start -->\n<!-- agent-kit:end -->\n' >CLAUDE.md
cp CLAUDE.md "$TMP/dup.orig"
rc=0; "$WORKKIT/bin/project-init" . >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "重复标记拒绝"
assert_no_file "$X/AGENTS.md" "坏标记时其它文件也不写入"
if cmp -s CLAUDE.md "$TMP/dup.orig"; then ok "坏标记原文件不变"; else bad "坏标记改动了原文件"; fi
Y="$(new_repo)"; cd "$Y"
ln -s "$TMP/target.md" CLAUDE.md
rc=0; "$WORKKIT/bin/project-init" . >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && ok "软链目标拒绝" || bad "软链目标未拒绝"
assert_no_file "$TMP/target.md" "软链目标未被写入"

# T08：写入目标失败与回滚同时受阻时，仓库根目录仍保留逐字节原件副本
PIF="$(new_repo)"; cd "$PIF"
printf 'keep-me-exact' >"$PIF/CLAUDE.md"
cat >"$BIN/mv" <<'EOF'
#!/usr/bin/env bash
if [ "${!#}" = "${FAIL_MV_DEST:-}" ]; then exit 71; fi
exec /usr/bin/mv "$@"
EOF
chmod +x "$BIN/mv"
rc=0; FAIL_MV_DEST="$PIF/CLAUDE.md" "$WORKKIT/bin/project-init" "$PIF" >/dev/null 2>"$TMP/pif.err" || rc=$?
rm -f "$BIN/mv"
assert_rc "$rc" 2 "project-init 替换目标失败返回 2"
if python3 - "$PIF" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
found = [f.name for f in p.iterdir() if f.is_file() and f.read_bytes() == b"keep-me-exact"]
sys.exit(0 if found else 1)
PY
then ok "写失败后仓库根目录保留逐字节原件副本"; else bad "写失败后原件丢失"; fi

# ===========================================================================
section "worktree-new 归属与删除保护"
W="$(new_repo)"; cd "$W"
setup_base="$(dirname "$W")"
env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" feat-a >"$TMP/wt1.out" 2>"$TMP/wt1.err"; rc=$?
assert_rc "$rc" 0 "创建外部工作树"
WT="$(cat "$TMP/wt1.out")"
assert_file "$WT/a.py" "新工作树就位"
printf 'dirty\n' >"$WT/untracked.txt"
rc=0; env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" --remove feat-a >/dev/null 2>"$TMP/wt2.err" || rc=$?
assert_rc "$rc" 1 "有未跟踪文件默认拒绝删除"
assert_contains "$(cat "$TMP/wt2.err")" "untracked.txt" "列出未保全文件"
rc=0; env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" --remove feat-a --force >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "--force 删除"
assert_no_file "$WT" "工作树已删除"
if git -C "$W" rev-parse --verify feat-a >/dev/null 2>&1; then ok "分支未自动删除"; else bad "分支被意外删除"; fi
rc=0; env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" --remove ../../x >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && ok "路径穿越被拒" || bad "路径穿越未拒"
ORCA_CLI_COMMAND="$BIN/orca" "$WORKKIT/bin/worktree-new" "$W" feat-b >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "Orca 会话内拒绝建树" || bad "Orca 会话内建树未拒"
# 活跃写锁阻止删除
env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" feat-c >/dev/null 2>&1
WT="$(dirname "$W")/$(basename "$W").worktrees/feat-c"
WT_REAL="$(cd "$WT" && pwd -P)"
hash="$(printf '%s' "$WT_REAL" | sha1sum | cut -c1-12)"
mkdir -p "$WORKKIT/state/codex/locks"
( flock -x 9; sleep 2 ) 9>"$WORKKIT/state/codex/locks/$hash.lock" &
lock_bg=$!
sleep 0.2
rc=0; env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" --remove feat-c --force >/dev/null 2>"$TMP/wt3.err" || rc=$?
assert_rc "$rc" 1 "活跃写锁阻止删除工作树"
wait "$lock_bg" 2>/dev/null || true

# C07：拒绝通过同级软链别名删除登记工作树；分支已存在时建树失败不动原分支
ln -s "$WT_REAL" "$(dirname "$WT_REAL")/alias-c"
rc=0; env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" --remove alias-c --force >/dev/null 2>"$TMP/wt-alias.err" || rc=$?
assert_rc "$rc" 1 "拒绝通过软链别名删除工作树"
assert_file "$WT_REAL/a.py" "别名拒绝后原工作树完好"
rm -f "$(dirname "$WT_REAL")/alias-c"
git -C "$W" branch pre-existing-br >/dev/null 2>&1
rc=0; env -u ORCA_CLI_COMMAND "$WORKKIT/bin/worktree-new" "$W" pre-existing-br >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 1 "同名既有分支拒绝建树"
if git -C "$W" show-ref --verify --quiet refs/heads/pre-existing-br; then ok "建树失败不误删既有分支"; else bad "既有分支被删"; fi

# ===========================================================================
section "ccf-init 校验、归属与原子替换"
FIX="$TMP/fixture"
mkdir -p "$FIX/skills/foo/references" "$FIX/skills/bar"
cat >"$FIX/skills/foo/SKILL.md" <<'EOF'
---
name: foo
description: foo skill
---
# Foo
Read [guide](references/guide.md).
EOF
printf 'guide\n' >"$FIX/skills/foo/references/guide.md"
cat >"$FIX/skills/bar/SKILL.md" <<'EOF'
---
name: bar
description: bar skill
---
# Bar
EOF
git -C "$FIX" init -q; git -C "$FIX" config user.email t@e; git -C "$FIX" config user.name t
git -C "$FIX" add .; git -C "$FIX" commit -qm init
export FIXTURE="$FIX"
cat >"$BIN/git" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "clone" ]; then
  dest="${@: -1}"
  cp -a "$FIXTURE/." "$dest/"
  exit 0
fi
exec /usr/bin/git "$@"
EOF
chmod +x "$BIN/git"
C="$(new_repo)"; cd "$C"
"$WORKKIT/bin/ccf-init" --dry-run owner/repo#foo >"$TMP/ccf-dry.out" 2>&1; rc=$?
assert_rc "$rc" 0 "ccf-init dry-run 成功"
assert_no_file "$C/.agents" "dry-run 不建目标目录"
assert_no_file "$C/.ccf-init.state.json" "dry-run 不写状态"
"$WORKKIT/bin/ccf-init" owner/repo#foo >"$TMP/ccf-i.out" 2>&1; rc=$?
assert_rc "$rc" 0 "ccf-init 安装"
assert_file "$C/.agents/skills/foo/SKILL.md" "Skill 已安装"
if jq -e '.targets[".agents/skills"].foo | (.commit|length)==40 and (.manifest|length)>=3 and .source=="owner/repo" and (.name=="foo")' "$C/.ccf-init.state.json" >/dev/null; then
  ok "记录来源、固定提交与逐文件摘要"
else bad "状态记录不完整"; fi
mkdir -p "$C/.agents/skills/bar"; printf 'mine\n' >"$C/.agents/skills/bar/SKILL.md"
rc=0; "$WORKKIT/bin/ccf-init" owner/repo#bar >/dev/null 2>"$TMP/ccf-b.err" || rc=$?
assert_rc "$rc" 3 "拒绝覆盖手写同名目录"
assert_eq "$(cat "$C/.agents/skills/bar/SKILL.md")" "mine" "手写内容保持"
printf 'edit\n' >>"$C/.agents/skills/foo/SKILL.md"
rc=0; "$WORKKIT/bin/ccf-init" owner/repo#foo >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 3 "拒绝覆盖已修改的托管目录"
rc=0; "$WORKKIT/bin/ccf-init" --remove >/dev/null 2>"$TMP/ccf-rm1.err" || rc=$?
assert_rc "$rc" 0 "卸载保留已修改目录"
assert_file "$C/.agents/skills/foo/SKILL.md" "已修改目录未被删除"
rm -rf "$C/.agents/skills/foo"
"$WORKKIT/bin/ccf-init" owner/repo#foo >/dev/null 2>&1
"$WORKKIT/bin/ccf-init" --remove >/dev/null 2>&1; rc=$?
assert_rc "$rc" 0 "卸载未修改的托管项"
assert_no_file "$C/.agents/skills/foo" "托管目录被删除"
assert_eq "$(cat "$C/.agents/skills/bar/SKILL.md")" "mine" "手写目录在卸载后仍在"
# 缺失相对引用拒绝
cat >"$FIX/skills/bar/SKILL.md" <<'EOF'
---
name: bar
description: bar skill
---
See [missing](references/none.md).
EOF
git -C "$FIX" commit -qam broken
C2="$(new_repo)"; cd "$C2"
rc=0; "$WORKKIT/bin/ccf-init" owner/repo#bar >/dev/null 2>"$TMP/ccf-bad.err" || rc=$?
assert_rc "$rc" 3 "SKILL.md 缺失相对引用被拒"
assert_no_file "$C2/.agents/skills/bar" "校验失败的 Skill 不落盘"
rc=0; "$WORKKIT/bin/ccf-init" owner/repo --list >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "--list 只列出不安装"
assert_no_file "$C2/.agents" "--list 不建目标目录"

# C05/C06：祖先软链越出仓外（.agents -> outside）被全部动作拦截，仓外哨兵完好
OUTSIDE_DIR="$TMP/outside-sentinel"
mkdir -p "$OUTSIDE_DIR/skills/keep"
printf 'sentinel\n' >"$OUTSIDE_DIR/skills/keep/file.txt"
C3="$(new_repo)"; cd "$C3"
ln -s "$OUTSIDE_DIR" "$C3/.agents"
rc=0; "$WORKKIT/bin/ccf-init" --dry-run owner/repo#foo >/dev/null 2>"$TMP/ccf-sym1.err" || rc=$?
assert_rc "$rc" 3 "祖先软链在 dry-run 被拦截"
rc=0; "$WORKKIT/bin/ccf-init" owner/repo#foo >/dev/null 2>"$TMP/ccf-sym2.err" || rc=$?
assert_rc "$rc" 3 "祖先软链在安装时被拦截"
assert_no_file "$OUTSIDE_DIR/skills/foo" "仓外目录未被写入 Skill"
assert_eq "$(cat "$OUTSIDE_DIR/skills/keep/file.txt")" "sentinel" "仓外哨兵完好"
printf '{"version":1,"targets":{".agents/skills":{"keep":{"source":"x","manifest":[]}}}}\n' >"$C3/.ccf-init.state.json"
rc=0; "$WORKKIT/bin/ccf-init" --remove >/dev/null 2>"$TMP/ccf-sym3.err" || rc=$?
assert_rc "$rc" 3 "祖先软链在卸载时被拦截"
assert_eq "$(cat "$OUTSIDE_DIR/skills/keep/file.txt")" "sentinel" "卸载拦截后仓外哨兵完好"

# C06：源树存在 ../guide.md，安装后越出 Skill 目录 -> 独立暂存校验拦截（dry-run 与安装均拦截）
printf 'parent guide\n' >"$FIX/skills/guide.md"
mkdir -p "$FIX/skills/escape-ref"
cat >"$FIX/skills/escape-ref/SKILL.md" <<'EOF'
---
name: escape-ref
description: escapes skill dir
---
See [guide](../guide.md).
EOF
git -C "$FIX" add .; git -C "$FIX" commit -qm "add escape-ref"
C4="$(new_repo)"; cd "$C4"
rc=0; "$WORKKIT/bin/ccf-init" --dry-run --from-dir "$FIX" local/fix#escape-ref >/dev/null 2>"$TMP/ccf-esc1.err" || rc=$?
assert_rc "$rc" 3 "越出 Skill 目录的 ../guide.md 在离线 dry-run 被拦截"
rc=0; "$WORKKIT/bin/ccf-init" --from-dir "$FIX" local/fix#escape-ref >/dev/null 2>"$TMP/ccf-esc2.err" || rc=$?
assert_rc "$rc" 3 "越出 Skill 目录的 ../guide.md 在安装时被拦截"
assert_no_file "$C4/.agents/skills/escape-ref" "越界引用 Skill 未落盘"

# C05：离线安装 + 同名跨来源确认
rc=0; "$WORKKIT/bin/ccf-init" --from-dir "$FIX" ownerA/repo#foo >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "离线 --from-dir 安装成功"
rc=0; "$WORKKIT/bin/ccf-init" --from-dir "$FIX" ownerB/repo#foo >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 3 "同名跨来源默认拒绝覆盖"
rc=0; "$WORKKIT/bin/ccf-init" --from-dir "$FIX" --allow-source-change ownerB/repo#foo >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "显式 --allow-source-change 允许跨来源更新"

# ===========================================================================
section "install.sh 纯预览与 PATH 选择"
IK="$TMP/instkit"; mkdir -p "$IK"
cp -a "$WORKKIT/README.md" "$WORKKIT/docs" "$WORKKIT/bin" "$WORKKIT/rules" "$WORKKIT/skills" "$WORKKIT/templates" "$WORKKIT/schemas" "$WORKKIT/models.env.example" "$WORKKIT/install.sh" "$WORKKIT/lib.sh" "$IK/"
sed -i 's/^AK_WORKER_BACKEND=.*/AK_WORKER_BACKEND="direct"/' "$IK/models.env.example"
rm -f "$HOME_DIR/.bashrc"
rc=0; AGENT_KIT="$IK" PATH="$BIN:/usr/bin:/bin" bash "$IK/install.sh" --dry-run --with-path >"$TMP/inst-dry.out" 2>&1 || rc=$?
assert_rc "$rc" 0 "install --dry-run 成功"
assert_no_file "$IK/state" "dry-run 不建目录树"
assert_no_file "$IK/models.env" "dry-run 不生成 models.env"
[ -e "$HOME_DIR/.bashrc" ] && bad "dry-run 写了 .bashrc" || ok "dry-run 不改 .bashrc"
cat >"$BIN/agy" <<'EOF'
#!/bin/sh
case "$1" in
  --help) echo "--disable-slash-commands" ;;
  models) printf 'gemini-4-neon-high\ngemini-4-neon-xhigh\n' ;;
esac
EOF
chmod +x "$BIN/agy"
printf '#!/bin/sh\nexit 0\n' >"$BIN/codex"; chmod +x "$BIN/codex"
rc=0; AGENT_KIT="$IK" PATH="$BIN:/usr/bin:/bin" bash "$IK/install.sh" --dry-run --with-path >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "dry-run 在假工具下通过"
rc=0; AGENT_KIT="$IK" PATH="$BIN:/usr/bin:/bin" bash "$IK/install.sh" >"$TMP/inst1.out" 2>&1 || rc=$?
assert_rc "$rc" 0 "install 真实运行通过"
assert_file "$IK/models.env" "生成 models.env"
[ -e "$HOME_DIR/.bashrc" ] && bad "默认不改 .bashrc" || ok "默认不改 .bashrc"
rc=0; AGENT_KIT="$IK" PATH="$BIN:/usr/bin:/bin" bash "$IK/install.sh" --with-path >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "install --with-path 成功"
assert_contains "$(cat "$HOME_DIR/.bashrc")" "$IK/bin" "PATH 使用实际安装根目录"
if [ -L "$HOME_DIR/.claude/skills/contract-handoff" ]; then ok "私有 Skill 软链建立"; else bad "私有 Skill 未链接"; fi
# 手写 Skill 目录冲突应保留且返回非零
rm -f "$HOME_DIR/.claude/skills/grill-local"; mkdir -p "$HOME_DIR/.claude/skills/grill-local"; printf 'hand\n' >"$HOME_DIR/.claude/skills/grill-local/SKILL.md"
rc=0; AGENT_KIT="$IK" PATH="$BIN:/usr/bin:/bin" bash "$IK/install.sh" >/dev/null 2>"$TMP/inst-conf.err" || rc=$?
assert_rc "$rc" 1 "手写 Skill 冲突返回非零"
assert_eq "$(cat "$HOME_DIR/.claude/skills/grill-local/SKILL.md")" "hand" "手写 Skill 未被覆盖"
# C08：~/.bashrc 不可写时 --with-path 返回非零
rm -rf "$HOME_DIR/.claude/skills/grill-local"
: >"$HOME_DIR/.bashrc"; chmod 444 "$HOME_DIR/.bashrc"
rc=0; AGENT_KIT="$IK" PATH="$BIN:/usr/bin:/bin" bash "$IK/install.sh" --with-path >/dev/null 2>"$TMP/inst-ro.err" || rc=$?
assert_rc "$rc" 1 "~/.bashrc 不可写时 --with-path 返回非零"
chmod 644 "$HOME_DIR/.bashrc"

# ===========================================================================
section "orca-status 只读与查询失败"
write_fake_orca_state '{"runs":{"runA":{"objective":"x"},"runB":{"objective":"y"}},"tasks":{"runA":{"t1":{"id":"t1","title":"T","status":"ready","deps":[],"spec":""}},"runB":{}},"workers":{"runA":[{"dispatchId":"d1","runId":"runA","taskId":"t1","state":"dispatched","liveness":"live","workspace":"/x","agent":"codex","model":"m","effort":"high"}],"runB":[]},"gates":[],"messages":[{"id":"m1","runId":"runA","type":"question","subject":"QA"},{"id":"m2","runId":"runB","type":"question","subject":"QB"}],"current":"runA","next":10,"sends":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-status" --json 2>"$TMP/st.err")"; rc=$?
assert_rc "$rc" 0 "orca-status 读取当前绑定 Run"
if printf '%s' "$out" | jq -e '.run=="runA" and .runSource=="当前绑定" and (.tasks|length)==1 and (.workers|length)==1' >/dev/null; then ok "JSON 结构与来源标记正确"; else bad "orca-status JSON 异常：$out"; fi
out="$("$WORKKIT/bin/orca-status" --mail --json 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "--mail --json 组合可用"
if printf '%s' "$out" | jq -e '.mail.ok==true and (.mail.messages|length)==1 and .mail.messages[0].id=="m1"' >/dev/null; then ok "mail peek 按 Run 隔离并返回未读消息"; else bad "mail peek 异常：$out"; fi
assert_eq "$(jq '.messages|length' "$FAKE_ORCA_STATE")" "2" "peek 不消费邮箱"
# fake-orca 非 peek 消费语义验证
"$BIN/orca" orchestration check --run runA --environment local --json >/dev/null 2>&1
assert_eq "$(jq '.messages|length' "$FAKE_ORCA_STATE")" "1" "非 peek 消费本 Run 邮件且保留其他 Run 邮件"
# 3.4：ok=true 但缺列表字段 / 字段类型错误绝不当成空列表
rc=0; FAKE_ORCA_MALFORMED_SUB=task-list "$WORKKIT/bin/orca-status" --json >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "ok=true 但缺 tasks 数组返回 2"
rc=0; FAKE_ORCA_BAD_TYPE_SUB=workers,worker-list "$WORKKIT/bin/orca-status" --json >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "ok=true 但 workers 非数组返回 2"
rc=0; FAKE_ORCA_FAIL_SUB=task-list "$WORKKIT/bin/orca-status" --json >/dev/null 2>"$TMP/stf.err" || rc=$?
assert_rc "$rc" 2 "查询失败返回 2 而不是空表"
# 当前绑定查询失败不回落缓存
run_dir="$WORKKIT/state/orca/runs"; mkdir -p "$run_dir"
key="$(printf '%s' "$(git -C "$R" rev-parse --absolute-git-dir)" | sha1sum | cut -c1-12)"
printf 'staleRun\n' >"$run_dir/$key.current"
rc=0; FAKE_ORCA_FAIL_SUB=run-current "$WORKKIT/bin/orca-status" --json >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "run-current 失败不回落本地缓存"
rc=0; "$WORKKIT/bin/orca-status" --all --mail >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 1 "--all 与 --mail 明确拒绝"
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R2="$(new_repo)"; cd "$R2"
rc=0; "$WORKKIT/bin/orca-status" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 3 "没有绑定 Run 返回 3"

# ===========================================================================
section "orca-worker 回执、Task 核对与重派"
write_fake_orca_state '{"runs":{"runA":{"objective":"x"}},"tasks":{"runA":{}},"workers":{"runA":[]},"current":"runA","next":20,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-worker" --raw "目标：后端修改
判定：pytest -q 全过" 2>"$TMP/ow.err")"; rc=$?
assert_rc "$rc" 0 "orca-worker --raw 直接派活"
if printf '%s' "$out" | jq -e '.ok==true and (.result.dispatchId|length>0)' >/dev/null; then ok "--raw 只输出 worker-start JSON"; else bad "--raw 输出异常：$out"; fi
latest_brief="$(ls -t "$WORKKIT/state/orca/"*.brief.md | head -1)"
assert_contains "$(cat "$latest_brief")" "角色：执行层 worker" "最终 spec 含角色说明"
# --new-run 显式新建 Run，不复用当前绑定
out="$("$WORKKIT/bin/orca-worker" --new-run --raw "目标：new run
判定：pytest -q 全过" 2>"$TMP/ow-new.err")"; rc=$?
assert_rc "$rc" 0 "--new-run 可运行"
if printf '%s' "$out" | jq -e '.ok==true and .result.runId!="runA"' >/dev/null 2>&1; then
  ok "--new-run 创建了新 Run"
else bad "--new-run 未新建 Run：$out"; fi

rc=0; "$WORKKIT/bin/orca-worker" "目标：缺判定" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 1 "缺少判定行拒绝派出"
# 3.4：回执缺 dispatchId 时不覆盖本地 Run 缓存；目标 Task 无效时不切换当前 Run 绑定
ow_key="$(printf '%s' "$(cd "$(git -C "$R" rev-parse --absolute-git-dir)" && pwd -P)" | sha1sum | cut -c1-12)"
printf 'runOrig\n' >"$WORKKIT/state/orca/runs/$ow_key.current"
rc=0; FAKE_ORCA_MISSING_DISPATCH=1 "$WORKKIT/bin/orca-worker" --raw "目标：a
判定：pytest -q 全过" >"$TMP/ow-miss.out" 2>"$TMP/ow-miss.err" || rc=$?
assert_rc "$rc" 2 "回执缺 dispatchId 失败"
assert_contains "$(cat "$TMP/ow-miss.err")" "dispatchId" "缺 ID 明确提示"
assert_eq "$(cat "$WORKKIT/state/orca/runs/$ow_key.current")" "runOrig" "缺 dispatchId 不覆盖本地 Run 缓存"

write_fake_orca_state '{"runs":{"runA":{"objective":"a"},"runB":{"objective":"b"}},"tasks":{"runA":{},"runB":{}},"workers":{"runA":[],"runB":[]},"current":"runA","next":20,"sends":[],"messages":[]}'
rc=0; "$WORKKIT/bin/orca-worker" --run runB --task nonexistent --raw "目标：x
判定：pytest -q 全过" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "跨 Run 无效 Task 预检失败返回 2"
assert_eq "$(jq -r '.current' "$FAKE_ORCA_STATE")" "runA" "预检失败不切换会话当前 Run 绑定"

# 上一个服务夹具留下了未对账的工作树预留，独立启动用新树。
cd "$(new_repo)"
rc=0; "$WORKKIT/bin/orca-worker" --current --no-brief --raw "目标：a
判定：pytest -q 全过" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "--no-brief 退出码为 0"
# run-current 失败不回落缓存
rc=0; FAKE_ORCA_FAIL_SUB=run-current "$WORKKIT/bin/orca-worker" --raw "目标：a
判定：pytest -q 全过" >/dev/null 2>"$TMP/ow-rc.err" || rc=$?
assert_rc "$rc" 2 "orca-worker 查询绑定失败不猜缓存"

# 缓存 Run 查询遇到未知错误不清理、不新建
CRF="$(new_repo)"
write_fake_orca_state '{"runs":{"runC":{"objective":"c"}},"tasks":{"runC":{}},"workers":{"runC":[]},"current":null,"next":100,"sends":[],"messages":[]}'
cd "$CRF"
mkdir -p "$WORKKIT/state/orca/runs"
crkey="$(printf '%s' "$(git -C "$CRF" rev-parse --absolute-git-dir)" | sha1sum | cut -c1-12)"
printf 'runC\n' >"$WORKKIT/state/orca/runs/$crkey.current"
rc=0; FAKE_ORCA_FAIL_SUB=run-show "$WORKKIT/bin/orca-worker" --raw "目标：a
判定：pytest -q 全过" >/dev/null 2>"$TMP/ow-cache.err" || rc=$?
assert_rc "$rc" 2 "缓存 Run 查询失败返回 2"
assert_eq "$(cat "$WORKKIT/state/orca/runs/$crkey.current")" "runC" "查询失败不清理本地 Run 记录"

# Task 核对与重派沿用原树
TF="$(mktemp -d "$TMP/plan.XXXXXX")"
printf '目标：任务\n判定：pytest -q 全过\n' >"$TF/t.md"
cat >"$TF/p.conf" <<'EOF'
[run]
objective = "t"
[task.one]
title = "一"
slot = "worker"
spec = "t.md"
deps = []
EOF
cat >"$FAKE_ORCA_STATE" <<EOF
{"runs":{"runA":{"objective":"x"}},"tasks":{"runA":{}},"workers":{"runA":[{"dispatchId":"dold","taskId":"told","state":"failed","liveness":"exited","workspace":"$R","agent":"codex","model":"m","effort":"high"}]},"current":"runA","next":30,"sends":[],"messages":[]}
EOF
out="$("$WORKKIT/bin/orca-fanout" --run runA --create-only --json "$TF/p.conf" 2>"$TMP/fc.err")"; rc=$?
assert_rc "$rc" 0 "fanout --create-only 建图"
tid="$(printf '%s' "$out" | jq -r '.tasks.one.taskId')"
spec_text="$(jq -r --arg tid "$tid" '.tasks.runA[$tid].spec' "$FAKE_ORCA_STATE")"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --run runA --raw "错误 spec" >/dev/null 2>"$TMP/ow-task.err" || rc=$?
assert_rc "$rc" 2 "已有 Task 摘要不一致拒绝"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --current --run runA --raw "$spec_text" >/dev/null 2>"$TMP/ow-task2.err" || rc=$?
assert_rc "$rc" 0 "已有 Task 摘要一致可启动"
# 重派：分开测同任务恢复、跨任务拒绝、活性缺失拒绝、旧进程存活拒绝（拒绝时确认未发 worker-start）
old_dispatch="$(jq -r '.workers.runA[-1].dispatchId' "$FAKE_ORCA_STATE")"
write_fake_orca_state "$(jq -c '.workers.runA[-1] |= (.state="failed" | .liveness="exited")' "$FAKE_ORCA_STATE")"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --retry-of "$old_dispatch" --run runA --raw "$spec_text" >"$TMP/ow-retry.out" 2>"$TMP/ow-retry.err" || rc=$?
assert_rc "$rc" 0 "同一任务已退出旧 Dispatch 重派成功"
if jq -e '.workers.runA[-1].workspace == "'"$CRF"'" and (.sends|length)>=1' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then
  ok "重派沿用原工作树并发送续跑说明"
else bad "重派工作树或续跑说明异常：$(jq -c '.workers.runA[-1], .sends[-1]' "$FAKE_ORCA_STATE")"; fi

# 跨任务拒绝（零 worker-start）
write_fake_orca_state "$(jq -c '.workers.runA += [{"dispatchId":"dother","runId":"runA","taskId":"t_other","state":"failed","liveness":"exited","workspace":"'$R'"}]' "$FAKE_ORCA_STATE")"
: >"$FAKE_ORCA_CALLS"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --retry-of dother --run runA --raw "$spec_text" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "跨任务旧 Dispatch 拒绝重派"
if grep -q '"worker-start"' "$FAKE_ORCA_CALLS"; then bad "跨任务拒绝时仍发出了 worker-start"; else ok "跨任务拒绝零启动请求"; fi

# 活性缺失拒绝（即使 state=failed，缺 liveness=exited 仍拒绝，零 worker-start）
write_fake_orca_state "$(jq -c --arg tid "$tid" '.workers.runA += [{"dispatchId":"dnolive","runId":"runA","taskId":$tid,"state":"failed","workspace":"'$R'"}]' "$FAKE_ORCA_STATE")"
: >"$FAKE_ORCA_CALLS"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --retry-of dnolive --run runA --raw "$spec_text" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "活性字段缺失拒绝重派"
if grep -q '"worker-start"' "$FAKE_ORCA_CALLS"; then bad "活性缺失拒绝时仍发出了 worker-start"; else ok "活性缺失拒绝零启动请求"; fi

# 旧进程仍在拒绝（零 worker-start）
write_fake_orca_state "$(jq -c --arg tid "$tid" '.workers.runA += [{"dispatchId":"dlive","runId":"runA","taskId":$tid,"state":"dispatched","liveness":"live","workspace":"'$R'"}]' "$FAKE_ORCA_STATE")"
: >"$FAKE_ORCA_CALLS"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --retry-of dlive --run runA --raw "$spec_text" >/dev/null 2>"$TMP/ow-retry2.err" || rc=$?
assert_eq "$rc" 2 "原 worker 仍活着拒绝重派"
if grep -q '"worker-start"' "$FAKE_ORCA_CALLS"; then bad "旧进程仍在时仍发出了 worker-start"; else ok "旧进程仍在拒绝零启动请求"; fi

# ===========================================================================
section "orca-fanout 校验、幂等与按空位推进"
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
PD="$(mktemp -d "$TMP/plan.XXXXXX")"
printf '目标：接口\n判定：pytest -q 全过\n' >"$PD/backend.md"
printf '目标：页面\n判定：npm run build 退出 0\n' >"$PD/frontend.md"
cat >"$PD/plan.conf" <<'EOF'
[run]
objective = "实现结算页"
[task.backend]
title = "接口"
slot = "hard"
spec = "backend.md"
deps = []
writes = ["api/"]
[task.frontend]
title = "UI"
slot = "frontend"
spec = "frontend.md"
deps = ["backend"]
writes = ["frontend/"]
EOF
before_state_files="$(find "$WORKKIT/state" -type f 2>/dev/null | wc -l)"
rm -f "$FAKE_ORCA_CALLS"
out="$("$WORKKIT/bin/orca-fanout" --dry-run --json "$PD/plan.conf" 2>"$TMP/fd.err")"; rc=$?
assert_rc "$rc" 0 "fanout --dry-run 成功"
if printf '%s' "$out" | jq -e '.dryRun==true and (.tasks|length)==2' >/dev/null; then ok "dry-run JSON 只含计划"; else bad "dry-run JSON 异常"; fi
assert_eq "$(find "$WORKKIT/state" -type f 2>/dev/null | wc -l)" "$before_state_files" "dry-run 零写入"
[ -s "$FAKE_ORCA_CALLS" ] && bad "dry-run 调用了 Orca" || ok "dry-run 不要求 Orca 调用"

# 非法计划集中校验
bad_plan() {
  local name="$1" body="$2"; local f="$PD/$name.conf"
  printf '%s\n' "$body" >"$f"
  local rc=0; "$WORKKIT/bin/orca-fanout" --dry-run --json "$f" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 1 ]; then ok "拒绝非法计划：$name"; else bad "未拒绝非法计划：$name（rc=$rc）"; fi
}
bad_plan unknown $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\ngroup="x"'
bad_plan badslot $'[task.a]\ntitle="a"\nslot="review"\nspec="backend.md"'
bad_plan baddep $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\ndeps=["nope"]'
bad_plan cycle $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\ndeps=["b"]\n[task.b]\ntitle="b"\nslot="worker"\nspec="frontend.md"\ndeps=["a"]'
bad_plan unclosed $'[task.a]\ntitle="a\nslot="worker"\nspec="backend.md"'
bad_plan dup $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\n[task.a]\ntitle="b"\nslot="worker"\nspec="frontend.md"'
bad_plan writes $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\nwrites=["x/"]\n[task.b]\ntitle="b"\nslot="worker"\nspec="frontend.md"\nwrites=["x/y"]'
bad_plan writes_dot $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\nwrites=["x/"]\n[task.b]\ntitle="b"\nslot="worker"\nspec="frontend.md"\nwrites=["./x/y"]'
bad_plan writes_omitted $'[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\n[task.b]\ntitle="b"\nslot="worker"\nspec="frontend.md"'
# 3.5：相同有效 spec 分别放在边界内外，核对越界报错原因与零副作用
cp "$PD/backend.md" "$TMP/outside-valid.md"
printf '[task.a]\ntitle="a"\nslot="worker"\nspec="backend.md"\nwrites=["api/"]\n' >"$PD/inside.conf"
printf '[task.a]\ntitle="a"\nslot="worker"\nspec="../%s"\nwrites=["api/"]\n' "$(basename "$TMP/outside-valid.md")" >"$PD/escape.conf"
rc=0; "$WORKKIT/bin/orca-fanout" --dry-run --json "$PD/inside.conf" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 0 "边界内同内容有效 spec 通过"
rm -f "$FAKE_ORCA_CALLS"
rc=0; "$WORKKIT/bin/orca-fanout" --dry-run --json "$PD/escape.conf" >/dev/null 2>"$TMP/esc.err" || rc=$?
assert_rc "$rc" 1 "边界外同内容有效 spec 被拒"
assert_contains "$(cat "$TMP/esc.err")" "越界" "越界 spec 报错原因明确"
[ -s "$FAKE_ORCA_CALLS" ] && bad "越界 spec 产生了 Orca 副作用" || ok "越界 spec 零副作用"

# 软链别名与越界写集拦截
SLR="$(new_repo)"; cd "$SLR"
mkdir -p api
ln -s api api_link
ln -s /tmp outside_link
cp "$PD/backend.md" "$SLR/a.md"; cp "$PD/frontend.md" "$SLR/b.md"
cat >"$SLR/alias.conf" <<'EOF'
[task.a]
title = "A"
slot = "worker"
spec = "a.md"
writes = ["api/"]
[task.b]
title = "B"
slot = "worker"
spec = "b.md"
writes = ["api_link/x.py"]
EOF
rc=0; "$WORKKIT/bin/orca-fanout" --dry-run "$SLR/alias.conf" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 1 "仓内软链别名写集冲突被拦截"
cat >"$SLR/extlink.conf" <<'EOF'
[task.a]
title = "A"
slot = "worker"
spec = "a.md"
writes = ["outside_link/x.py"]
EOF
rc=0; "$WORKKIT/bin/orca-fanout" --dry-run "$SLR/extlink.conf" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 1 "指向仓外软链写集被拦截"

# 可信检查注册表（给 orca-accept 产出真实绑定验收记录）
CHECKS_REG="$TMP/checks.json"
cat >"$CHECKS_REG" <<'EOF'
{
  "version": "1.0",
  "checks": {
    "pass-check": {"version": "1", "argv": ["python3", "-c", "print('ok')"], "expectExit": 0},
    "fail-check": {"version": "1", "argv": ["python3", "-c", "import sys; print('fail'); sys.exit(1)"], "expectExit": 0}
  }
}
EOF

# 建图 + 推进 + 幂等 + 真实 orca-accept 验收与产物验证
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>"$TMP/f1.err")"; rc=$?
assert_rc "$rc" 0 "fanout 首次建图并推进"
if printf '%s' "$out" | jq -e '.created==2 and .launched==1 and .dispatched[0].name=="backend"' >/dev/null; then
  ok "只派发就绪的 backend"
else bad "fanout 首次输出异常：$out"; fi
if jq -e --arg m "$want_hard_model" '.workers.run1[0] | .model==$m and .effort=="max" and .agent=="codex"' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then
  ok "hard 槽位正确转发升档"
else bad "hard 槽位未转发：$(jq -c '.workers.run1' "$FAKE_ORCA_STATE")"; fi
# B03：计划 writes 自动带入最终 spec
if jq -e '.tasks.run1[] | select(.title=="接口") | .spec | contains("api")' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then
  ok "计划 writes 自动写入 Task spec"
else bad "计划 writes 未带入 spec"; fi
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "重复执行 fanout"
if printf '%s' "$out" | jq -e '.created==0 and .reused==true and .launched==0' >/dev/null; then ok "同一计划摘要复用原图、不重复派发"; else bad "重复执行异常：$out"; fi
assert_eq "$(jq '.tasks.run1 | length' "$FAKE_ORCA_STATE")" "2" "Task 数量未重复增加"
# 上游完成但缺验收 -> 分类为 pendingVerification，下游保持等待
tid_be="$(jq -r '.workers.run1[0].taskId' "$FAKE_ORCA_STATE")"
did_be="$(jq -r '.workers.run1[0].dispatchId' "$FAKE_ORCA_STATE")"
jq --arg id "$tid_be" '.tasks.run1[$id].status="completed" | .workers.run1[0].state="succeeded" | .workers.run1[0].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "上游完成但缺验收可正常推进"
if printf '%s' "$out" | jq -e '.launched==0 and (.pendingVerification|map(.name)|index("backend"))!=null and (.waiting|map(.name)|index("frontend"))!=null' >/dev/null 2>&1; then
  ok "缺验收时上游入 pendingVerification、下游等待"
else bad "缺验收分类异常：$out"; fi

# 3.5 五类验收验证：错误 Dispatch / 过期篡改产物 / 裸布尔均拦截；真实 orca-accept + 只读快照放行
printf 'artifact v1\n' >"$R/pred.json"
"$WORKKIT/bin/orca-accept" --run run1 --task "$tid_be" --dispatch "d-wrong" --registry "$CHECKS_REG" --check-id pass-check --tree "$R" --artifact "$R/pred.json" >/dev/null 2>&1
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"
assert_eq "$(printf '%s' "$out" | jq -r '.launched')" "0" "错误 Dispatch 的验收记录被拒"

# 裸布尔拒绝
printf '{"passed":true}\n' >"$WORKKIT/state/orca/acceptance/$tid_be.json"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"
assert_eq "$(printf '%s' "$out" | jq -r '.launched')" "0" "无绑定裸布尔验收记录被拒"

# 真实 orca-accept 失败（exit 4）-> 拦截
rc=0; "$WORKKIT/bin/orca-accept" --run run1 --task "$tid_be" --dispatch "$did_be" --registry "$CHECKS_REG" --check-id fail-check --tree "$R" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 4 "orca-accept 检查失败返回 4 并写入失败记录"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"
assert_eq "$(printf '%s' "$out" | jq -r '.launched')" "0" "失败验收拦截下游"

# 真实 orca-accept 通过 + 产物篡改检测
"$WORKKIT/bin/orca-accept" --run run1 --task "$tid_be" --dispatch "$did_be" --registry "$CHECKS_REG" --check-id pass-check --tree "$R" --artifact "$R/pred.json" --snapshot-tree >/dev/null 2>&1; rc=$?
assert_rc "$rc" 0 "orca-accept 独立验收并生成只读快照通过"
printf 'tampered!\n' >"$R/pred.json"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"
assert_eq "$(printf '%s' "$out" | jq -r '.launched')" "0" "产物摘要漂移使验收失效并拦截下游"

# 重新验收通过且产物完好 -> 上游进 completed，放行下游 frontend（并写上游产物说明）
"$WORKKIT/bin/orca-accept" --run run1 --task "$tid_be" --dispatch "$did_be" --registry "$CHECKS_REG" --check-id pass-check --tree "$R" --artifact "$R/pred.json" --snapshot-tree >/dev/null 2>&1; rc=$?
assert_rc "$rc" 0 "重新独立验收通过"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "有效验收通过后再推进"
if printf '%s' "$out" | jq -e '.launched==1 and .dispatched[0].name=="frontend" and (.completed|map(.name)|index("backend"))!=null and (.dispatched[0].upstreamArtifacts|length)>=1' >/dev/null 2>&1; then
  ok "有效验收通过后上游进 completed、放行下游并带出已核验产物"
else bad "有效验收放行异常：$out"; fi
if jq -e '.workers.run1[-1] | .agent=="antigravity"' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then ok "frontend 槽位派给 Antigravity"; else bad "frontend agent 异常"; fi

# 报告类依赖（:reported）：负结果报告可放行 :reported 下游，同时阻拦 :accepted 下游
# 新的模拟服务会从 run1/t2 开始重新编号，给它独立的项目身份。
R="$(new_repo)"; cd "$R"
PR="$(mktemp -d "$TMP/plan-rep.XXXXXX")"
printf '目标：实验\n判定：pytest -q 全过\n' >"$PR/exp.md"
printf '目标：写负结果报告\n判定：pytest -q 全过\n' >"$PR/report.md"
printf '目标：扩大训练\n判定：pytest -q 全过\n' >"$PR/scale.md"
cat >"$PR/rep.conf" <<'EOF'
[run]
objective = "neg-result-test"
[task.exp]
title = "实验"
slot = "worker"
spec = "exp.md"
deps = []
writes = ["exp/"]
[task.neg_report]
title = "汇总负结果"
slot = "worker"
spec = "report.md"
deps = ["exp:reported"]
writes = ["docs/"]
[task.scale_up]
title = "扩大实验"
slot = "worker"
spec = "scale.md"
deps = ["exp:accepted"]
writes = ["train/"]
EOF
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
out="$("$WORKKIT/bin/orca-fanout" --json "$PR/rep.conf" 2>/dev/null)"
tid_exp="$(jq -r '.workers.run1[0].taskId' "$FAKE_ORCA_STATE")"
did_exp="$(jq -r '.workers.run1[0].dispatchId' "$FAKE_ORCA_STATE")"
jq --arg id "$tid_exp" '.tasks.run1[$id].status="completed" | .workers.run1[0].state="succeeded" | .workers.run1[0].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
printf '# Negative Result\nNo gain observed.\n' >"$PR/neg.md"
"$WORKKIT/bin/orca-accept" --kind reported --run run1 --task "$tid_exp" --dispatch "$did_exp" --registry "$CHECKS_REG" --check-id fail-check --report-file "$PR/neg.md" >/dev/null 2>&1; rc=$?
assert_rc "$rc" 0 "orca-accept --kind reported 记录有效负结果报告"
out="$("$WORKKIT/bin/orca-fanout" --json "$PR/rep.conf" 2>/dev/null)"; rc=$?
if printf '%s' "$out" | jq -e '.launched==1 and .dispatched[0].name=="neg_report" and (.waiting|map(.name)|index("scale_up"))!=null' >/dev/null 2>&1; then
  ok "负结果报告放行 :reported 下游，同时拦截 :accepted 下游"
else bad "报告类依赖语义异常：$out"; fi

# 上游未完成（pending）时下游保持等待
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "有依赖的计划首轮"
if printf '%s' "$out" | jq -e '(.waiting|map(.name))|index("frontend")' >/dev/null; then ok "上游未完成时下游等待"; else bad "下游没有保持等待：$out"; fi

# 并发上限与补派（声明互不冲突的 writes）
PC="$(mktemp -d "$TMP/plan.XXXXXX")"
for n in a b c d; do printf '目标：%s\n判定：pytest -q 全过\n' "$n" >"$PC/$n.md"; done
cat >"$PC/p.conf" <<'EOF'
[run]
objective = "parallel"
[task.a]
title = "A"
slot = "worker"
spec = "a.md"
deps = []
writes = ["a/"]
[task.b]
title = "B"
slot = "worker"
spec = "b.md"
deps = []
writes = ["b/"]
[task.c]
title = "C"
slot = "worker"
spec = "c.md"
deps = []
writes = ["c/"]
[task.d]
title = "D"
slot = "worker"
spec = "d.md"
deps = []
writes = ["d/"]
EOF
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "受限并发首轮推进"
if printf '%s' "$out" | jq -e '.launched==2 and (.pendingCapacity|length)==2' >/dev/null; then ok "并发上限 2：派出 2 个、留 2 个 pending"; else bad "并发上限行为异常：$out"; fi
out2="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
if printf '%s' "$out2" | jq -e '.launched==0 and (.pendingCapacity|length)==2' >/dev/null; then ok "活跃占满时不重复派发"; else bad "活跃占满时行为异常：$out2"; fi
# 3.4：worker 状态 failed 但缺 liveness 时仍算活跃，不超额补派
t_a="$(printf '%s' "$out" | jq -r '.dispatched[0].taskId')"
t_b="$(printf '%s' "$out" | jq -r '.dispatched[1].taskId')"
jq --arg a "$t_a" --arg b "$t_b" '.tasks.run1[$a].status="completed" | .tasks.run1[$b].status="completed" | .workers.run1[0].state="failed" | del(.workers.run1[0].liveness) | .workers.run1[1].state="succeeded" | .workers.run1[1].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
out_nl="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
assert_eq "$(printf '%s' "$out_nl" | jq -r '.launched')" "1" "缺 liveness 的 worker 仍计入活跃名额，只补派 1 个"
jq '.workers.run1[0].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
out="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
if printf '%s' "$out" | jq -e '.launched==1' >/dev/null; then ok "确认退出释放名额后补派最后一个"; else bad "补派异常：$out"; fi

# 3.4：跨计划共享同一 Run 并发上限（两个计划并发跑，上限 1 -> 总共只派出 1 个）
PX="$(mktemp -d "$TMP/xplan.XXXXXX")"
printf '目标：p1\n判定：pytest -q 全过\n' >"$PX/p1.md"
printf '目标：p2\n判定：pytest -q 全过\n' >"$PX/p2.md"
printf '[run]\nobjective="x1"\n[task.t1]\ntitle="T1"\nslot="worker"\nspec="p1.md"\nwrites=["x1/"]\n' >"$PX/p1.conf"
printf '[run]\nobjective="x2"\n[task.t2]\ntitle="T2"\nslot="worker"\nspec="p2.md"\nwrites=["x2/"]\n' >"$PX/p2.conf"
write_fake_orca_state '{"runs":{"runShare":{"objective":"shared"}},"tasks":{"runShare":{}},"workers":{"runShare":[]},"current":"runShare","next":1,"sends":[],"messages":[]}'
FAKE_ORCA_START_DELAY=0.4 "$WORKKIT/bin/orca-fanout" --run runShare --max-concurrent 1 --json "$PX/p1.conf" >"$TMP/px1.json" 2>/dev/null &
pid_px1=$!
FAKE_ORCA_START_DELAY=0.4 "$WORKKIT/bin/orca-fanout" --run runShare --max-concurrent 1 --json "$PX/p2.conf" >"$TMP/px2.json" 2>/dev/null &
pid_px2=$!
wait "$pid_px1"; wait "$pid_px2"
total_shared="$(jq '.workers.runShare | length' "$FAKE_ORCA_STATE")"
assert_eq "$total_shared" "1" "跨计划共享同一 Run 且上限 1 时总派出恰好 1 个"

# 3.4：Task 创建成功但丢回执 -> 首次退出 2，重试对账认领不重复建 Task
PL="$(mktemp -d "$TMP/plan-lost.XXXXXX")"
printf '目标：丢回执测试\n判定：pytest -q 全过\n' >"$PL/one.md"
printf '[run]\nobjective="lost-receipt"\n[task.one]\ntitle="唯一任务"\nslot="worker"\nspec="one.md"\nwrites=["api/"]\n' >"$PL/lost.conf"
write_fake_orca_state '{"runs":{"runL":{"objective":"lost"}},"tasks":{"runL":{}},"workers":{"runL":[]},"current":"runL","next":1,"sends":[],"messages":[]}'
rc=0; FAKE_ORCA_DROP_RECEIPT_SUB=task-create "$WORKKIT/bin/orca-fanout" --run runL --create-only --json "$PL/lost.conf" >/dev/null 2>"$TMP/lost.err" || rc=$?
assert_rc "$rc" 2 "task-create 丢回执返回 2"
assert_eq "$(jq '.tasks.runL | length' "$FAKE_ORCA_STATE")" "1" "远端确已建 1 个 Task"
out="$("$WORKKIT/bin/orca-fanout" --run runL --create-only --json "$PL/lost.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "重试自动对账认领已建 Task"
assert_eq "$(jq '.tasks.runL | length' "$FAKE_ORCA_STATE")" "1" "对账认领后远端仍只有 1 个 Task（不重复建图）"

# 3.4：ok=true 但缺 workers 列表字段 -> 返回 2，不按 0 活跃放行
rc=0; FAKE_ORCA_MALFORMED_SUB=worker-list "$WORKKIT/bin/orca-fanout" --run runL --json "$PL/lost.conf" >/dev/null 2>&1 || rc=$?
assert_rc "$rc" 2 "worker-list 缺列表字段返回 2 不当成零活跃"

# Run 查询遇到未知错误：不清理原图、不重复建图
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
"$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" >/dev/null 2>&1
n_tasks_before="$(jq '[.tasks[]|length]|add' "$FAKE_ORCA_STATE")"
rc=0; FAKE_ORCA_FAIL_SUB=run-show "$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" >/dev/null 2>"$TMP/funk.err" || rc=$?
assert_rc "$rc" 2 "fanout 查询 Run 失败返回 2"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "Run 查询恢复后可复用原图"
if printf '%s' "$out" | jq -e '.reused==true and .created==0' >/dev/null 2>&1; then ok "未知错误未清掉原图"; else bad "未知错误导致重建：$out"; fi
assert_eq "$(jq '[.tasks[]|length]|add' "$FAKE_ORCA_STATE")" "$n_tasks_before" "未知错误未重复建 Task"

# 启动失败 -> 待对账，不自动重派
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
rc=0; FAKE_ORCA_FAIL_START=1 "$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" >"$TMP/ffail.json" 2>"$TMP/ffail.err" || rc=$?
assert_rc "$rc" 3 "worker-start 失败返回 3"
if jq -e '.failed|length==1' "$TMP/ffail.json" >/dev/null 2>&1; then ok "启动失败记入 failed"; else bad "启动失败输出异常"; fi
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "失败后再次推进不崩溃"
if printf '%s' "$out" | jq -e '.launched==0 and (.waiting[]|select(.name=="backend")|.reason|contains("不确定"))' >/dev/null 2>&1; then
  ok "启动回执不明的节点不自动重派"
else bad "启动回执不明仍被重派或未标记：$out"; fi

# ===========================================================================
printf '\n通过 %s 项，失败 %s 项。\n' "$pass" "$failed"
[ "$failed" -eq 0 ] || exit 1
exit 0
