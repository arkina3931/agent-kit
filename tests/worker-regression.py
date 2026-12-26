#!/usr/bin/env python3
"""第三轮复审的 worker、续聊和只读顾问回归，仅使用本地临时服务。"""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = "目标：验证\n判定：pytest -q 全过"


class WorkerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = root = Path(tmp.name)
        self.kit, self.repo, self.tools, home = (root / p for p in ("kit", "repo", "tools", "home"))
        for folder in (self.kit / "bin", self.repo, self.tools, home):
            folder.mkdir(parents=True)
        for name in ("lib.sh", "models.env", "bin/orca-worker", "bin/orca-status", "bin/codex-worker",
                     "bin/agy-ask", "bin/orca-fanout", "bin/orca-accept", "bin/worktree-new"):
            shutil.copy(ROOT / name, self.kit / name)
        self.service = root / "service.json"
        self.env = dict(HOME=str(home), AGENT_KIT=str(self.kit), PATH=f"{self.tools}:/usr/bin:/bin",
                        GIT_CONFIG_NOSYSTEM="1", LC_ALL="C.UTF-8", FAKE_ORCA_STATE=str(self.service),
                        ORCA_CLI_COMMAND=str(self.tools / "orca"), TMPDIR=str(root))
        self.exec_ok("git", "init", "-q")
        shutil.copy(ROOT / "tests/fake-orca", self.tools / "fake-orca")
        self.tool("orca", '''
if [ "$2" = check ] && [ "$MAIL_FAILURE" = yes ]; then
    echo '{"ok":true,"result":{"messages":[]}}'
    exit 8
fi
if [ "$2" = worker-list ] && [ "$HIDE_WORKERS" = yes ]; then
    echo '{"ok":true,"result":{"workers":[]}}'
    exit 0
fi
exec fake-orca "$@"''')
        self.worker = dict(runId="r", taskId="t", dispatchId="d", state="failed", liveness="exited",
                           workspace=str(self.repo))
        self.state = dict(runs={"r": {}}, current="r", next=1,
                          tasks={"r": {"t": dict(id="t", title="work", status="failed", spec=SPEC)}},
                          workers={"r": [self.worker]})
        self.save_state()

    def tool(self, name, script):
        file = self.tools / name
        file.write_text("#!/bin/bash\n" + script + "\n")
        file.chmod(0o700)

    def save_state(self):
        self.service.write_text(json.dumps(self.state))

    def execute(self, *args, **env):
        return subprocess.run(args, cwd=self.repo, env=dict(self.env, **env), capture_output=True,
                              timeout=25, text=True, stdin=subprocess.DEVNULL)

    def exec_ok(self, *args, **env):
        proc = self.execute(*args, **env)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def retry(self, dispatch="d", **env):
        return self.execute(self.kit / "bin/orca-worker", "--task", "t", "--raw", "--retry-of", dispatch,
                            SPEC, FAKE_ORCA_TASK_SPEC_IN_LIST="1", **env)

    def test_mail_nonzero_with_empty_payload(self):
        result = self.execute(self.kit / "bin/orca-status", "--json", "--mail", MAIL_FAILURE="yes")
        self.assertEqual(result.returncode, 2)
        mail = json.loads(result.stdout)["mail"]
        self.assertFalse(mail["ok"])
        self.assertIsNone(mail["messages"])

    def test_retry_requires_consistent_exit(self):
        self.worker.update(liveness="live", stopReason="exited")
        self.save_state()
        self.assertEqual(self.retry().returncode, 2)
        self.assertEqual(json.loads(self.service.read_text())["workers"], self.state["workers"])

    def test_retry_requires_original_tree(self):
        self.worker["workspace"] = str(self.tmp / "missing")
        self.save_state()
        result = self.execute(self.kit / "bin/orca-worker", "--task", "t", "--retry-of", "d",
                              "--at", self.repo, SPEC, FAKE_ORCA_TASK_SPEC_IN_LIST="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(self.service.read_text())["workers"], self.state["workers"])

    def test_retry_conflicting_writer_in_subdirectory(self):
        sub = self.repo / "nested"
        sub.mkdir()
        self.state["workers"]["r"].append(dict(self.worker, dispatchId="writer", taskId="peer",
                                               workspace=str(sub), state="dispatched", liveness="live"))
        self.save_state()
        self.assertEqual(self.retry().returncode, 2)
        self.assertEqual(len(json.loads(self.service.read_text())["workers"]["r"]), 2)

    def test_orca_cannot_retry_over_direct_writer(self):
        self.tool("codex", '''
while [[ "$1" != -o ]]; do shift; done
touch "$TMPDIR/writing"
while [[ ! -f "$TMPDIR/release" ]]; do sleep 0.02; done
echo ok >"$2"
''')
        with ThreadPoolExecutor(max_workers=1) as jobs:
            writer = jobs.submit(self.execute, self.kit / "bin/codex-worker", self.repo, SPEC)
            try:
                for _ in range(250):
                    if (self.tmp / "writing").exists():
                        break
                    time.sleep(.02)
                self.assertTrue((self.tmp / "writing").exists())
                outcome = self.retry()
            finally:
                (self.tmp / "release").touch()
            self.assertEqual(writer.result().returncode, 0)
        self.assertEqual(outcome.returncode, 2)
        self.assertEqual(len(json.loads(self.service.read_text())["workers"]["r"]), 1)

    def test_direct_writer_waits_for_orca_exit_but_readonly_works(self):
        self.tool("codex", '''
while [[ "$1" != -o ]]; do shift; done
echo ok >"$2"
''')
        self.exec_ok(self.kit / "bin/orca-worker", "--raw", "--current", SPEC)
        direct = self.kit / "bin/codex-worker"
        self.assertEqual(self.execute(direct, self.repo, SPEC).returncode, 4)
        self.exec_ok(direct, "--readonly", self.repo, "inspect")
        self.state = json.loads(self.service.read_text())
        self.state["workers"]["r"][-1].update(state="succeeded", liveness="exited")
        self.save_state()
        self.exec_ok(direct, self.repo, SPEC)

    def child_worktree(self):
        self.exec_ok("git", "-c", "user.name=test", "-c", "user.email=test@example.invalid",
                     "commit", "--allow-empty", "-qm", "base")
        cli = self.kit / "bin/worktree-new"
        child = Path(self.exec_ok(cli, self.repo, "child", ORCA_CLI_COMMAND="").strip())
        return child, (cli, self.repo, "--remove", "child", "--force")

    def test_remove_refuses_unconfirmed_dispatch_even_with_force(self):
        child, remove = self.child_worktree()
        launch = self.execute(self.kit / "bin/orca-worker", "--at", child, SPEC,
                              FAKE_ORCA_MISSING_DISPATCH="1")
        self.assertEqual(launch.returncode, 2)
        marker = child / "results"
        marker.write_text("keep")
        self.assertEqual(self.execute(*remove, ORCA_CLI_COMMAND="").returncode, 1)
        self.assertEqual(marker.read_text(), "keep")

    def test_remove_waits_for_confirmed_orca_exit(self):
        child, remove = self.child_worktree()
        self.exec_ok(self.kit / "bin/orca-worker", "--at", child, SPEC)
        self.assertEqual(self.execute(*remove, ORCA_CLI_COMMAND="").returncode, 1)
        self.assertTrue(child.is_dir())
        self.state = json.loads(self.service.read_text())
        self.state["workers"]["r"][-1].update(state="succeeded", liveness="exited")
        self.save_state()
        self.assertEqual(self.execute(*remove, ORCA_CLI_COMMAND="", FAKE_ORCA_FAIL_SUB="worker-show").returncode, 1)
        self.assertTrue(child.is_dir())
        self.exec_ok(*remove, ORCA_CLI_COMMAND="")
        self.assertFalse(child.exists())

    def test_action_cannot_be_reopened_via_resume(self):
        self.worker.update(state="running", liveness="live")
        self.save_state()
        tasks = self.kit / "state/orca/tasks"
        tasks.mkdir(parents=True)
        (tasks / "t.json").write_text('{"runId":"r","taskId":"t","requiresApproval":true}')
        result = self.execute(self.kit / "bin/orca-worker", "--resume", "d", "再做一次")
        self.assertEqual(result.returncode, 2)
        self.assertFalse(json.loads(self.service.read_text()).get("sends"))

    def test_missing_action_record_cannot_bypass_resume_check(self):
        self.worker.update(state="running", liveness="live")
        self.state["tasks"]["r"]["t"]["spec"] += "\nAK-INTENT fixture"
        self.save_state()
        result = self.execute(self.kit / "bin/orca-worker", "--resume", "d", "再做一次")
        self.assertEqual(result.returncode, 2)
        self.assertFalse(json.loads(self.service.read_text()).get("sends"))

    def test_simultaneous_retries_get_only_one_successor(self):
        with ThreadPoolExecutor(max_workers=2) as jobs:
            outcomes = list(jobs.map(lambda _: self.retry(FAKE_ORCA_START_DELAY="0.15"), range(2)))
        self.assertEqual(sorted(p.returncode for p in outcomes), [0, 2], [p.stderr for p in outcomes])
        self.assertEqual(len(json.loads(self.service.read_text())["workers"]["r"]), 2)

    def test_retry_only_at_tip_of_chain(self):
        first = self.retry()
        self.assertEqual(first.returncode, 0, first.stderr)
        self.state = json.loads(self.service.read_text())
        child = self.state["workers"]["r"][-1]
        child.update(state="failed", liveness="exited")
        self.save_state()
        self.assertEqual(self.retry().returncode, 2)
        second = self.retry(child["dispatchId"])
        self.assertEqual(second.returncode, 0, second.stderr)

    def test_retry_unconfirmed_receipt_blocks_relaunch(self):
        self.assertEqual(self.retry(FAKE_ORCA_MISSING_DISPATCH="1").returncode, 2)
        self.save_state()  # 模拟 worker-list 暂时只能看到旧尝试
        self.assertEqual(self.retry().returncode, 2)
        self.assertEqual(len(json.loads(self.service.read_text())["workers"]["r"]), 1)

    def test_existing_record_cannot_override_changed_remote_spec(self):
        self.state["workers"]["r"] = []
        self.save_state()
        self.plan()
        out = self.exec_ok(self.kit / "bin/orca-fanout", "--run", "r", "--json", "--create-only", "p.conf")
        tid = json.loads(out)["tasks"]["one"]["taskId"]
        self.state = json.loads(self.service.read_text())
        task = self.state["tasks"]["r"][tid]
        original = task["spec"].rstrip("\n")
        task["spec"] = SPEC + "\n额外工作"
        self.save_state()
        res = self.execute(self.kit / "bin/orca-worker", "--task", tid, original, FAKE_ORCA_TASK_SPEC_IN_LIST="1")
        self.assertEqual(res.returncode, 2)
        self.assertEqual(json.loads(self.service.read_text())["workers"]["r"], [])

    def plan(self):
        (self.repo / "spec.md").write_text(SPEC)
        (self.repo / "p.conf").write_text('[run]\nobjective="plan"\n[task.one]\ntitle="one"\n'
                                          'slot="worker"\nspec="spec.md"\ndeps=[]\n')

    def test_slot_held_during_delayed_visibility(self):
        self.state["workers"]["r"] = []
        self.save_state()
        self.plan()
        cmd = (self.kit / "bin/orca-fanout", "--json", "--run", "r", "--max-concurrent", "1")
        self.exec_ok(*cmd, "p.conf")
        (self.repo / "q.conf").write_text((self.repo / "p.conf").read_text().replace("one", "two"))
        result = self.exec_ok(*cmd, "q.conf", HIDE_WORKERS="yes")
        self.assertEqual(len(json.loads(self.service.read_text())["workers"]["r"]), 1)
        self.assertEqual(len(json.loads(result)["pendingCapacity"]), 1)

    def test_schema_unknown_nested_keyword(self):
        self.tool("codex", '''
while [[ "$1" != -o ]]; do shift; done
echo '{"ok":"yes"}' >"$2"
''')
        schema = self.tmp / "schema.json"
        schema.write_text('{"type":"object","properties":{"ok":{"$ref":"#/$defs/bool"}},"$defs":{"bool":{"type":"boolean"}}}')
        result = self.execute(self.kit / "bin/codex-worker", "--readonly", "--schema", schema, self.repo, "verify")
        self.assertEqual(result.returncode, 2)
        self.assertIn("schema", result.stderr.lower())
        schema.write_text('{"type":"object","properties":{"optional":{"format":"email"}}}')
        self.assertEqual(self.execute(self.kit / "bin/codex-worker", "--readonly", "--schema", schema, self.repo, "verify").returncode, 2)

    def test_no_boolean_number_coercion(self):
        schema = self.tmp / "schema.json"
        data = self.tmp / "response.json"
        schema.write_text('{"enum":[true]}')
        data.write_text("1")
        result = self.execute("bash", "-c", '. "$AGENT_KIT/lib.sh"; ak_validate_json_schema "$1" "$2"', "_", schema, data)
        self.assertEqual(result.returncode, 1)

    def test_worker_cannot_substitute_permissive_schema(self):
        self.tool("codex", '''
echo '{}' > schema.json
while [[ "$1" != -o ]]; do shift; done
echo '{"ok":false}' >"$2"
''')
        schema = self.repo / "schema.json"
        schema.write_text('{"type":"object","properties":{"ok":{"const":true}}}')
        result = self.execute(self.kit / "bin/codex-worker", "--schema", schema, self.repo, SPEC)
        self.assertEqual(result.returncode, 2)

    def test_single_session_persistence_failure_blocks_billing(self):
        self.tool("codex", '''
touch "$TMPDIR/invoked"
while [[ "$1" != -o ]]; do shift; done
echo ok >"$2"
echo '{"thread_id":"sid","type":"thread.started"}'
''')
        cmd = (self.kit / "bin/codex-worker", "--readonly")
        self.exec_ok(*cmd, self.repo, "first")
        (self.tmp / "invoked").unlink()
        self.tool("mv", '''
if [[ "${!#}" == */sessions/sid.json ]]; then exit 1; fi
exec /bin/mv "$@"
''')
        resumed = self.execute(*cmd, "--resume", "sid", self.repo, "again")
        self.assertNotEqual(resumed.returncode, 0)
        self.assertFalse((self.tmp / "invoked").exists())

    def test_resume_timeout_without_thread_id_consumes_budget(self):
        self.tool("codex", '''
if [[ "$2" == resume ]]; then sleep 5; exit 1; fi
while [[ "$1" != -o ]]; do shift; done
echo ok >"$2"
echo '{"thread_id":"sid","type":"thread.started"}'
''')
        cmd = (self.kit / "bin/codex-worker", "--readonly")
        self.exec_ok(*cmd, "--timeout", "2", self.repo, "first")
        path = self.kit / "state/codex/sessions/sid.json"
        result = self.execute(*cmd, "--resume", "sid", self.repo, "again")
        self.assertEqual(result.returncode, 3, result.stderr)
        info = json.loads(path.read_text())
        self.assertEqual(info["resumeCount"], 1)
        self.assertGreaterEqual(info["totalElapsedSec"], 2)
        self.assertEqual(self.execute(*cmd, "--resume", "sid", self.repo, "stop").returncode, 1)

    def test_resume_failed_call_and_changed_thread_share_one_budget(self):
        self.tool("codex", '''
if [ "$NO_ID" = yes ]; then echo error >&2; exit 9; fi
while [[ "$1" != -o ]]; do shift; done
echo ok >"$2"
printf '{"thread_id": "%s", "type": "thread.started"}\\n' "$SID"
''')
        cmd = (self.kit / "bin/codex-worker", "--readonly")
        self.exec_ok(*cmd, "--timeout", "30", self.repo, "first", SID="sid")
        args = (*cmd, "--resume", "sid", self.repo, "again")
        self.assertEqual(self.execute(*args, NO_ID="yes").returncode, 2)
        self.exec_ok(*args, SID="next")
        sessions = self.kit / "state/codex/sessions"
        for sid in ("sid", "next"):
            self.assertEqual(json.loads((sessions / f"{sid}.json").read_text())["resumeCount"], 2)
        self.assertNotEqual(self.execute(*args, SID="another").returncode, 0)

    def test_readonly_resume_is_reserved_before_call(self):
        self.tool("codex", '''
if [[ "$2" == resume ]]; then sleep 0.5; fi
while [[ "$1" != -o ]]; do shift; done
echo ok >"$2"
echo '{"thread_id":"sid","type":"thread.started"}'
''')
        cmd = (self.kit / "bin/codex-worker", "--readonly")
        self.exec_ok(*cmd, "--timeout", "30", self.repo, "first")
        args = (*cmd, "--resume", "sid", self.repo, "again")
        with ThreadPoolExecutor(max_workers=2) as jobs:
            calls = list(jobs.map(lambda _: self.execute(*args), range(2)))
        self.assertEqual(sum(p.returncode == 0 for p in calls), 1)

    def test_ask_masks_nested_input_and_omits_raw_diagnostics(self):
        self.tool("agy", '''
echo 'stderr-synthetic-marker' >&2
if [ -s 'allowed/深 处/a/b/c/d/.env' ]; then reply=exposed; else reply=hidden; fi
[ -s allowed/ok ] || exit 1
printf '{"status":"SUCCESS","conversation_id":"safe","response":"%s"}\n' "$reply"
''')
        deep = self.repo / "allowed/深 处/a/b/c/d"
        deep.mkdir(parents=True)
        (deep / ".env").write_text("synthetic")
        (self.repo / "allowed/ok").write_text("ok")
        for args in ([], ["--include", "allowed"]):
            with self.subTest(args=args):
                reply = self.exec_ok(self.kit / "bin/agy-ask", "--raw", *args, self.repo, "advise")
                self.assertEqual(reply.strip(), "hidden")
        for log in (self.kit / "state/agy").glob("*.log*"):
            self.assertNotIn("stderr-synthetic-marker", log.read_text())


if __name__ == "__main__":
    unittest.main()
