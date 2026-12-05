#!/usr/bin/env bash
# install.sh — 把 agent-kit 接进本机。幂等，重复运行安全。
#
# 做四件事：
#   1. 建目录树，给 bin/ 里的脚本加执行位
#   2. 清理旧的全局规则软链，校验三份规则模板在位
#   2b. 私有 Skill 软链到各 CLI
#   3. 把 ~/.agent-kit/bin 加进 ~/.bashrc 的 PATH
#   4. 跑一次 probe
#
# 不改任何已有文件的内容；规则不再写全局，改由 project-init 按仓库注入；
# 软链已存在且指向正确就跳过；PATH 行已存在就不重复加。
#
# 用法：bash ~/.agent-kit/install.sh [--dry-run]

set -uo pipefail

KIT="${AGENT_KIT:-$HOME/.agent-kit}"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

say() { printf '%s\n' "$*"; }
act() { if [ "$DRY" -eq 1 ]; then say "  [dry] $*"; else "$@"; fi; }

[ -d "$KIT" ] || { say "找不到 $KIT"; exit 1; }

say "== 1. 目录与权限 =="
mkdir -p "$KIT"/{bin,rules,skills,state,templates,schemas,state/agy,state/codex,state/orca,state/orca/runs}
chmod +x "$KIT"/bin/* 2>/dev/null
say "  ok 目录就绪，脚本已加执行位"

say ""
say "== 1b. 模型配置 =="
if [ -f "$KIT/models.env" ]; then
  say "  ok models.env 已存在，保留不动（那是你调过的唯一真相来源）"
elif [ -f "$KIT/models.env.example" ]; then
  act cp "$KIT/models.env.example" "$KIT/models.env"
  say "  ok 从模板生成了 models.env —— 里面是出厂型号，按你的额度改这几行就够"
else
  say "  !! 没有 models.env 也没有模板，脚本会拒绝启动"
fi

say ""
say "== 2. 全局规则隔离校验（清理旧软链） =="
# 规则改成仓库级注入后，全局软链会让 Orca 里没绑定目录的 Bot 也背上工程规范。
# 这里只移除指向本套件 rules/ 的软链，手写的全局配置不动。
clean_global_link() {
  local dst="$1"
  if [ -L "$dst" ]; then
    case "$(readlink -f "$dst")" in
      "$(readlink -f "$KIT/rules")/"*)
        act rm -f "$dst"
        say "  ok 已移除旧全局软链 $dst（现由 project-init 按仓库注入）"
        return ;;
    esac
  fi
  say "  ok $dst 未绑定 agent-kit 全局规则"
}
clean_global_link "$HOME/.claude/CLAUDE.md"
clean_global_link "${CODEX_HOME:-$HOME/.codex}/AGENTS.md"
clean_global_link "$HOME/.gemini/GEMINI.md"

for r in CLAUDE.md CODEX.md GEMINI.md; do
  if [ -f "$KIT/rules/$r" ]; then
    say "  ok 规则模板就绪 $KIT/rules/$r"
  else
    say "  !! 缺少 $KIT/rules/$r，project-init 会拒绝运行"
  fi
done

say ""
say "== 2b. 私有 Skill 软链 =="
# Skill 仍走全局软链：它们的元信息只占一行，且与仓库无关。
link_into() {
  local src="$1" dst="$2"
  [ "$DRY" -eq 1 ] || mkdir -p "$(dirname "$dst")"
  if [ -L "$dst" ]; then
    if [ "$(readlink -f "$dst")" = "$(readlink -f "$src")" ]; then
      say "  ok 已链接 $dst"
      return
    fi
    say "  !! $dst 指向别处（$(readlink "$dst")），不动它。要接管就手动删掉这个软链再跑一次"
    return
  fi
  if [ -e "$dst" ]; then
    say "  !! $dst 是真实文件，不动它。确认后可以：mv $dst $dst.bak && 重跑本脚本"
    return
  fi
  act ln -s "$src" "$dst"
  say "  ok $dst → $src"
}
# contract-handoff：前后端并行前冻结接口契约的模板。三端各一份，同一份源文件。
link_into "$KIT/skills/contract-handoff" "$HOME/.claude/skills/contract-handoff"
link_into "$KIT/skills/contract-handoff" "$HOME/.gemini/config/skills/contract-handoff"
link_into "$KIT/skills/contract-handoff" "${CODEX_HOME:-$HOME/.codex}/skills/contract-handoff"

# grill-local：动工前逐轮拷问需求，收尾产出交给 contract-handoff 的决策清单。
# 只装主控 —— 它要跟用户来回对话，而 worker 的规矩是 ask 完就结束本轮，装过去会打架。
# 带 disable-model-invocation，只能人手动触发，不常驻自动触发。
link_into "$KIT/skills/grill-local" "$HOME/.claude/skills/grill-local"

say ""
say "== 3. PATH =="
line='export PATH="$HOME/.agent-kit/bin:$PATH"'
if grep -qF 'agent-kit/bin' "$HOME/.bashrc" 2>/dev/null; then
  say "  ok ~/.bashrc 已有 PATH 行"
else
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] 追加 PATH 行到 ~/.bashrc"
  else
    printf '\n# agent-kit 三模型派活脚本\n%s\n' "$line" >>"$HOME/.bashrc"
    say "  ok 已追加到 ~/.bashrc（新终端生效，当前终端执行 source ~/.bashrc）"
  fi
fi

say ""
say "== 4. 探测 =="
if [ "$DRY" -eq 1 ]; then
  say "  [dry] 跳过 probe"
else
  PATH="$KIT/bin:$PATH" "$KIT/bin/probe" || say "  probe 有失败项，看上面输出"
fi

say ""
say "完成。下一步："
say "  agy-ask --copy <你的项目> \"<这页给谁用+要做什么+现在的文案>\""
say "  worktree-new <仓库> feat-x   然后 codex-worker <路径> \"<任务>\""
say "  codex-review --base main"
