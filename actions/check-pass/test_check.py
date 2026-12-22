import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPT = Path(__file__).resolve().with_name("check.py")


def git(repo, *args):
    identity = ["-c", "user.name=t", "-c", "user.email=t@example.com"]
    return subprocess.check_output(["git", "-C", repo, *identity, *args], text=True).strip()


class CheckPass(unittest.TestCase):
    """Runs check.py as the action does, against a local stand-in for the API."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = tmp.name
        self.repo = os.path.join(self.tmp, "repo")
        os.mkdir(self.repo)
        git(self.repo, "init", "-q")
        Path(self.repo, "f").write_text("x")
        git(self.repo, "add", "f")
        git(self.repo, "commit", "-q", "-m", "c")
        self.tree = git(self.repo, "rev-parse", "HEAD^{tree}")
        self.status, self.body, self.paths = 200, b"", []
        test = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                test.paths.append(self.path)
                test.auth = self.headers["Authorization"]
                self.send_response(test.status)
                self.end_headers()
                self.wfile.write(test.body)

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.api = f"http://127.0.0.1:{server.server_port}"

    def marker(self, hours=1, **changes):
        created = datetime.now(timezone.utc) - timedelta(hours=hours)
        run = {"id": 77, "repository_id": 5, "head_repository_id": 5}
        run.update(changes.pop("run", {}))
        return {
            "name": f"tested-tree-{self.tree}",
            "expired": False,
            "created_at": created.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "workflow_run": run,
            **changes,
        }

    def check(self, *markers, event="push", ref="refs/heads/main", body=None):
        self.body = json.dumps({"artifacts": markers}).encode() if body is None else body
        output, summary = (os.path.join(self.tmp, n) for n in ("output", "summary"))
        for path in (output, summary):
            Path(path).write_text("")
        subprocess.run(
            [sys.executable, str(SCRIPT)],
            cwd=self.repo,
            check=True,
            stdout=subprocess.DEVNULL,
            env={
                "PATH": os.environ["PATH"],
                "GH_TOKEN": "t",
                "GITHUB_API_URL": self.api,
                "GITHUB_SERVER_URL": "https://github.example",
                "GITHUB_REPOSITORY": "o/r",
                "GITHUB_EVENT_NAME": event,
                "GITHUB_REF": ref,
                "GITHUB_OUTPUT": output,
                "GITHUB_STEP_SUMMARY": summary,
                "MAX_AGE_HOURS": "48",
            },
        )
        self.summary = Path(summary).read_text()
        return Path(output).read_text()

    def test_recent_pass_skips_on_main_and_links_the_run(self):
        self.assertEqual(self.check(self.marker()), "full=false\n")
        self.assertIn("https://github.example/o/r/actions/runs/77", self.summary)
        self.assertIn(f"name=tested-tree-{self.tree}", self.paths[0])
        self.assertEqual(self.auth, "Bearer t")

    def test_recent_pass_skips_on_a_staging_tag(self):
        self.assertEqual(self.check(self.marker(), ref="refs/tags/staging-1.2.3"), "full=false\n")

    def test_a_usable_marker_is_found_among_unusable_ones(self):
        self.assertEqual(self.check(self.marker(hours=72), self.marker()), "full=false\n")

    def test_other_events_are_always_full(self):
        for event, ref in [
            ("pull_request", "refs/pull/1/merge"),
            ("schedule", "refs/heads/main"),
            ("workflow_dispatch", "refs/heads/main"),
            ("push", "refs/tags/release-1.2.3"),
            ("push", "refs/heads/other"),
        ]:
            with self.subTest(event=event, ref=ref):
                self.assertEqual(self.check(self.marker(), event=event, ref=ref), "full=true\n")
        self.assertEqual(self.paths, [])

    def test_no_marker(self):
        self.assertEqual(self.check(), "full=true\n")

    def test_old_marker(self):
        self.assertEqual(self.check(self.marker(hours=49)), "full=true\n")

    def test_expired_marker(self):
        self.assertEqual(self.check(self.marker(expired=True)), "full=true\n")

    def test_marker_for_another_tree(self):
        self.assertEqual(self.check(self.marker(name="tested-tree-0")), "full=true\n")

    def test_marker_from_a_fork(self):
        self.assertEqual(self.check(self.marker(run={"head_repository_id": 6})), "full=true\n")

    def test_marker_without_repository_ids(self):
        ids = {"head_repository_id": None, "repository_id": None}
        self.assertEqual(self.check(self.marker(run=ids)), "full=true\n")

    def test_api_error(self):
        self.status = 500
        self.assertEqual(self.check(self.marker()), "full=true\n")

    def test_malformed_responses(self):
        for body in (b"not json", b"{}", b'{"artifacts": [{}]}'):
            with self.subTest(body=body):
                self.assertEqual(self.check(body=body), "full=true\n")


if __name__ == "__main__":
    unittest.main()
