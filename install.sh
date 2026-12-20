#!/usr/bin/env bash
# install.sh — 把 agent-kit 接进本机。幂等，重复运行安全。
#
# 做这些事（按项选择，不隐式改全局环境）：
#   1. 建目录树，给 bin/ 里的脚本加执行位
#   1b. models.env 缺失时从模板生成
#   2. 清理旧的全局规则软链，校验三份规则模板在位
#   2b. 私有 Skill 软链到各 CLI（保留手写目录，冲突不覆盖）
#   3. 只有在显式 --with-path 时才往 ~/.bashrc 追加 PATH 行
#   4. 真实安装时跑一次 probe；probe 失败返回非零
#
# --dry-run 是纯预览：不建目录、不 chmod、不写软链、不改 ~/.bashrc、不跑 probe。
#
# 用法：bash install.sh [--dry-run] [--with-path]

set -uo pipefail

KIT="${AGENT_KIT:-$HOME/.agent-kit}"
DRY=0
WITH_PATH=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    --with-path) WITH_PATH=1 ;;
    -h|--help) sed -n '2,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) printf 'install.sh: 未知参数 %s（--dry-run / --with-path）\n' "$arg" >&2; exit 1 ;;
  esac
done

say() { printf '%s\n' "$*"; }
act() { if [ "$DRY" -eq 1 ]; then say "  [dry] $*"; else "$@"; fi; }
bad=0

[ -d "$KIT" ] || { say "找不到 $KIT"; exit 1; }

say "== 1. 目录与权限 =="
if [ "$DRY" -eq 1 ]; then
  say "  [dry] 会创建目录树：$KIT/{bin,rules,skills,state,templates,schemas,state/agy,state/codex,state/orca,state/orca/runs}"
  say "  [dry] 会给 $KIT/bin/* 加执行位"
else
  mkdir -p "$KIT"/{bin,rules,skills,state,templates,schemas,state/agy,state/codex,state/orca,state/orca/runs} || { say "  !! 建目录失败"; exit 1; }
  chmod +x "$KIT"/bin/* 2>/dev/null
  say "  ok 目录就绪，脚本已加执行位"
fi

say ""
say "== 1b. 模型配置 =="
if [ -f "$KIT/models.env" ]; then
  say "  ok models.env 已存在，保留不动（那是你调过的唯一真相来源）"
elif [ -f "$KIT/models.env.example" ]; then
  act cp "$KIT/models.env.example" "$KIT/models.env"
  say "  ok 从模板生成了 models.env —— 里面是出厂型号，按你的额度改这几行就够"
else
  say "  !! 没有 models.env 也没有模板，脚本会拒绝启动"
  bad=$((bad + 1))
fi

say ""
say "== 2. 全局规则隔离校验（清理旧软链） =="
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
  return 0
}
clean_global_link "$HOME/.claude/CLAUDE.md"
clean_global_link "${CODEX_HOME:-$HOME/.codex}/AGENTS.md"
clean_global_link "$HOME/.gemini/GEMINI.md"

for r in CLAUDE.md CODEX.md GEMINI.md; do
  if [ -f "$KIT/rules/$r" ]; then
    say "  ok 规则模板就绪 $KIT/rules/$r"
  else
    say "  !! 缺少 $KIT/rules/$r，project-init 会拒绝运行"
    bad=$((bad + 1))
  fi
done

say ""
say "== 2b. 私有 Skill 软链 =="
SKILL_LINKS=(
  "$KIT/skills/contract-handoff|$HOME/.claude/skills/contract-handoff"
  "$KIT/skills/contract-handoff|$HOME/.gemini/config/skills/contract-handoff"
  "$KIT/skills/contract-handoff|${CODEX_HOME:-$HOME/.codex}/skills/contract-handoff"
  "$KIT/skills/grill-local|$HOME/.claude/skills/grill-local"
)

say "  现存链接清单："
for pair in "${SKILL_LINKS[@]}"; do
  src="${pair%%|*}"; dst="${pair#*|}"
  if [ -L "$dst" ]; then
    say "    symlink $dst -> $(readlink "$dst")"
  elif [ -e "$dst" ]; then
    say "    file    $dst（手写/真实文件，保留）"
  else
    say "    不存在  $dst"
  fi
done

link_into() {
  local src="$1" dst="$2"
  if [ -L "$dst" ]; then
    if [ "$(readlink -f "$dst")" = "$(readlink -f "$src")" ]; then
      say "  ok 已链接 $dst"
      return 0
    fi
    say "  !! $dst 指向别处（$(readlink "$dst")），不动它。要接管就手动删掉这个软链再跑一次"
    bad=$((bad + 1))
    return 0
  fi
  if [ -e "$dst" ]; then
    say "  !! $dst 是真实文件，不动它。确认后可以：mv $dst $dst.bak && 重跑本脚本"
    bad=$((bad + 1))
    return 0
  fi
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] ln -s $src $dst"
  else
    mkdir -p "$(dirname "$dst")" || { say "  !! 建不了目录 $(dirname "$dst")"; bad=$((bad + 1)); return 0; }
    ln -s "$src" "$dst" && say "  ok $dst → $src" || { say "  !! 建立软链失败：$dst"; bad=$((bad + 1)); }
  fi
  return 0
}
for pair in "${SKILL_LINKS[@]}"; do
  link_into "${pair%%|*}" "${pair#*|}"
done

say ""
say "== 3. PATH =="
line="export PATH=\"$KIT/bin:\$PATH\""
if grep -qF "$KIT/bin" "$HOME/.bashrc" 2>/dev/null; then
  say "  ok ~/.bashrc 已有 $KIT/bin 的 PATH 行"
elif [ "$WITH_PATH" -ne 1 ]; then
  say "  skip 未加 --with-path：不改 ~/.bashrc。需要时自行添加："
  say "         $line"
else
  if [ "$DRY" -eq 1 ]; then
    say "  [dry] 追加 PATH 行到 ~/.bashrc：$line"
  else
    if printf '\n# agent-kit 三模型派活脚本\n%s\n' "$line" >>"$HOME/.bashrc" 2>/dev/null; then
      say "  ok 已追加到 ~/.bashrc（新终端生效，当前终端执行 source ~/.bashrc）"
    else
      say "  !! 写入 ~/.bashrc 失败（文件只读或无权限）"
      bad=$((bad + 1))
    fi
  fi
fi

say ""
say "== 4. 探测 =="
if [ "$DRY" -eq 1 ]; then
  say "  [dry] 跳过 probe"
else
  if ! PATH="$KIT/bin:$PATH" "$KIT/bin/probe"; then
    say "  !! probe 有失败项，看上面输出"
    bad=$((bad + 1))
  fi
fi

say ""
if [ "$DRY" -eq 1 ]; then
  say "预览完成（未做任何写入）。去掉 --dry-run 执行安装。"
else
  say "完成。下一步："
  say "  agy-ask --copy <你的项目> \"<这页给谁用+要做什么+现在的文案>\""
  say "  worktree-new <仓库> feat-x   然后 codex-worker <路径> \"<任务>\""
  say "  codex-review --base main"
fi
if [ "$bad" -gt 0 ]; then
  printf '有 %s 项失败/冲突，退出码 1。\n' "$bad" >&2
  exit 1
fi
exit 0
