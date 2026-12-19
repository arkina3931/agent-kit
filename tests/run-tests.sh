#!/usr/bin/env bash
# 离线回归测试：假 orca / codex / agy，不接真实模型、不启动训练、不写真实 HOME。
# 用法：bash tests/run-tests.sh

set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/agent-kit-tests.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# 用仓库副本做被测 kit，避免测试日志写进仓库 state/
WORKKIT="$TMP/kit"
mkdir -p "$WORKKIT"
cp -a "$SRC/." "$WORKKIT/"
rm -rf "$WORKKIT/.git" "$WORKKIT/state" "$WORKKIT/orca.yaml"
chmod +x "$WORKKIT/bin/"* "$WORKKIT/install.sh" "$WORKKIT/tests/fake-orca" 2>/dev/null || true

HOME_DIR="$TMP/home"
mkdir -p "$HOME_DIR/.gemini/antigravity-cli/cache" "$HOME_DIR/.config/antigravity" \
         "$HOME_DIR/.cache/antigravity/bin" "$TMP/bin"
BIN="$TMP/bin"
cp "$WORKKIT/tests/fake-orca" "$BIN/orca"
chmod +x "$BIN/orca"
export HOME="$HOME_DIR"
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
for vague in "看起来可以" "跑一下" "TODO"; do
  if AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_has_verdict "判定：$1"' _ "$vague"; then
    bad "判定不该接受空话：$vague"
  else ok "判定拒绝空话：$vague"; fi
done
if AGENT_KIT="$WORKKIT" bash -c '. "$AGENT_KIT/lib.sh"; ak_has_verdict "判定：pytest -q 全过，且 bench.py 的 p95 低于 20ms"'; then
  ok "判定接受可执行命令+阈值"
else bad "判定误拒可执行命令"; fi
if [ "$(AGENT_KIT="$WORKKIT" "$WORKKIT/bin/slot" hard --model)" = "gpt-6.2-astra" ]; then ok "slot hard --model"; else bad "slot hard --model"; fi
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

# 正确修复：第二轮 previous fixed + 空 findings 通过
F="$(new_repo)"; cd "$F"; printf 'f=1\n' >>a.py
rm -rf "$TMP/fcseq"; mkdir -p "$TMP/fcseq"
cp "$TMP/r1.json" /dev/null 2>/dev/null || true
cat >"$TMP/fcseq/1.payload" <<'EOF'
{"verdict":"block","round":1,"scope":"x","blockers":1,"nits":0,"findings":[{"severity":"BLOCKER","title":"bad","where":"a.py:1","trigger":"t","impact":"i","fix":"f","runnable":false}],"previous":[]}
EOF
cat >"$TMP/fcseq/2.payload" <<'EOF'
{"verdict":"pass","round":2,"scope":"x","blockers":0,"nits":0,"findings":[],"previous":[{"ref":"P1","status":"fixed","evidence":"a.py:2 added guard"}]}
EOF
rm -f "$FAKE_CODEX_COUNT"
FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --json >/dev/null 2>&1 || true
out="$(FAKE_CODEX_SEQ_DIR="$TMP/fcseq" "$WORKKIT/bin/codex-review" --json 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "复审证明修复后通过"
if printf '%s' "$out" | jq -e '.verdict=="pass" and .round==2 and (.["previous"][0].status=="fixed")' >/dev/null; then ok "复审输出记录 previous"; else bad "复审输出异常：$out"; fi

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
assert_contains "$(cat CLAUDE.md)" "my rule" "卸载保留手写内容"
assert_no_file "$P/.worktreeinclude" "卸载删除本脚本创建的 .worktreeinclude"

# 已有 .worktreeinclude 保留用户行
Q="$(new_repo)"; cd "$Q"
printf 'custom.txt\n' >.worktreeinclude; chmod 644 .worktreeinclude
"$WORKKIT/bin/project-init" . >/dev/null 2>&1
assert_eq "$(head -1 .worktreeinclude)" "custom.txt" "已有 .worktreeinclude 首行保留"
assert_eq "$(wc -l <.worktreeinclude | tr -d ' ')" "4" "追加三行规则文件"
assert_eq "$(stat -c '%a' .worktreeinclude)" "644" ".worktreeinclude 权限保持不变"
"$WORKKIT/bin/project-init" --remove . >/dev/null 2>&1
assert_eq "$(cat .worktreeinclude)" "custom.txt" "卸载只删本脚本记录的行"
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

# ===========================================================================
section "install.sh 纯预览与 PATH 选择"
IK="$TMP/instkit"; mkdir -p "$IK"
cp -a "$WORKKIT/bin" "$WORKKIT/rules" "$WORKKIT/skills" "$WORKKIT/templates" "$WORKKIT/schemas" "$WORKKIT/models.env.example" "$WORKKIT/install.sh" "$WORKKIT/lib.sh" "$IK/"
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

# ===========================================================================
section "orca-status 只读与查询失败"
write_fake_orca_state '{"runs":{"runA":{"objective":"x"}},"tasks":{"runA":{"t1":{"id":"t1","title":"T","status":"ready","deps":[],"spec":""}}},"workers":{"runA":[{"dispatchId":"d1","taskId":"t1","state":"dispatched","liveness":"live","workspace":"/x","agent":"codex","model":"m","effort":"high"}]},"gates":[],"messages":[{"id":"m1","type":"question","subject":"Q"}],"current":"runA","next":10,"sends":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-status" --json 2>"$TMP/st.err")"; rc=$?
assert_rc "$rc" 0 "orca-status 读取当前绑定 Run"
if printf '%s' "$out" | jq -e '.run=="runA" and .runSource=="当前绑定" and (.tasks|length)==1 and (.workers|length)==1' >/dev/null; then ok "JSON 结构与来源标记正确"; else bad "orca-status JSON 异常：$out"; fi
out="$("$WORKKIT/bin/orca-status" --mail --json 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "--mail --json 组合可用"
if printf '%s' "$out" | jq -e '.mail.ok==true and (.mail.messages|length)==1' >/dev/null; then ok "mail peek 返回未读消息"; else bad "mail peek 异常"; fi
assert_eq "$(jq '.messages|length' "$FAKE_ORCA_STATE")" "1" "peek 不消费邮箱"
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
rc=0; FAKE_ORCA_MISSING_DISPATCH=1 "$WORKKIT/bin/orca-worker" --raw "目标：a
判定：pytest -q 全过" >"$TMP/ow-miss.out" 2>"$TMP/ow-miss.err" || rc=$?
assert_rc "$rc" 2 "回执缺 dispatchId 失败"
assert_contains "$(cat "$TMP/ow-miss.err")" "dispatchId" "缺 ID 明确提示"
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
spec_text="$(bash -c '. "$AGENT_KIT/lib.sh"; ak_worker_spec "$(cat "$1")" worker' _ "$TF/t.md")"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --run runA --raw "错误 spec" >/dev/null 2>"$TMP/ow-task.err" || rc=$?
assert_rc "$rc" 2 "已有 Task 摘要不一致拒绝"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --run runA --raw "$spec_text" >/dev/null 2>"$TMP/ow-task2.err" || rc=$?
assert_rc "$rc" 0 "已有 Task 摘要一致可启动"
# 重派：旧 worker 已退出，自动沿用原工作树
write_fake_orca_state "$(jq -c 'del(.workers.runA[0]) | .workers.runA += [{"dispatchId":"dold","taskId":"told","state":"failed","liveness":"exited","workspace":"'$R'","agent":"codex","model":"m","effort":"high"}]' "$FAKE_ORCA_STATE")"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --retry-of dold --run runA --raw "$spec_text" >"$TMP/ow-retry.out" 2>"$TMP/ow-retry.err" || rc=$?
assert_rc "$rc" 0 "重派成功"
if jq -e '.workers.runA[-1].workspace == "'"$R"'" and (.sends|length)>=1' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then
  ok "重派沿用原工作树并发送续跑说明"
else bad "重派工作树或续跑说明异常：$(jq -c '.workers.runA[-1], .sends[-1]' "$FAKE_ORCA_STATE")"; fi
write_fake_orca_state "$(jq -c '.workers.runA += [{"dispatchId":"dlive","taskId":"told","state":"dispatched","liveness":"live","workspace":"'$R'"}]' "$FAKE_ORCA_STATE")"
rc=0; "$WORKKIT/bin/orca-worker" --task "$tid" --retry-of dlive --run runA --raw "$spec_text" >/dev/null 2>"$TMP/ow-retry2.err" || rc=$?
assert_eq "$rc" 2 "原 worker 仍活着拒绝重派"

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
printf 'x\n' >"$TMP/outside.md"
printf '[task.a]\ntitle="a"\nslot="worker"\nspec="../%s"\n' "$(basename "$TMP/outside.md")" >"$PD/escape.conf"
rc=0; "$WORKKIT/bin/orca-fanout" --dry-run --json "$PD/escape.conf" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 1 ]; then ok "拒绝越界 spec"; else bad "越界 spec 未拒绝（rc=$rc）"; fi

# 建图 + 推进 + 幂等
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>"$TMP/f1.err")"; rc=$?
assert_rc "$rc" 0 "fanout 首次建图并推进"
if printf '%s' "$out" | jq -e '.created==2 and .launched==1 and .dispatched[0].name=="backend"' >/dev/null; then
  ok "只派发就绪的 backend"
else bad "fanout 首次输出异常：$out"; fi
if jq -e '.workers.run1[0] | .model=="gpt-6.2-astra" and .effort=="max" and .agent=="codex"' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then
  ok "hard 槽位正确转发升档"
else bad "hard 槽位未转发：$(jq -c '.workers.run1' "$FAKE_ORCA_STATE")"; fi
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "重复执行 fanout"
if printf '%s' "$out" | jq -e '.created==0 and .reused==true and .launched==0' >/dev/null; then ok "同一计划摘要复用原图、不重复派发"; else bad "重复执行异常：$out"; fi
assert_eq "$(jq '.tasks.run1 | length' "$FAKE_ORCA_STATE")" "2" "Task 数量未重复增加"
# 上游完成 -> 下游就绪
tid_be="$(jq -r '.workers.run1[0].taskId' "$FAKE_ORCA_STATE")"
jq --arg id "$tid_be" '.tasks.run1[$id].status="completed" | .workers.run1[0].state="succeeded" | .workers.run1[0].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "上游完成后再推进"
if printf '%s' "$out" | jq -e '.launched==1 and .dispatched[0].name=="frontend"' >/dev/null; then ok "上游完成后才派发下游"; else bad "下游派发异常：$out"; fi
if jq -e '.workers.run1[-1] | .agent=="antigravity"' "$FAKE_ORCA_STATE" >/dev/null 2>&1; then ok "frontend 槽位派给 Antigravity"; else bad "frontend agent 异常"; fi

# 上游未完成（pending）时下游保持等待
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "有依赖的计划首轮"
if printf '%s' "$out" | jq -e '(.waiting|map(.name))|index("frontend")' >/dev/null; then ok "上游未完成时下游等待"; else bad "下游没有保持等待：$out"; fi

# 并发上限与补派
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
[task.b]
title = "B"
slot = "worker"
spec = "b.md"
deps = []
[task.c]
title = "C"
slot = "worker"
spec = "c.md"
deps = []
[task.d]
title = "D"
slot = "worker"
spec = "d.md"
deps = []
EOF
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
assert_rc "$rc" 0 "受限并发首轮推进"
if printf '%s' "$out" | jq -e '.launched==2 and (.pendingCapacity|length)==2' >/dev/null; then ok "并发上限 2：派出 2 个、留 2 个 pending"; else bad "并发上限行为异常：$out"; fi
out2="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
if printf '%s' "$out2" | jq -e '.launched==0 and (.pendingCapacity|length)==2' >/dev/null; then ok "活跃占满时不重复派发"; else bad "活跃占满时行为异常：$out2"; fi
t_a="$(printf '%s' "$out" | jq -r '.dispatched[0].taskId')"
t_b="$(printf '%s' "$out" | jq -r '.dispatched[1].taskId')"
jq --arg a "$t_a" --arg b "$t_b" '.tasks.run1[$a].status="completed" | .tasks.run1[$b].status="completed" | .workers.run1[0].state="succeeded" | .workers.run1[0].liveness="exited" | .workers.run1[1].state="succeeded" | .workers.run1[1].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
out="$("$WORKKIT/bin/orca-fanout" --json --max-concurrent 2 "$PC/p.conf" 2>/dev/null)"; rc=$?
if printf '%s' "$out" | jq -e '.launched==2' >/dev/null; then ok "空出名额后补派剩余两个"; else bad "补派异常：$out"; fi

# 本地验收未通过时下游保持等待；通过后才放行
write_fake_orca_state '{"runs":{},"tasks":{},"workers":{},"current":null,"next":1,"sends":[],"messages":[]}'
R="$(new_repo)"; cd "$R"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"; rc=$?
tid_be="$(jq -r '.workers.run1[0].taskId' "$FAKE_ORCA_STATE")"
jq --arg id "$tid_be" '.tasks.run1[$id].status="completed" | .workers.run1[0].state="succeeded" | .workers.run1[0].liveness="exited"' "$FAKE_ORCA_STATE" >"$FAKE_ORCA_STATE.tmp" && mv "$FAKE_ORCA_STATE.tmp" "$FAKE_ORCA_STATE"
mkdir -p "$WORKKIT/state/orca/acceptance"
printf '{"passed":false}\n' >"$WORKKIT/state/orca/acceptance/$tid_be.json"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"
if printf '%s' "$out" | jq -e '.launched==0 and (.waiting[]|select(.name=="frontend")|.reason|contains("验收"))' >/dev/null 2>&1; then
  ok "本地验收未通过时下游保持等待"
else bad "验收未通过仍派发下游：$out"; fi
printf '{"passed":true}\n' >"$WORKKIT/state/orca/acceptance/$tid_be.json"
out="$("$WORKKIT/bin/orca-fanout" --json "$PD/plan.conf" 2>/dev/null)"
if printf '%s' "$out" | jq -e '.launched==1 and .dispatched[0].name=="frontend"' >/dev/null 2>&1; then
  ok "本地验收通过后放行下游"
else bad "验收通过后未放行：$out"; fi
rm -f "$WORKKIT/state/orca/acceptance/$tid_be.json"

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
