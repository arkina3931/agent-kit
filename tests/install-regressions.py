"""Offline worktree, project ownership and Skill transaction regressions."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class InstallTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.repo, self.kit, self.tools, home = (
            self.root / item for item in ("repo", "kit", "tools", "home"))
        for directory in (self.repo, self.kit, self.tools, home):
            directory.mkdir()
        source = Path(__file__).resolve().parents[1]
        for name in ("bin", "rules", "templates"):
            shutil.copytree(source / name, self.kit / name)
        for name in ("lib.sh", "models.env"):
            shutil.copy2(source / name, self.kit / name)
        self.env = dict(HOME=str(home), PATH=f"{self.tools}:/usr/bin:/bin",
                        TMPDIR=str(self.root), AGENT_KIT=str(self.kit), LC_ALL="C.UTF-8",
                        GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1",
                        GIT_ALLOW_PROTOCOL="file", GIT_AUTHOR_NAME="test", GIT_COMMITTER_NAME="test",
                        GIT_AUTHOR_EMAIL="test@example.invalid", GIT_COMMITTER_EMAIL="test@example.invalid")
        self.command("git", "init", "-q")
        self.command("git", "commit", "--allow-empty", "-qm", "initial")

    def command(self, *args, expected=0, **extra):
        proc = subprocess.run(args, env=dict(self.env, **extra), cwd=self.repo,
                              capture_output=True, text=True, timeout=30)
        self.assertEqual(proc.returncode, expected, (args, proc.stdout, proc.stderr))
        return proc

    def test_child_reports_stale_rules_and_missing_inputs(self):
        (self.repo / "CLAUDE.md").write_text("old")
        self.command("git", "add", "CLAUDE.md")
        self.command("git", "commit", "-qm", "old")
        self.command(self.kit / "bin/project-init")
        for name in (".agents/skills/fixture/SKILL.md", "scripts/check.sh", ".agent-kit/checks.json"):
            file = self.repo / name
            file.parent.mkdir(parents=True)
            file.write_text("local")
        result = self.command(self.kit / "bin/worktree-new", self.repo, "child", expected=2)
        self.assertFalse(result.stdout.strip())
        for name in ("CLAUDE.md", ".agents/skills", "scripts/check.sh", ".agent-kit/checks.json"):
            self.assertIn(name, result.stderr)
        self.assertEqual((self.root / "repo.worktrees/child/CLAUDE.md").read_text(), "old")

    def test_child_with_unchanged_rules_is_ready(self):
        self.command(self.kit / "bin/project-init")
        result = self.command(self.kit / "bin/worktree-new", self.repo, "child")
        child = Path(result.stdout.strip())
        for name in ("AGENTS.md", "GEMINI.md", "CLAUDE.md"):
            self.assertEqual((self.repo / name).read_bytes(), (child / name).read_bytes())
            self.assertEqual((child / name).stat().st_mode & 0o777, 0o600)

    def test_unrelated_checkout_at_same_commit_never_receives_project_rules(self):
        self.command(self.kit / "bin/project-init")
        fake = self.tools / "git"
        fake.write_text("""#!/bin/bash
set -eu
if [[ "$*" == *"worktree add -b child "* ]]; then
    dst="$TMPDIR/repo.worktrees/child"
    /usr/bin/git clone --no-hardlinks -q "$TMPDIR/repo" "$dst"
    exec /usr/bin/git -C "$dst" checkout -qb child
fi
exec /usr/bin/git "$@"
""")
        fake.chmod(0o700)
        self.command(self.kit / "bin/worktree-new", self.repo, "child", expected=2)
        self.assertFalse((self.root / "repo.worktrees/child/AGENTS.md").exists())

    def test_check_reads_child_templates_without_adopting_or_updating_them(self):
        self.command(self.kit / "bin/project-init")
        child = Path(self.command(self.kit / "bin/worktree-new", self.repo, "child").stdout.strip())
        self.command(self.kit / "bin/project-init", "--check", child)
        old = (child / "CLAUDE.md").read_bytes()
        with (self.kit / "rules/CLAUDE.md").open("ab") as stream:
            stream.write(b"new template\n")
        self.command(self.kit / "bin/project-init", "--check", child, expected=2)
        self.assertEqual((child / "CLAUDE.md").read_bytes(), old)
        git_dir = self.command("git", "-C", child, "rev-parse", "--absolute-git-dir").stdout.strip()
        self.assertFalse((Path(git_dir) / "agent-kit/project-init.json").exists())
        self.command(self.kit / "bin/worktree-new", self.repo, "stale", expected=2)

    def test_failed_project_write_preserves_other_writer_and_backup(self):
        (self.repo / "AGENTS.md").write_bytes(b"original")
        fake = self.tools / "mv"
        fake.write_text('#!/bin/bash\nif [[ "${!#}" == "$PWD/CLAUDE.md" ]]; then\n'
                        '  printf other >"$PWD/AGENTS.md"\n  exit 71\nfi\nexec /usr/bin/mv "$@"\n')
        fake.chmod(0o700)
        self.command(self.kit / "bin/project-init", expected=2)
        self.assertEqual((self.repo / "AGENTS.md").read_bytes(), b"other")
        backups = self.repo.glob(".agent-kit-recovery-AGENTS.md.*")
        self.assertEqual([backup.read_bytes() for backup in backups], [b"original"])

    def files(self):
        return {p.name: (p.read_bytes(), p.stat().st_mode) for p in self.repo.iterdir() if p.is_file()}

    def test_branch_switch_retains_bytes_permissions_and_extra_lines(self):
        (self.repo / "GEMINI.md").touch(mode=0o640)
        (self.repo / "CLAUDE.md").write_bytes(b"hand written\r\nno newline")
        (self.repo / "CLAUDE.md").chmod(0o640)
        (self.repo / ".worktreeinclude").write_bytes(b"custom")
        original = self.files()
        self.command(self.kit / "bin/project-init")
        self.command("git", "checkout", "-qb", "other")
        self.command(self.kit / "bin/project-init")
        self.command(self.kit / "bin/project-init", "--remove")
        self.assertEqual(original, self.files())

    def test_manual_edits_outside_blocks_survive_uninstall(self):
        self.command(self.kit / "bin/project-init")
        with (self.repo / "AGENTS.md").open("ab") as stream:
            stream.write(b"hand written\r\n")
        with (self.repo / ".worktreeinclude").open("ab") as stream:
            stream.write(b"AGENTS.md\n")
        self.command(self.kit / "bin/project-init", "--remove")
        self.assertEqual((self.repo / "AGENTS.md").read_bytes(), b"hand written\r\n")
        self.assertEqual((self.repo / ".worktreeinclude").read_bytes(), b"AGENTS.md\n")

    def test_uninstall_refuses_missing_ownership_or_changed_managed_content(self):
        self.command(self.kit / "bin/project-init")
        path = self.repo / "CLAUDE.md"
        old = path.read_bytes()
        path.write_bytes(old.replace(b"<!-- agent-kit:end", b"manual\n<!-- agent-kit:end"))
        changed = self.files()
        for options in (("--remove",), ()):
            self.command(self.kit / "bin/project-init", *options, expected=2)
            self.assertEqual(self.files(), changed)
        path.write_bytes(old)
        for state in (self.repo / ".git/agent-kit").glob("project-init*.json"):
            state.unlink()
        before = self.files()
        self.command(self.kit / "bin/project-init", "--remove", expected=2)
        self.assertEqual(self.files(), before)

    def skills(self):
        source = self.root / "source"
        source.mkdir()
        self.command("git", "-C", source, "init", "-q")
        for name in ("foo", "bar"):
            path = source / "skills" / name / "SKILL.md"
            path.parent.mkdir(parents=True)
            path.write_text(f"---\nname: {name}\ndescription: fixture\n---\noriginal\n")
        self.command("git", "-C", source, "add", ".")
        self.command("git", "-C", source, "commit", "-qm", "skills")
        return source, [self.kit / "bin/ccf-init", "--from-dir", source]

    def test_fixed_source_excludes_later_commits_and_dirty_files(self):
        source, install = self.skills()
        head = self.command("git", "-C", source, "rev-parse", "HEAD").stdout.strip()
        skill = source / "skills/foo/SKILL.md"
        original = skill.read_bytes()
        skill.write_bytes(original + b"new commit\n")
        self.command("git", "-C", source, "commit", "-qam", "later")
        skill.write_bytes(original + b"not committed\n")
        (skill.parent / "extra").write_bytes(b"untracked")
        self.command(*install, "--rev", head, "local/fixture#foo")
        dst = self.repo / ".agents/skills/foo"
        self.assertEqual((dst / "SKILL.md").read_bytes(), original)
        self.assertFalse((dst / "extra").exists())
        state = json.loads((self.repo / ".ccf-init.state.json").read_text())
        self.assertEqual(state["targets"][".agents/skills"]["foo"]["commit"], head)
        self.command(*install, "local/fixture#foo")
        self.assertEqual((dst / "SKILL.md").read_bytes(), original + b"new commit\n")

    def test_unversioned_directory_cannot_claim_revision(self):
        source, install = self.skills()
        shutil.rmtree(source / ".git")
        self.command(*install, "--rev", "HEAD", "local/fixture#foo", expected=2)
        self.assertFalse((self.repo / ".agents").exists())
        self.command(*install, "local/fixture#foo")
        state = json.loads((self.repo / ".ccf-init.state.json").read_text())
        self.assertEqual(state["targets"][".agents/skills"]["foo"]["commit"], "local-unversioned")

    def test_research_install_requires_pin_before_clone(self):
        fake = self.tools / "git"
        fake.write_text('#!/bin/bash\nif [[ "$1" == "clone" ]]; then touch "$TMPDIR/cloned"; exit 1; fi\n'
                        'exec /usr/bin/git "$@"\n')
        fake.chmod(0o700)
        for args in ((), ("--rev", "main", "research")):
            self.command(self.kit / "bin/ccf-init", *args, expected=1)
            self.assertFalse((self.root / "cloned").exists())

    def test_invalid_script_or_link_rejects_entire_batch(self):
        source, install = self.skills()
        shutil.rmtree(source / ".git")
        scripts = source / "skills/bar/scripts"
        scripts.mkdir()
        (scripts / "check.sh").touch()
        self.command(*install, "local/fixture#foo,bar", expected=3)
        self.assertFalse((self.repo / ".agents").exists())
        (scripts / "check.sh").write_text("echo ok\n")
        with (source / "skills/bar/SKILL.md").open("a") as stream:
            stream.write("Read [outside](%2e%2e/foo/SKILL.md)\n")
        self.command(*install, "local/fixture#foo,bar", expected=3)
        self.assertFalse((self.repo / ".agents").exists())

    def test_batch_preflight_keeps_first_skill_and_state_off_disk(self):
        _, install = self.skills()
        self.command(*install, "local/fixture#foo,missing", expected=3)
        self.assertEqual({p.name for p in self.repo.iterdir()}, {".git"})
        handwritten = self.repo / ".agents/skills/bar/SKILL.md"
        handwritten.parent.mkdir(parents=True)
        handwritten.write_text("mine")
        self.command(*install, "local/fixture#foo,bar", expected=3)
        self.assertFalse((self.repo / ".agents/skills/foo").exists())
        self.assertFalse((self.repo / ".ccf-init.state.json").exists())
        self.assertEqual(handwritten.read_text(), "mine")

    def test_batch_failure_restores_preexisting_first_skill_and_state(self):
        source, install = self.skills()
        self.command(*install, "local/fixture#foo")
        installed = self.repo / ".agents/skills"
        skill = installed / "foo/SKILL.md"
        before = skill.read_bytes()
        state = (self.repo / ".ccf-init.state.json").read_bytes()
        (source / "skills/foo/SKILL.md").write_bytes(before + b"changed\n")
        self.command("git", "-C", source, "commit", "-qam", "changed")
        fake = self.tools / "mv"
        fake.write_text('#!/bin/bash\nif [[ "${!#}" == "$FAIL_DEST" ]]; then exit 77; fi\n'
                        'exec /usr/bin/mv "$@"\n')
        fake.chmod(0o700)
        self.command(*install, "local/fixture#foo,bar", expected=3, FAIL_DEST=str(installed / "bar"))
        self.assertEqual(skill.read_bytes(), before)
        self.assertFalse((installed / "bar").exists())
        self.assertEqual((self.repo / ".ccf-init.state.json").read_bytes(), state)

    def test_uninstall_ignores_record_with_wrong_path(self):
        _, install = self.skills()
        self.command(*install, "local/fixture#foo")
        state_file = self.repo / ".ccf-init.state.json"
        state = json.loads(state_file.read_text())
        state["targets"][".agents/skills"]["foo"]["path"] = "skills/bar"
        state_file.write_text(json.dumps(state))
        self.command(self.kit / "bin/ccf-init", "--remove")
        self.assertTrue((self.repo / ".agents/skills/foo/SKILL.md").is_file())


if __name__ == "__main__":
    unittest.main()
