#!/usr/bin/env python3
"""离线故障注入。只在临时仓库中运行假模型和显式提供的本地检查。"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

PASS = dict(verdict="pass", round=1, scope="test", blockers=0, nits=0, findings=[], previous=[])
BLOCK = dict(PASS, verdict="block", blockers=1, findings=[dict(
    severity="BLOCKER", title="bad output", where="a.py:1", trigger="run a.py",
    impact="invalid result", fix="restore value", runnable=True)])


def closed(status="fixed", evidence="a.py:1"):
    return dict(PASS, round=2, previous=[dict(status=status, evidence=evidence, ref="P1")])


class Review(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = self.root = Path(tmp.name)
        src = Path(__file__).resolve().parents[1]
        kit = root / "kit"
        for name in ("bin/codex-review", "rules/CODEX.md", "schemas/review.json", "lib.sh", "models.env"):
            (kit / name).parent.mkdir(exist_ok=True, parents=True)
            shutil.copy(src / name, kit / name)
        self.cli = kit / "bin/codex-review"
        self.env = dict(HOME=str(root), PATH=f"{root}:/usr/bin:/bin", AGENT_KIT=str(kit),
                        GIT_CONFIG_NOSYSTEM="1", LC_ALL="C.UTF-8")
        self.script("codex", """
touch "$HOME/model-start"
sleep "${SLEEP:-0}"
while [ "$1" != -o ]; do shift; done
printf '%s' "$ANSWER" > "$2"
""")
        self.repo = root / "repo"
        self.repo.mkdir()
        self.state = self.repo / ".git/agent-kit/review-state.json"
        self.git("init", "-q")
        self.git("config", "user.name", "fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.write("a.py", "x=0\n")
        self.commit("base")
        self.write("a.py", "x=1\n")
        self.git("add", ".")

    def script(self, name, body):
        path = self.root / name
        path.write_text("#!/bin/bash\nset -eu\n" + body)
        path.chmod(0o700)
        return str(path)

    def write(self, path, content):
        dest = self.repo / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(content)

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env).decode().strip()

    def commit(self, message):
        self.git("add", ".")
        self.git("commit", "-qm", message)

    def review(self, expected, answer=PASS, *args):
        res = subprocess.run([self.cli, "--json", *args], cwd=self.repo, text=True,
                             env=dict(self.env, ANSWER=json.dumps(answer)), capture_output=True, timeout=15)
        self.assertEqual(expected, res.returncode, f"{res.stderr}\n{res.stdout}")
        return json.loads(res.stdout) if res.stdout else None

    def record(self):
        return next(iter(json.loads(self.state.read_text()).values()))

    def test_critical_never_lowers_high_explicit_request(self):
        models = self.root / "kit/models.env"
        models.write_text(models.read_text().replace('AK_REVIEW_CRITICAL_EFFORT="max"',
                                                     'AK_REVIEW_CRITICAL_EFFORT="xhigh"'))
        self.review(0, PASS, "--effort", "max", "--critical")
        self.assertEqual(self.record()["effective_effort"], "max")
        self.assertFalse(self.record()["escalated"])

    def test_cross_scope_lock(self):
        p = subprocess.Popen([self.cli, "--task-id", "甲"], env=dict(self.env, SLEEP="2", ANSWER=json.dumps(BLOCK)),
                             cwd=self.repo, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            end = time.monotonic() + 5
            while not (self.root / "model-start").exists():
                self.assertLess(time.monotonic(), end)
                time.sleep(0.02)
            self.review(2, PASS, "--staged", "--task-id", "甲")
        finally:
            self.assertEqual(p.wait(timeout=10), 4)

    def test_rename_and_no_prefix(self):
        self.write("中文 目录/.env", "SYNTHETIC_DATA\n")
        self.commit("secret")
        self.git("config", "diff.noprefix", "true")
        self.git("mv", "中文 目录/.env", "normal filename")
        result = self.review(2)
        self.assertTrue(result["needs_check"])
        self.assertFalse(self.record()["sealed"])
        log = Path(self.record()["log_dir"])
        self.assertNotIn("SYNTHETIC_DATA", (log / "diff.patch").read_text())
        self.assertFalse((log / "candidate/normal filename").exists())

    def test_only_secret_never_calls_model(self):
        self.git("restore", "--source=HEAD", "--staged", "--worktree", "a.py")
        self.write("用户 数据/.env", "SYNTHETIC_PRIVATE\n")
        out = self.review(2)
        self.assertEqual(out["verdict"], "needs_check")
        self.assertFalse((self.root / "model-start").exists())

    def test_commit_uses_commit_bytes(self):
        self.commit("bug")
        self.write("a.py", "x=2\n")
        checker = self.script("check", "grep -qx x=2 a.py\n")
        flags = ("--commit", "HEAD", "--repro-check", checker)
        self.review(4, BLOCK, *flags)
        self.write("note", "unrelated")
        self.git("add", "note")
        self.git("commit", "--amend", "-qm", "amended")
        self.review(5, closed(), *flags)

    def test_retention_only_removes_own_logs(self):
        self.review(0)
        log = Path(self.record()["log_dir"])
        foreign = log.parent / "review-other"
        foreign.mkdir()
        (foreign / "mine").write_text("owner")
        for folder in (log, foreign):
            os.utime(folder, (0, 0))
        self.write("a.py", "x=3\n")
        self.review(0)
        self.assertFalse(log.exists())
        self.assertTrue((foreign / "mine").exists())

    def test_merge_paths(self):
        main = self.git("branch", "--show-current")
        self.git("checkout", "-qb", "feature")
        self.commit("feature")
        self.git("checkout", "-q", main)
        self.write("auth/main", "main")
        self.commit("other")
        self.git("merge", "--no-ff", "-qm", "merge", "feature")
        self.review(0, PASS, "--commit", "HEAD")
        log = Path(self.record()["log_dir"])
        self.assertEqual((log / "files.txt").read_text(), "a.py\n")
        self.assertFalse(self.record()["path_hit_files"])

    def test_staged_blob_read_failure(self):
        self.script("git", 'if [[ "$*" == *" show :a.py" ]]; then exit 71; fi\nexec /usr/bin/git "$@"\n')
        self.review(2, PASS, "--staged")
        self.assertFalse((self.root / "model-start").exists())

    def test_copy_failure(self):
        self.script("cp", 'if [[ "$*" == *diff.patch* ]]; then exit 71; fi\nexec /usr/bin/cp "$@"\n')
        self.review(2)
        self.assertFalse((self.root / "model-start").exists())

    def test_drift_after_protocol_validation(self):
        self.script("jq", """
if [[ "$*" == *"--slurpfile findings"* ]]; then echo late >> "$HOME/repo/a.py"; fi
exec /usr/bin/jq "$@"
""")
        self.review(2)
        self.assertIn("late", (self.repo / "a.py").read_text())
        self.assertFalse(self.record()["sealed"])

    def test_unresolved_first_round(self):
        result = self.review(2, dict(PASS, needs_check=["数据来源需复核"]))
        self.assertTrue(result["needs_check"])
        self.assertFalse(self.record()["sealed"])

    def test_verify_candidate_before_delivery(self):
        self.review(0)
        saved = self.state.read_bytes()
        (self.root / "codex").unlink()
        self.review(0, PASS, "--verify")
        self.write("a.py", "x=2\n")
        self.review(2, PASS, "--verify")
        self.assertEqual(self.state.read_bytes(), saved)

    def test_verify_rejects_changed_evidence(self):
        self.review(0)
        log = Path(self.record()["log_dir"])
        (log / "diff.patch").unlink()
        self.review(2, PASS, "--verify")

    def test_verify_rejects_lost_checks(self):
        self.review(0)
        log = Path(self.record()["log_dir"])
        (log / "reproductions.json").unlink()
        self.review(2, PASS, "--verify")

    def test_verify_rejects_changed_program(self):
        check = self.script("check", "grep -qx x=2 a.py\n")
        self.review(4, BLOCK, "--repro-check", check)
        self.write("a.py", "x=2\n")
        self.review(0, closed(), "--repro-check", check)
        self.review(0, PASS, "--verify", "--repro-check", check)
        self.script("check", "exit 0\n")
        self.review(2, PASS, "--verify", "--repro-check", check)

    def test_unknown_digest_cannot_close(self):
        self.review(4, BLOCK)
        state = json.loads(self.state.read_bytes())
        next(iter(state.values()))["rounds"]["1"].pop("digest_algorithm")
        self.state.write_text(json.dumps(state))
        self.review(2, closed())
        self.assertFalse(self.record()["sealed"])

    def test_verbal_counter_claim(self):
        self.review(4, BLOCK)
        self.review(5, closed("false_positive", "a.py:1 all tests passed"))

    def test_same_file_unrelated_change(self):
        self.write("a.py", "x=1/0\n")
        self.review(4, dict(BLOCK, findings=[dict(BLOCK["findings"][0], title="division by zero")]))
        self.write("a.py", "x=1/0\n# unrelated\n")
        self.review(5, closed())

    def test_unrelated_arithmetic_cannot_close_other_failure(self):
        self.write("a.py", "x=1/0\n")
        self.review(4, BLOCK)
        self.write("a.py", "x=1/1\n")
        self.review(5, closed())

    def test_no_ast_shortcut_for_complex_code(self):
        self.write("a.py", "x=1/0\n")
        self.review(4, dict(BLOCK, findings=[dict(BLOCK["findings"][0], title="division by zero")]))
        self.write("a.py", "x=1/1\nraise RuntimeError('still broken')\n")
        self.review(5, closed())

    def test_pinned_reproduction(self):
        check = self.script("check", 'grep -qx x=2 a.py\n')
        args = ("--repro-check", check, "--staged")
        self.review(4, BLOCK, *args)
        self.write("a.py", "x=2\n")
        self.git("add", ".")
        self.write("a.py", "x=1\n")
        self.review(0, closed(), *args)

    def test_changed_checker(self):
        check = self.script("check", "exit 1\n")
        self.review(4, BLOCK, "--repro-check", check)
        self.write("a.py", "x=2\n")
        self.script("check", "exit 0\n")
        self.review(5, closed(), "--repro-check", check)

    def test_legacy_unresolved_untouched(self):
        self.state.parent.mkdir()
        old = dict(task_id="", cycle=2, rounds={
            "1": dict(BLOCK, cycle=2, state="done", candidate_sha="old"),
            "2": dict(PASS, cycle=1, state="done", sealed=True)})
        self.state.write_text(json.dumps({"uncommitted|HEAD|": old}))
        self.review(2)
        self.assertEqual(self.record(), old)


if __name__ == "__main__":
    unittest.main()
