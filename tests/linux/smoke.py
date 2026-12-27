#!/usr/bin/env python3
"""Linux smoke test for context-moon.

This is intentionally a process-level test: it starts the real native daemon,
uses the real Unix-domain socket and worker hand-off, and drives the public CLI
entry points. It is not a substitute for the Windows gates or for macOS tests.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build" / "native" / "debug" / "build"


def find_binary(relative: str) -> Path:
    for suffix in (".exe", ""):
        candidate = BUILD / (relative + suffix)
        if candidate.is_file():
            return candidate
    raise RuntimeError(f"missing native binary: {relative}")


BIN = find_binary("cmd/context-moon/context-moon")
RPC = find_binary("spike/rpc_probe/rpc_probe")


class Smoke:
    def __init__(self, env: dict[str, str], data_root: Path) -> None:
        self.env = env
        self.data_root = data_root
        self.daemon: subprocess.Popen[bytes] | None = None
        self.daemon_log = None
        self.passed = 0

    def check(self, condition: bool, label: str) -> None:
        if not condition:
            raise AssertionError(label)
        self.passed += 1
        print(f"PASS {label}", flush=True)

    def run(
        self,
        args: list[str],
        *,
        input_text: str | None = None,
        env: dict[str, str] | None = None,
        timeout: float = 30,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            args,
            input=input_text,
            env=env or self.env,
            cwd=ROOT,
            text=True,
            encoding="utf-8",
            errors="replace",
            capture_output=True,
            timeout=timeout,
            check=False,
        )

    def start_daemon(self, env: dict[str, str] | None = None) -> None:
        active_env = env or self.env
        log_path = self.data_root / "context-moon" / "logs" / "linux-smoke.out"
        log_path.parent.mkdir(parents=True, exist_ok=True)
        self.daemon_log = log_path.open("ab")
        self.daemon = subprocess.Popen(
            [str(BIN), "daemon"],
            cwd=ROOT,
            env=active_env,
            stdout=self.daemon_log,
            stderr=subprocess.STDOUT,
        )

    def wait_health(self, env: dict[str, str] | None = None, *, timeout: float = 10) -> dict:
        active_env = env or self.env
        deadline = time.monotonic() + timeout
        last = ""
        while time.monotonic() < deadline:
            result = self.run([str(RPC), "health"], env=active_env, timeout=3)
            last = result.stdout.strip()
            if result.returncode == 0 and '"ok":true' in last:
                return json.loads(last)["result"]
            time.sleep(0.05)
        raise AssertionError(f"daemon did not become healthy: {last}")

    def shutdown(self) -> None:
        if self.daemon is None:
            return
        self.run([str(RPC), "shutdown"], timeout=10)
        try:
            self.daemon.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.daemon.kill()
            self.daemon.wait(timeout=5)
        if self.daemon_log is not None:
            self.daemon_log.close()
        self.daemon = None
        self.daemon_log = None

    def tool(
        self,
        name: str,
        arguments: dict,
        *,
        session: str = "linux-smoke-session",
        timeout: float = 30,
    ) -> dict:
        result = self.run(
            [
                str(BIN),
                "tool",
                "--agent",
                "dsh",
                "--name",
                name,
                "--session",
                session,
                "--cwd",
                str(ROOT),
            ],
            input_text=json.dumps(arguments, ensure_ascii=False),
            timeout=timeout,
        )
        self.check(result.returncode == 0, f"{name} CLI exits 0")
        payload = json.loads(result.stdout.strip())
        return payload

    def start_tool_process(
        self, name: str, arguments: dict, *, session: str
    ) -> subprocess.Popen[str]:
        process = subprocess.Popen(
            [
                str(BIN),
                "tool",
                "--agent",
                "dsh",
                "--name",
                name,
                "--session",
                session,
                "--cwd",
                str(ROOT),
            ],
            cwd=ROOT,
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        assert process.stdin is not None
        process.stdin.write(json.dumps(arguments, ensure_ascii=False))
        process.stdin.close()
        return process


def run_mcp(smoke: Smoke, fixture: str, *, env: dict[str, str] | None = None) -> list[dict]:
    fixture_text = (ROOT / "tests" / "fixtures" / fixture).read_text(encoding="utf-8")
    result = smoke.run(
        [str(BIN), "mcp"],
        input_text=fixture_text,
        env=env,
        timeout=30,
    )
    smoke.check(result.returncode == 0, f"{fixture}: MCP exits 0")
    return [
        json.loads(line)
        for line in result.stdout.splitlines()
        if line.strip()
    ]


def main() -> int:
    data_root = Path(tempfile.mkdtemp(prefix="context-moon-linux-")).resolve()
    key = f"linux-smoke-{os.getpid()}"
    env = os.environ.copy()
    env["CONTEXT_MODE_DATA_DIR"] = str(data_root)
    env["CONTEXT_MOON_IPC_KEY"] = key
    env["CONTEXT_MOON_SESSION_ID"] = "linux-smoke-session"
    env["CONTEXT_MOON_IDLE_MS"] = "900000"
    # The child execution environment must strip this (M4 behavior).
    env["NODE_OPTIONS"] = "--inspect"

    smoke = Smoke(env, data_root)
    print(f"data root: {data_root}", flush=True)
    try:
        smoke.start_daemon()
        health = smoke.wait_health()
        smoke.check(health["protocol"] == 1, "daemon health protocol is 1")
        smoke.check(health["schema"] == 12, "daemon health schema is 12")
        smoke.check(health["dataRoot"] == str(data_root), "daemon health reports data root")

        run_dir = data_root / "context-moon" / "run"
        socket_files = list(run_dir.glob("*.sock"))
        smoke.check(len(socket_files) == 1, "daemon created one Unix-domain socket")
        run_mode = stat.S_IMODE(run_dir.stat().st_mode)
        socket_mode = stat.S_IMODE(socket_files[0].stat().st_mode)
        smoke.check(run_mode & 0o077 == 0, "run directory is not accessible to group/other")
        smoke.check(socket_mode & 0o077 == 0, "socket is not accessible to group/other")

        second = smoke.run([str(BIN), "daemon"], timeout=10)
        smoke.check(second.returncode == 2, "second daemon exits 2")
        smoke.check(
            "SERVER_REFUSED" in second.stdout,
            "second daemon is refused by the single-instance lock",
        )
        smoke.check(smoke.daemon is not None and smoke.daemon.poll() is None, "first daemon survives second start")

        setup_result = smoke.run([str(BIN), "setup", "--list", "--json"], timeout=20)
        smoke.check(setup_result.returncode == 0, "setup --list --json exits 0")
        setup = json.loads(setup_result.stdout)
        host_ids = [entry["id"] for entry in setup["agents"]]
        smoke.check(host_ids == ["claude-code", "codex", "dsh"], "setup exposes only the three supported hosts")

        mcp_messages = run_mcp(smoke, "mcp-m1-input.jsonl")
        tools_response = next(message for message in mcp_messages if message.get("id") == 2)
        tool_names = {tool["name"] for tool in tools_response["result"]["tools"]}
        smoke.check(len(tool_names) == 9, "MCP tools/list exposes nine ctx_* tools")
        smoke.check(
            {"ctx_execute", "ctx_batch", "ctx_index", "ctx_search", "ctx_resume"} <= tool_names,
            "MCP tools/list contains the core tools",
        )
        search_message = next(message for message in mcp_messages if message.get("id") == 4)
        search_text = search_message["result"]["content"][0]["text"]
        smoke.check("quillfeather" in search_text, "MCP ctx_index + ctx_search round-trip")
        smoke.check(
            all(message.get("result", {}).get("isError") is not True for message in mcp_messages if "result" in message),
            "MCP fixture calls are not tool errors",
        )

        hook_payload = json.loads(
            (ROOT / "tests" / "fixtures" / "hook-posttooluse.json").read_text(encoding="utf-8")
        )
        hook_payload["cwd"] = str(ROOT)
        hook_result = smoke.run(
            [str(BIN), "hook", "--agent", "claude-code"],
            input_text=json.dumps(hook_payload, ensure_ascii=False),
        )
        smoke.check(hook_result.returncode == 0, "PostToolUse hook exits 0")
        hook_output = json.loads(hook_result.stdout)
        updated = hook_output["hookSpecificOutput"]["updatedToolOutput"]
        smoke.check("indexed as" in updated.get("stdout", ""), "PostToolUse hook replaces large output")

        big_file = data_root / "pre-hook-big.txt"
        big_file.write_text("x" * 20000, encoding="utf-8")
        pre_payload = {
            "session_id": "linux-pre-session",
            "cwd": str(ROOT),
            "hook_event_name": "PreToolUse",
            "tool_name": "Read",
            "tool_input": {"file_path": str(big_file)},
        }
        pre_result = smoke.run(
            [str(BIN), "hook", "--agent", "claude-code"],
            input_text=json.dumps(pre_payload, ensure_ascii=False),
        )
        smoke.check(pre_result.returncode == 0, "PreToolUse hook exits 0")
        pre_output = json.loads(pre_result.stdout)
        smoke.check(
            pre_output["hookSpecificOutput"]["permissionDecision"] == "deny",
            "PreToolUse hook denies an unbounded large read",
        )

        basic = smoke.tool("ctx_execute", {"language": "shell", "code": "echo linux-exec-ok"})
        smoke.check(not basic["isError"] and "linux-exec-ok" in basic["text"], "ctx_execute shell returns output")

        env_probe = smoke.tool(
            "ctx_execute",
            {
                "language": "shell",
                "code": 'echo "opts=${NODE_OPTIONS:-unset} file=$CTX_FILE"',
                "file": "README.md",
            },
        )
        smoke.check(not env_probe["isError"], "ctx_execute env probe succeeds")
        smoke.check("opts=unset" in env_probe["text"], "ctx_execute strips NODE_OPTIONS")
        smoke.check("file=" in env_probe["text"] and "README.md" in env_probe["text"], "ctx_execute exposes CTX_FILE")

        if shutil.which("python3"):
            python_result = smoke.tool(
                "ctx_execute",
                {"language": "python", "code": "print(6 * 7)"},
            )
            smoke.check(
                not python_result["isError"] and "42" in python_result["text"],
                "ctx_execute python uses a POSIX temporary script",
            )

        failed = smoke.tool(
            "ctx_execute",
            {"language": "shell", "code": "echo before-exit; exit 3"},
        )
        smoke.check(failed["isError"] and "exit 3" in failed["text"], "ctx_execute reports a non-zero exit")
        smoke.check("before-exit" in failed["text"], "ctx_execute preserves output before a non-zero exit")

        timeout_marker = data_root / "timeout-marker.txt"
        timeout_code = f"(sleep 1; echo child > {shlex.quote(str(timeout_marker))}) & sleep 5"
        timeout_result = smoke.tool(
            "ctx_execute",
            {"language": "shell", "code": timeout_code, "timeoutMs": 300},
        )
        smoke.check(
            timeout_result["isError"] and "Timed out after 300 ms" in timeout_result["text"],
            "ctx_execute timeout returns an explicit error",
        )
        time.sleep(1.4)
        smoke.check(not timeout_marker.exists(), "ctx_execute timeout kills the whole POSIX process group")

        background_marker = data_root / "background-marker.txt"
        background_code = f"sleep 0.4; touch {shlex.quote(str(background_marker))}"
        background_result = smoke.tool(
            "ctx_execute",
            {"language": "shell", "code": background_code, "background": True},
        )
        smoke.check(
            not background_result["isError"] and "started in background, pid" in background_result["text"],
            "ctx_execute background returns a pid",
        )
        deadline = time.monotonic() + 8
        while not background_marker.exists() and time.monotonic() < deadline:
            time.sleep(0.1)
        smoke.check(background_marker.exists(), "background command keeps running after the tool returns")

        large_code = 'seq 1 12000 | sed "s/^/linuxintent /"'
        large = smoke.tool(
            "ctx_execute",
            {"language": "shell", "code": large_code, "intent": "11999"},
        )
        smoke.check(not large["isError"] and "linuxintent 11999" in large["text"], "large exec output returns the matching line")
        smoke.check("ctx_search(" in large["text"], "large exec output points to ctx_search")
        smoke.check(len(large["text"]) <= 16384, "large exec output is bounded")
        large_search = smoke.tool(
            "ctx_search",
            {
                "queries": ["11999"],
                "source": "ctx_execute:" + large_code,
                "scope": "session",
            },
            session="linux-smoke-session",
        )
        smoke.check(
            not large_search["isError"] and "linuxintent" in large_search["text"] and "11999" in large_search["text"],
            "ctx_search finds the indexed exec output by source",
        )

        batch = smoke.tool(
            "ctx_batch",
            {
                "commands": ["echo alpha-linux", "echo beta-linux"],
                "queries": ["alpha-linux", "beta-linux"],
            },
        )
        smoke.check(
            not batch["isError"] and "alpha-linux" in batch["text"] and "beta-linux" in batch["text"],
            "ctx_batch answers queries across commands",
        )

        long_process = smoke.start_tool_process(
            "ctx_execute",
            {"language": "shell", "code": "sleep 3; echo linux-long-done"},
            session="linux-long-session",
        )
        time.sleep(0.4)
        started = time.monotonic()
        stats = smoke.tool("ctx_stats", {}, timeout=10)
        stats_elapsed = time.monotonic() - started
        long_stdout = long_process.stdout.read() if long_process.stdout is not None else ""
        long_stderr = long_process.stderr.read() if long_process.stderr is not None else ""
        long_rc = long_process.wait(timeout=20)
        smoke.check(not stats["isError"], "ctx_stats succeeds while ctx_execute is running")
        smoke.check(
            stats_elapsed < 2.0,
            f"daemon remains responsive while worker runs (stats took {stats_elapsed:.2f}s)",
        )
        smoke.check(long_rc == 0, "long ctx_execute CLI exits 0")
        long_result = json.loads(long_stdout.strip())
        smoke.check(
            not long_result["isError"] and "linux-long-done" in long_result["text"],
            "worker returns long ctx_execute output",
        )
        if long_stderr:
            print(long_stderr, file=sys.stderr)

        daemon_log = data_root / "context-moon" / "logs" / "daemon.log"
        log_text = daemon_log.read_text(encoding="utf-8", errors="replace") if daemon_log.exists() else ""
        smoke.check("worker spawn failed" not in log_text, "daemon did not fall back to inline execution")

        smoke.shutdown()
        smoke.check(smoke.daemon is None, "clean shutdown completed")
        smoke.check(not any(run_dir.glob("*.sock")), "clean shutdown removes the Unix-domain socket")

        # Autostart exercises the detached POSIX spawn path.
        autostart = smoke.run(
            [
                str(BIN),
                "tool",
                "--agent",
                "dsh",
                "--name",
                "ctx_stats",
                "--session",
                "autostart-session",
                "--cwd",
                str(ROOT),
            ],
            input_text="{}",
            timeout=20,
        )
        smoke.check(autostart.returncode == 0, "CLI autostart command exits 0")
        autostart_health = smoke.wait_health()
        smoke.check(autostart_health["protocol"] == 1, "autostarted daemon is healthy")
        smoke.shutdown()

        smoke.start_daemon()
        smoke.wait_health()
        assert smoke.daemon is not None
        smoke.daemon.kill()
        smoke.daemon.wait(timeout=5)
        if smoke.daemon_log is not None:
            smoke.daemon_log.close()
        smoke.daemon = None
        smoke.daemon_log = None
        smoke.check(any(run_dir.glob("*.sock")), "killed daemon left a stale socket")

        smoke.start_daemon()
        smoke.wait_health()
        smoke.check(True, "new daemon replaces a stale Unix-domain socket")
        smoke.shutdown()

        idle_root = Path(tempfile.mkdtemp(prefix="context-moon-linux-idle-")).resolve()
        idle_env = env.copy()
        idle_env["CONTEXT_MODE_DATA_DIR"] = str(idle_root)
        idle_env["CONTEXT_MOON_IPC_KEY"] = f"linux-idle-{os.getpid()}"
        idle_env["CONTEXT_MOON_IDLE_MS"] = "400"
        idle_smoke = Smoke(idle_env, idle_root)
        idle_smoke.start_daemon()
        idle_smoke.wait_health()
        assert idle_smoke.daemon is not None
        try:
            idle_smoke.daemon.wait(timeout=5)
            idle_rc = idle_smoke.daemon.returncode
        except subprocess.TimeoutExpired:
            idle_smoke.daemon.kill()
            idle_smoke.daemon.wait(timeout=5)
            idle_rc = None
        idle_smoke.check(idle_rc == 0, "daemon exits cleanly when idle")
        if idle_smoke.daemon_log is not None:
            idle_smoke.daemon_log.close()
        idle_smoke.daemon = None
        idle_smoke.daemon_log = None
        shutil.rmtree(idle_root, ignore_errors=True)

        print(f"LINUX_SMOKE_OK passed={smoke.passed}", flush=True)
        shutil.rmtree(data_root, ignore_errors=True)
        return 0
    except Exception:
        print("LINUX_SMOKE_FAILED", file=sys.stderr, flush=True)
        try:
            if smoke.daemon is not None and smoke.daemon.poll() is None:
                smoke.run([str(RPC), "shutdown"], timeout=5)
                smoke.daemon.wait(timeout=5)
        except Exception:
            pass
        log_path = data_root / "context-moon" / "logs" / "daemon.log"
        if log_path.exists():
            print("--- daemon.log tail ---", file=sys.stderr)
            print(log_path.read_text(encoding="utf-8", errors="replace")[-8000:], file=sys.stderr)
        print(f"data root kept for diagnosis: {data_root}", file=sys.stderr, flush=True)
        raise
    finally:
        if smoke.daemon is not None and smoke.daemon.poll() is None:
            smoke.daemon.kill()
        if smoke.daemon_log is not None:
            smoke.daemon_log.close()


if __name__ == "__main__":
    sys.exit(main())
