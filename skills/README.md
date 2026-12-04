# 私有 Skill 与第三方 Skill

## 本套件自带的

| 目录 | 装到哪 | 作用 |
|---|---|---|
| `contract-handoff/` | Claude、Gemini、Codex 三端 | 前后端并行前冻结接口契约的模板 |

`install.sh` 会把 `contract-handoff` 软链到三端的 skills 目录，源码只有这一份。

## 第三方 Skill 装法

原则：**只装到它该待的端**。Claude Code 是极薄主控，不装编码、框架、Git 流程类 Skill；
只读顾问态（`agy-ask`）用 `--disable-slash-commands` 禁止 Skill 展开与斜杠命令，
但元信息仍在上下文里，不是零成本。

### AGY（前端实现 + 只读军师）

```bash
TMP="$(mktemp -d)"
git clone --depth 1 --filter=blob:none --sparse https://github.com/anthropics/skills.git "$TMP/anthropic"
git -C "$TMP/anthropic" sparse-checkout set skills/frontend-design
git clone --depth 1 --filter=blob:none --sparse https://github.com/vercel-labs/agent-skills.git "$TMP/vercel"
git -C "$TMP/vercel" sparse-checkout set skills/react-best-practices skills/web-design-guidelines

cp -a "$TMP/anthropic/skills/frontend-design" "$HOME/.gemini/config/skills/"
cp -a "$TMP/vercel/skills/react-best-practices" "$HOME/.gemini/config/skills/vercel-react-best-practices"
cp -a "$TMP/vercel/skills/web-design-guidelines" "$HOME/.gemini/config/skills/"
```

- 先打开 SKILL.md 读一遍再复制。装之前确认里面没有自动建分支、合并、写目录外文件、
  自动装依赖的指令。
- React 项目装 `vercel-react-best-practices`；Vue 项目换成对应的 Vue 规范，不要留 React 版。
- 可选：`vercel-composition-patterns`（组件布尔 props 爆炸）、`webapp-testing`（Playwright 实测）。

### Codex（后端 + 全代码审查）

从 `obra/superpowers` 只取三件：

```bash
TMP="$(mktemp -d)"
git clone --depth 1 https://github.com/obra/superpowers.git "$TMP/superpowers"
for s in systematic-debugging test-driven-development verification-before-completion; do
  cp -a "$TMP/superpowers/skills/$s" "$HOME/.codex/skills/"
done
```

本机 Codex 的插件缓存里也有一份同样的目录（`~/.codex/.tmp/plugins/plugins/superpowers/skills/`），
不想联网时可以从那里复制，内容以缓存版本为准。

许可：`frontend-design` 是 Apache-2.0；`superpowers` 是 MIT；
Vercel 的 React 与 composition 两个 Skill 在 frontmatter 里标明 MIT。

**不要装**：`using-superpowers`（全局钩子会劫持流程）、`using-git-worktrees`、
`finishing-a-development-branch`、`subagent-driven-development`、`dispatching-parallel-agents`
——它们会和 Orca 的工作树、分支和合并权打架。

### Claude Code（极薄主控）

除 `orchestration` 和 `contract-handoff` 外不装。编码、框架、Git 流程类 Skill
会让主控自己动手写代码或私建工作树，既烧 Token 又绕开 Orca。

## 装完检查

```bash
probe
```

「Skill 可见性」一节会统计三端数量并列出风险名单。它只报警告，不判失败：
装什么最终由人拍板，但主控侧超过 3 个、出现编码/Git 类，或 Codex 出现 Git 流程类，
都该回头看一眼。
