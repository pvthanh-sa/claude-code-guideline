#!/usr/bin/env python3
"""Offload chat runner — started by chat.sh once the offload identity is in the environment.

Runs one turn of a conversation in a headless `claude -p` child, follows the child's event stream
into a readable progress log, and prints a short block for the calling session: status, the
instrument that was used, what changed on disk, and the child's final message as written.

A conversation belongs to the session that started it: the next call from the same session
resumes the same child session, so the worker keeps its own working memory between turns.
"""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid

EFFORTS = ("low", "medium", "high", "xhigh", "max")

# What the worker is told about being headless. Passed as an appended system prompt, and repeated
# inside the prompt of a forked conversation, which may keep the system prompt it was copied with.
CONTRACT = """\
You are running HEADLESS as an offloaded worker. The user typed this request in another Claude Code session; that session started you on a different account and will show the user your final message. Work exactly as you would in a normal session in this directory, with these differences:
- Nobody can answer a question or approve a command while you work. When a decision is genuinely the user's and you cannot sensibly proceed without it, stop and ask it in your final message: their answer arrives as the next message of this same conversation. Never invent a fact only the user holds. For everything else choose the sensible default, say which you chose, and carry on.
- A command that would have asked for approval is refused instead. Do not work around a refusal. Say what was refused and what it would have told you.
- Never run an action that is irreversible or reaches outside this machine: git push, opening or merging a pull request, terraform apply/destroy/import or a state change, a real ansible-playbook run (--check is fine), a deploy, sending a message. Prepare it, give the exact command, and leave it to the user.
- Do not start a background command, a monitor or a sleep loop to wait for an agent or a workflow: you are notified when it completes. A background command you start keeps this process open after your work is done; stop any you started before your final message.
- Do not run /offload or the offload scripts. You are the offloaded process.
- The user sees ONLY your final message: none of your earlier text, none of your tool output. Make it complete on its own: what you did, what you found, which files you changed, what is left or needs them.
- End the final message with exactly one line: `OFFLOAD-STATE: done`, or `OFFLOAD-STATE: needs-input` when you stopped to ask the user something, or `OFFLOAD-STATE: blocked` when something outside your control stopped the work."""

FORK_PREAMBLE = """\
[offload] You are a COPY of the conversation above, started headless on another account to carry out the request below. The last things above are the /offload skill and the tool call that launched you. That launch is finished business: do not run /offload or the offload scripts, and do not wait for that call's result. Everything else above is your context.

{contract}

The request:

"""

# Verbs the contract forbids, refused by the CLI as well. A list, not a proof: it stops a slip.
# The project's own deny rules and the auto-mode check apply on top, exactly as they do inline.
DENY = [
    "Bash(git push:*)", "Bash(git -C * push*)",
    "Bash(gh pr create:*)", "Bash(gh pr merge:*)", "Bash(gh pr close:*)", "Bash(gh release:*)",
    "Bash(terraform apply:*)", "Bash(terraform destroy:*)", "Bash(terraform import:*)",
    "Bash(terraform taint:*)", "Bash(terraform untaint:*)", "Bash(terraform force-unlock:*)",
    "Bash(terraform * apply*)", "Bash(terraform * destroy*)", "Bash(terraform * import*)",
    "Bash(terraform * force-unlock*)",
    "Bash(terraform state mv:*)", "Bash(terraform state rm:*)", "Bash(terraform state push:*)",
    "Bash(terraform * state mv*)", "Bash(terraform * state rm*)", "Bash(terraform * state push*)",
    "Bash(terraform workspace delete:*)",
    # Tools whose effect belongs to the ACCOUNT, not the machine: on the offload token they would
    # publish, notify or share as that account, where the user never sees it.
    "Artifact", "ArtifactComments", "ArtifactData", "DesignSync", "PushNotification",
    "RemoteTrigger", "PublishPlugin", "ShareOnboardingGuide",
]

# Variables a Claude Code session sets for the commands it runs. Left in place, the worker would
# start as a nested child of the calling session, holding that session's id and its messaging
# socket token; without them it starts as a top-level session, like one typed in a terminal.
PARENT_SESSION_VARS = (
    "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_SESSION_ATTENDED",
    "CLAUDE_PID", "CLAUDE_EFFORT", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_EXECPATH",
    "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_INVOKED_SKILLS",
    "AI_AGENT", "TRACEPARENT",
)

# Launch flags of the calling session that decide what it can see. The worker gets the same ones.
INHERIT_MULTI = ("--mcp-config", "--add-dir")
INHERIT_ONE = ("--plugin-dir", "--settings", "--setting-sources")
INHERIT_BOOL = ("--strict-mcp-config",)

STATE_LINE = re.compile(r"^[`*\s]*OFFLOAD-STATE:\s*(done|needs-input|blocked)[`*\s.]*$", re.I)
SLASH_COMMAND = re.compile(r"^/[A-Za-z][\w:.-]*(\s|$)")  # "/infra-review env", not "/home/x.log"
UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I)


def die(msg, code=2):
    print(f"offload: {msg}", file=sys.stderr)
    sys.exit(code)


def dur(seconds):
    seconds = int(seconds)
    return f"{seconds // 60}m{seconds % 60:02d}s" if seconds >= 60 else f"{seconds}s"


def kilo(n):
    return f"{n / 1000:.1f}k" if n >= 1000 else str(n)


def one_line(text, limit):
    text = " ".join(str(text).split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def state_root():
    base = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    return os.environ.get("CLAUDE_OFFLOAD_STATE_DIR") or os.path.join(base, "claude-offload")


def profile_in_use(path):
    """A Chromium profile is held while its SingletonLock points at a live `<host>-<pid>`."""
    try:
        target = os.readlink(os.path.join(path, "SingletonLock"))
        os.kill(int(target.rsplit("-", 1)[1]), 0)
        return True
    except (OSError, ValueError, IndexError):
        return False


def browser_profile(project):
    """Playwright MCP settings for the worker, and one line saying what its browser got.

    Playwright MCP keeps one persistent profile per working directory,
    `ms-playwright-mcp/mcp-<browser>-<sha256(cwd)[:7]>`, and a profile opens in one browser at a
    time. The worker runs in the calling session's directory, so by default it would open the very
    profile that session's browser may hold, and fail with "Browser is already in use". The worker
    therefore gets a profile of its own per directory, refreshed before every turn from the most
    recently used session profile of that directory, so the sites the user is logged in to stay
    logged in. When even that one is held (a second worker in the same directory), the worker's
    browser runs isolated, with no stored logins.
    """
    cache = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
    root = os.path.join(cache, "ms-playwright-mcp")
    token = hashlib.sha256(project.encode()).hexdigest()[:7]
    own = os.path.join(root, f"offload-{token}")
    if profile_in_use(own):
        return {"PLAYWRIGHT_MCP_ISOLATED": "true"}, \
            "isolated — another worker holds this directory's worker profile; no stored logins"
    sources = sorted((os.path.join(root, d) for d in os.listdir(root) if d.startswith("mcp-") and d.endswith(f"-{token}"))
                     if os.path.isdir(root) else [], key=os.path.getmtime, reverse=True)
    if not sources:
        return {"PLAYWRIGHT_MCP_USER_DATA_DIR": own}, f"own profile {own} (no session profile to copy logins from)"
    staging = f"{own}.tmp-{os.getpid()}"
    try:
        shutil.copytree(sources[0], staging, symlinks=True, ignore=shutil.ignore_patterns(
            "Singleton*", "Cache", "Code Cache", "GPUCache", "GrShaderCache", "ShaderCache",
            "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "component_crx_cache"))
    except shutil.Error:
        pass  # a file the running browser replaced mid-copy; the rest of the profile is usable
    except OSError as e:
        shutil.rmtree(staging, ignore_errors=True)
        return {"PLAYWRIGHT_MCP_ISOLATED": "true"}, f"isolated — could not copy {sources[0]}: {e.strerror}"
    shutil.rmtree(own, ignore_errors=True)
    os.rename(staging, own)
    return {"PLAYWRIGHT_MCP_USER_DATA_DIR": own}, \
        f"own profile {own}, logins copied from {os.path.basename(sources[0])}"


def child_env(extra=None):
    env = {k: v for k, v in os.environ.items() if k not in PARENT_SESSION_VARS}
    env.update(extra or {})
    env["CLAUDE_OFFLOAD_CHILD"] = "1"
    # claude.ai connectors (Slack, Gmail, ClickUp, Docs …) come with the account. On the offload
    # token they would be that account's connectors, acting as that account.
    env["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
    # In print mode the CLI gives up on background work (a workflow, an agent) after ten idle
    # minutes and drops the partial result. The wall-clock limit bounds a run instead.
    env["CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS"] = "0"
    return env


def workflow_dirs(inherited, project):
    """Read access to the user-level workflow scripts: (`--add-dir` flags, deny rules).

    Skills such as /infra-review run `~/.claude/workflows/<name>.js`. Outside the working directory
    the worker's tools refuse that path, and the skill falls back to pasting the whole script
    inline. The directory and the targets of its symlinked scripts are added, because either path
    may be the one the tool checks. `--add-dir` grants writing too, so writing is denied again,
    except inside the project itself, where the worker may be asked to edit those very scripts.
    """
    home = os.path.realpath(os.path.expanduser("~"))
    root = os.path.join(home, ".claude", "workflows")
    if not os.path.isdir(root):
        return [], []
    scripts = [os.path.join(root, f) for f in sorted(os.listdir(root)) if f.endswith(".js")]
    dirs = [root] + [os.path.dirname(os.path.realpath(f)) for f in scripts if os.path.isfile(f)]
    # A project that contains ~/.claude ($HOME itself) is no reason to open the scripts for writing.
    at_home = os.path.join(home, ".claude", "").startswith(os.path.join(project, ""))
    seen, flags, deny = set(inherited), [], []
    for d in dirs:
        # A script linked from a broad directory must not open that directory: nothing that is or
        # contains ~/.claude, and nothing that holds a .claude of its own.
        too_broad = os.path.join(home, ".claude", "").startswith(os.path.join(d, "")) \
            or os.path.isdir(os.path.join(d, ".claude"))
        if d in seen or too_broad:
            continue
        seen.add(d)
        flags += ["--add-dir", d]
        if at_home or not os.path.join(d, "").startswith(os.path.join(project, "")):
            deny.append(f"Edit(/{d}/**)")  # `//abs/path` is the absolute form; covers Write too
    return flags, deny


def parent_launch():
    """The calling session's directory and the launch flags that decide what it can see."""
    pid = os.environ.get("CLAUDE_PID", "")
    if not pid.isdigit():
        return None, []
    try:
        cwd = os.readlink(f"/proc/{pid}/cwd")
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            argv = f.read().decode("utf-8", "replace").split("\0")
    except OSError:
        return None, []

    def absolute(value):
        return value if value.lstrip().startswith("{") or os.path.isabs(value) else os.path.join(cwd, value)

    flags, i = [], 1
    while i < len(argv):
        name, eq, value = argv[i].partition("=")
        i += 1
        if name in INHERIT_BOOL:
            flags.append(name)
        elif name in INHERIT_MULTI + INHERIT_ONE:
            values = [value] if eq else []
            while not eq and i < len(argv) and argv[i] and not argv[i].startswith("-"):
                values.append(argv[i])
                i += 1
                if name in INHERIT_ONE:
                    break
            for v in values:
                flags += [name, v if name == "--setting-sources" else absolute(v)]
    return cwd, flags


# ── What changed on disk ──────────────────────────────────────────────────────────────────────
def file_hash(path):
    try:
        st = os.lstat(path)
        if st.st_size > 8 * 1024 * 1024 or not os.path.isfile(path):
            return f"{st.st_size}:{st.st_mtime_ns}"
        with open(path, "rb") as f:
            return hashlib.sha1(f.read()).hexdigest()
    except OSError:
        return "absent"


def snapshot(project):
    """HEAD plus a content hash of every file git reports as changed or untracked."""
    def git(*args):
        return subprocess.run(["git", "-C", project, *args], capture_output=True)

    status = git("status", "--porcelain=v1", "-z", "-uall")
    if status.returncode != 0:
        return None
    files, entries, i = {}, status.stdout.decode("utf-8", "replace").split("\0"), 0
    while i < len(entries):
        entry = entries[i]
        i += 1
        if len(entry) < 4:
            continue
        code, path = entry[:2], entry[3:]
        if code[0] in "RC":
            i += 1  # the following entry is the rename's source path
        files[path] = (code.strip() or "?", file_hash(os.path.join(project, path)))
    return {"head": git("rev-parse", "HEAD").stdout.decode().strip(), "files": files}


def disk_changes(project, before, after):
    if before is None or after is None:
        return None
    lines = []
    if before["head"] != after["head"] and before["head"] and after["head"]:
        log = subprocess.run(
            ["git", "-C", project, "log", "--oneline", f"{before['head']}..{after['head']}"],
            capture_output=True, text=True).stdout.strip().splitlines()
        lines.append(f"{len(log)} new commit(s): " + "; ".join(one_line(l, 70) for l in log[:5]))
    touched = [f"{code} {path}" for path, (code, digest) in sorted(after["files"].items())
               if path not in before["files"] or before["files"][path][1] != digest]
    settled = [path for path in sorted(before["files"]) if path not in after["files"]]
    if touched:
        lines.append(f"{len(touched)} file(s) written: " + " · ".join(touched[:15])
                     + (f" · +{len(touched) - 15} more" if len(touched) > 15 else ""))
    if settled:
        lines.append(f"{len(settled)} file(s) no longer differ from HEAD (committed or reverted): "
                     + " · ".join(settled[:10]) + (" · …" if len(settled) > 10 else ""))
    return lines or ["nothing"]


# ── The child's event stream ──────────────────────────────────────────────────────────────────
def tool_brief(name, inp):
    inp = inp if isinstance(inp, dict) else {}
    for key in ("command", "file_path", "pattern", "description", "skill", "name", "url", "query", "prompt"):
        if inp.get(key):
            return f"{name}: {one_line(inp[key], 150)}"
    return f"{name}: {one_line(json.dumps(inp, ensure_ascii=False), 150)}" if inp else name


def follow(proc, jsonl, log):
    """Copy the raw stream to `jsonl`, a readable trace to `log`; return the init and result events."""
    seen = {"init": None, "result": None, "tools": 0}
    for raw in proc.stdout:
        jsonl.write(raw)
        jsonl.flush()
        try:
            ev = json.loads(raw)
        except ValueError:
            log(one_line(raw.decode("utf-8", "replace"), 300))
            continue
        kind, sub = ev.get("type"), ev.get("subtype")
        if kind == "system" and sub == "init":
            seen["init"] = ev
            log(f"started · session {ev.get('session_id')} · model {ev.get('model')} · "
                f"permission mode {ev.get('permissionMode')}")
        elif kind == "system" and sub == "api_retry":
            log(f"api retry {ev.get('attempt')} — {ev.get('error_status')} {ev.get('error')}")
        elif kind == "assistant" and not ev.get("parent_tool_use_id"):
            for block in (ev.get("message") or {}).get("content") or []:
                if block.get("type") == "text" and block.get("text", "").strip():
                    log("says: " + one_line(block["text"], 200))
                elif block.get("type") == "tool_use":
                    seen["tools"] += 1
                    log("→ " + tool_brief(block.get("name"), block.get("input")))
        elif kind == "user" and not ev.get("parent_tool_use_id"):
            content = (ev.get("message") or {}).get("content")
            for block in content if isinstance(content, list) else []:
                if isinstance(block, dict) and block.get("type") == "tool_result" and block.get("is_error"):
                    log("  ✗ " + one_line(json.dumps(block.get("content"), ensure_ascii=False), 200))
        elif kind == "result":
            seen["result"] = ev
    return seen


def die_with_parent():
    """Runs in the worker before exec: the kernel sends it SIGTERM when the launcher dies.

    The launcher stops the worker itself on SIGTERM/SIGINT/SIGHUP. This covers the one signal it
    cannot catch, SIGKILL, so a killed launcher never leaves a worker spending the account unseen.
    """
    try:
        import ctypes
        ctypes.CDLL("libc.so.6", use_errno=True).prctl(1, signal.SIGTERM)  # 1 = PR_SET_PDEATHSIG
    except (OSError, AttributeError):
        pass


def run_child(cmd, cwd, request_path, base, timeout, extra_env=None):
    """Run one headless turn. Returns (rc, elapsed, seen, flags)."""
    flags = {"timed_out": False, "interrupted": False}
    start = time.time()
    logf = open(base + ".log", "a", buffering=1, encoding="utf-8")

    def log(text):
        try:
            logf.write(f"[{dur(time.time() - start):>7}] {text}\n")
        except ValueError:
            pass  # the heartbeat thread can lose the race with the log being closed

    with open(request_path, "rb") as stdin, open(base + ".jsonl", "wb") as jsonl, \
         open(base + ".log", "ab") as errlog:
        proc = subprocess.Popen(cmd, cwd=cwd, stdin=stdin, stdout=subprocess.PIPE,
                                stderr=errlog, env=child_env(extra_env), preexec_fn=die_with_parent)

        def stop(reason):
            flags[reason] = True
            log(f"stopping the worker ({reason.replace('_', ' ')})")
            for sig, grace in ((signal.SIGINT, 45), (signal.SIGKILL, 0)):
                if proc.poll() is None:
                    proc.send_signal(sig)
                    try:
                        proc.wait(timeout=grace or None)
                    except subprocess.TimeoutExpired:
                        pass

        # Stopping this launcher must stop the worker, or it goes on spending the account unseen.
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(sig, lambda *_: threading.Thread(target=stop, args=("interrupted",)).start())
        timer = threading.Timer(timeout, stop, args=("timed_out",))
        timer.daemon = True
        timer.start()

        # `claude -p` says nothing while it thinks. A beat in the log keeps a worker that is still
        # working distinguishable from one that is wedged.
        def heartbeat():
            while proc.poll() is None:
                time.sleep(60)
                if proc.poll() is None:
                    log("still running")
        threading.Thread(target=heartbeat, daemon=True).start()

        seen = follow(proc, jsonl, log)
        rc = proc.wait()
        timer.cancel()
    logf.close()
    return rc, time.time() - start, seen, flags


# ── Conversation state ────────────────────────────────────────────────────────────────────────
def state_path(parent, project):
    key = parent or "manual-" + hashlib.sha1(project.encode()).hexdigest()[:12]
    return os.path.join(state_root(), "chat", f"{key}.json")


def load_state(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def save_state(path, state):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=1)
    os.replace(tmp, path)


def take_lock(path):
    """One turn at a time per conversation: two workers resuming one session would interleave."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    handle = open(path + ".lock", "a+", encoding="utf-8")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        handle.seek(0)
        holder = handle.read().strip() or "another launcher"
        handle.close()
        return None, holder
    handle.seek(0)
    handle.truncate()
    handle.write(f"pid {os.getpid()}, started {datetime.datetime.now():%H:%M:%S}\n")
    handle.flush()
    return handle, None


# ── Commands ──────────────────────────────────────────────────────────────────────────────────
def instrument_flags(model, effort):
    return (["--model", model] if model else []) + (["--effort", effort] if effort else [])


def cmd_check(args):
    """Is the token accepted, and can that account use the requested model at that effort?"""
    cmd = ["claude", "-p", "Reply with exactly: OK", "--output-format", "json",
           *instrument_flags(args.model, args.effort)]
    start = time.time()
    with tempfile.TemporaryDirectory(prefix="offload-check.") as empty:
        try:
            run = subprocess.run(cmd, cwd=empty, stdin=subprocess.DEVNULL, capture_output=True,
                                 text=True, timeout=240, env=child_env())
        except subprocess.TimeoutExpired:
            print("== offload check — FAILED: no answer within 240s")
            return 1
    try:
        res = json.loads(run.stdout)
        res = res[-1] if isinstance(res, list) else res
    except ValueError:
        res = {"is_error": True, "result": (run.stdout or run.stderr).strip()[:400]}
    mode = oct(os.stat(args.envfile).st_mode & 0o777)[2:]
    asked = f"model {args.model or 'default'} · effort {args.effort or 'default'}"
    if run.returncode != 0 or res.get("is_error"):
        print(f"== offload check — FAILED ({asked})")
        print(f"token file: {args.envfile} (mode {mode}) — present and well-formed")
        print(f"the account answered: {one_line(res.get('result') or 'no result', 300)}")
        print(failure_hint(res))
        return 1
    used = ", ".join((res.get("modelUsage") or {}).keys()) or "unknown"
    print(f"== offload check — OK in {dur(time.time() - start)}")
    print(f"token file: {args.envfile} (mode {mode})")
    print(f"token accepted · asked for {asked} · answered by {used}")
    return 0


def cmd_status(args, project, parent):
    """Everything the skill needs before it decides anything. Local only: spends nothing."""
    path = state_path(parent, project)
    state = load_state(path)
    mode = oct(os.stat(args.envfile).st_mode & 0o777)[2:]
    here_effort = os.environ.get("CLAUDE_EFFORT")
    print("== offload status")
    print(f"token file: {args.envfile} (mode {mode}) — present and well-formed; "
          "--check proves the token itself")
    print(f"this session: effort {here_effort if here_effort in EFFORTS else 'unknown'} · started in {project}")
    if not state or state.get("project") != project:
        print("conversation: none — the next request starts one")
        return 0
    lock, holder = take_lock(path)
    print(f"conversation: {(state.get('child') or '')[:8] or 'armed, no turn yet'} · {state.get('turns', 0)} turn(s) · "
          f"model {state.get('model') or 'default'} · effort {state.get('effort') or 'default'} · "
          + (f"a turn is running ({holder})" if lock is None else "idle"))
    print(f"last answer: {state.get('last_answer')}")
    return 0


def cmd_arm(args, project, parent):
    """Relay mode is on but nothing has been sent yet: record the choice so it shows."""
    path = state_path(parent, project)
    state = load_state(path)
    if state and state.get("child") and state.get("project") == project:
        print(f"== offload: conversation {state['child'][:8]} already exists; nothing to arm")
        return 0
    save_state(path, {"child": None, "project": project, "model": args.model, "effort": args.effort,
                      "turns": 0, "last_answer": None,
                      "updated": datetime.datetime.now().isoformat(timespec="seconds")})
    print(f"== offload: armed · model {args.model or 'default'} · effort {args.effort or 'default'}")
    return 0


def cmd_end(project, parent):
    path = state_path(parent, project)
    state = load_state(path)
    lock, holder = take_lock(path)
    if lock is None:
        die(f"a turn is still running ({holder}) — let it finish, or stop it, before ending the conversation")
    if not state:
        print("== offload: no conversation to end")
        return 0
    os.remove(path)
    print(f"== offload: conversation {(state.get('child') or 'armed')[:8]} ended after {state.get('turns', 0)} turn(s); "
          "the next request starts a new one. Its transcript stays in ~/.claude/projects.")
    return 0


def failure_hint(res):
    status = res.get("api_error_status")
    if status == 401:
        return ("fix: the token is expired or revoked. Signed in as the offload account, run "
                "`claude setup-token` and put the new value in the token file.")
    if status in (403, 404):
        return "fix: that account may not have this model. Try another --model."
    if status == 429:
        return "that account is rate-limited or out of usage for now. It says when it resets; nothing here can change that."
    return "nothing was run on this session's account."


def cmd_turn(args, project, parent, parent_cwd, inherited):
    request = "" if sys.stdin.isatty() else sys.stdin.read().strip()
    if not request:
        die("no request on stdin — pass it as a here-document (see chat.sh --help)")

    spath = state_path(parent, project)
    lock, holder = take_lock(spath)
    if lock is None:
        die("the previous turn of this conversation is still running "
            f"({holder}). Wait for its answer, then send this one.")
    state = load_state(spath)
    if args.fork:
        if not parent:
            die("--fork needs the calling session's id (CLAUDE_CODE_SESSION_ID, or --parent)")
        # A session is found by id only from the directory it was started in.
        if parent_cwd and project != os.path.realpath(parent_cwd):
            die(f"--fork runs in the directory the calling session was started in ({parent_cwd}); drop --project")
        # A slash command runs only when it is the first thing in the prompt; a fork puts its
        # preamble first, so the worker would read the command as text and could not run it.
        if SLASH_COMMAND.match(request):
            die("a slash command cannot open a forked conversation: send it with --new, or in the "
                "continued conversation (send a hand-off note as its own turn first)")
        mode = "fork"
    elif args.new or not state or state.get("project") != project or not state.get("child"):
        mode = "new"
    else:
        mode = "continue"

    here_effort = os.environ.get("CLAUDE_EFFORT") if os.environ.get("CLAUDE_EFFORT") in EFFORTS else None
    # An armed conversation (relay on, no turn yet) carries the model and effort the user picked.
    armed = state if state and not state.get("child") and state.get("project") == project else {}
    model = args.model or (state.get("model") if mode == "continue" else armed.get("model"))
    effort = args.effort or (state.get("effort") if mode == "continue" else armed.get("effort") or here_effort)
    sid = state["child"] if mode == "continue" else str(uuid.uuid4())
    turn = state.get("turns", 0) + 1 if mode == "continue" else 1

    out_dir = os.path.join(state_root(), os.path.basename(project) or "root")
    os.makedirs(out_dir, exist_ok=True)
    base = os.path.join(out_dir, f"chat-{datetime.datetime.now():%Y%m%d-%H%M%S}-{sid[:8]}-t{turn:02d}")
    prompt = (FORK_PREAMBLE.format(contract=CONTRACT) if mode == "fork" else "") + request
    with open(base + ".request.md", "w", encoding="utf-8") as f:
        f.write(prompt + "\n")

    cmd = ["claude", "-p", "--output-format", "stream-json", "--verbose",
           "--permission-mode", "auto", "--permission-prompts", "none",
           "--append-system-prompt", CONTRACT, *instrument_flags(model, effort)]
    if mode == "new":
        cmd += ["--session-id", sid]
    elif mode == "continue":
        cmd += ["--resume", sid]
    else:
        cmd += ["--resume", parent, "--fork-session", "--session-id", sid]
    workflow_flags, workflow_deny = workflow_dirs(inherited, project)
    cmd += inherited + workflow_flags
    if args.allow:
        cmd += ["--allowedTools", *args.allow]
    cmd += ["--disallowedTools", *DENY, *workflow_deny]

    print(f"==> offload: {mode} conversation {sid[:8]} (turn {turn}) in {project}", file=sys.stderr)
    print(f"==> offload: follow it with: tail -f {base}.log", file=sys.stderr)

    browser_env, browser_note = browser_profile(project)
    before = snapshot(project)
    rc, elapsed, seen, flags = run_child(cmd, project, base + ".request.md", base, args.timeout, browser_env)
    after = snapshot(project)
    init, res = seen["init"] or {}, seen["result"]

    # ── Verdict ──
    text = (res or {}).get("result") or ""
    marker = None
    lines = text.rstrip().splitlines()
    if lines and STATE_LINE.match(lines[-1]):
        marker = STATE_LINE.match(lines[-1]).group(1).lower()
        text = "\n".join(lines[:-1]).rstrip()
    failed = True
    if flags["timed_out"]:
        status = f"TIMED OUT after {dur(args.timeout)} — the worker was stopped; what it finished is on disk"
    elif flags["interrupted"]:
        status = "INTERRUPTED — the launcher was stopped, and the worker with it"
    elif res is None:
        status = f"FAILED (exit {rc}) — the worker ended without a result"
    elif res.get("is_error") or res.get("subtype") not in (None, "success"):
        status = f"FAILED — {one_line(text or res.get('subtype') or 'error', 200)}"
    else:
        failed = False
        status = {"done": "DONE", "needs-input": "NEEDS YOUR ANSWER", "blocked": "BLOCKED",
                  None: "DONE (the worker left no state line — read the answer for what it is)"}[marker]

    if res is not None and not res.get("is_error"):
        with open(base + ".md", "w", encoding="utf-8") as f:
            f.write(text + "\n")
        save_state(spath, {
            "child": res.get("session_id") or init.get("session_id") or sid,
            "project": project, "model": model, "resolved_model": init.get("model"), "effort": effort, "turns": turn,
            "forked_from": parent if mode == "fork" else (state or {}).get("forked_from") if mode == "continue" else None,
            "last_answer": base + ".md",
            "updated": datetime.datetime.now().isoformat(timespec="seconds"),
        })

    # ── The block the calling session reads ──
    res = res or {}
    print(f"== offload: {status}")
    print(f"conversation {sid[:8]} · turn {turn} ({mode}) · {dur(elapsed)} · {seen['tools']} tool call(s)")
    # On a resumed session `modelUsage`, `total_cost_usd` and `duration_api_ms` add up every turn
    # so far; this turn's own share is `model_usage_since_last_result`.
    usage = res.get("model_usage_since_last_result") or res.get("modelUsage") or {}
    print(f"account: the token in {args.envfile} · model {init.get('model') or ', '.join(usage) or '?'}"
          f" (asked: {model or 'default'}) · effort {effort or 'default'}")
    if usage:
        tin = sum(u.get("inputTokens", 0) + u.get("cacheReadInputTokens", 0)
                  + u.get("cacheCreationInputTokens", 0) for u in usage.values())
        cached = sum(u.get("cacheReadInputTokens", 0) for u in usage.values())
        tout = sum(u.get("outputTokens", 0) for u in usage.values())
        cost = sum(u.get("costUSD", 0) for u in usage.values())
        print(f"this turn on that account: {kilo(tin)} tokens in ({kilo(cached)} from cache) · {kilo(tout)} out · "
              f"estimate ${cost:.2f} (client-side, not a bill)")
    if inherited:
        print("launch flags taken from this session: " + " ".join(inherited))
    if any("playwright" in str(s.get("name")).lower() for s in init.get("mcp_servers") or []):
        print(f"browser (Playwright MCP): {browser_note}")
    down = [s.get("name") for s in init.get("mcp_servers") or [] if s.get("status") != "connected"]
    if down:
        print(f"MCP servers the worker did NOT have: {', '.join(map(str, down))}")
    denials = res.get("permission_denials") or []
    print("refused commands: " + ("none" if not denials else f"{len(denials)} — " + "; ".join(
        one_line(f"{d.get('tool_name')} {(d.get('tool_input') or {}).get('command') or d.get('tool_input')}", 110)
        for d in denials[:8])))
    changes = disk_changes(project, before, after)
    if changes is None:
        print("changed on disk: not tracked — the project is not a git repository")
    else:
        print("changed on disk: " + changes[0])
        for extra in changes[1:]:
            print("                 " + extra)

    if failed:
        if res:
            print(failure_hint(res))
        if not res or flags["timed_out"]:
            tail = open(base + ".log", encoding="utf-8", errors="replace").read().strip().splitlines()[-6:]
            print("last lines of the log:")
            print("\n".join("  " + l for l in tail) or "  (empty)")
        if mode == "continue" and not res:
            print("if the earlier conversation can no longer be resumed, run again with --new")
    if text and not res.get("is_error"):
        cap = int(os.environ.get("OFFLOAD_CHAT_ANSWER_CHARS", "16000"))
        print("---- the worker's answer, as written ----")
        print(text if len(text) <= cap else text[:cap].rstrip()
              + f"\n[… cut at {cap} characters — the rest is in {base}.md]")
        print("---- end of the answer ----")
    print(f"files: answer {base}.md · trace {base}.log · raw {base}.jsonl")
    return 1 if failed else 0


def main():
    # Requests, answers and traces can hold whatever the worker read: owner-only.
    os.umask(0o077)
    p = argparse.ArgumentParser(prog="chat.sh", description="Run one request on the offload account.")
    p.add_argument("--envfile", required=True, help=argparse.SUPPRESS)
    p.add_argument("--model", help="model for the worker; default: a new chat's default, or the conversation's own")
    p.add_argument("--effort", choices=EFFORTS, help="effort for the worker; same defaulting as --model")
    p.add_argument("--new", action="store_true", help="start a new conversation instead of continuing")
    p.add_argument("--fork", action="store_true", help="start the worker as a copy of the calling session's conversation")
    p.add_argument("--parent", help="calling session id (default: $CLAUDE_CODE_SESSION_ID)")
    p.add_argument("--project", help="directory the worker runs in (default: the current one)")
    p.add_argument("--timeout", type=int, default=int(os.environ.get("OFFLOAD_CHAT_TIMEOUT_SECONDS", "10800")),
                   help="wall-clock limit in seconds (default 10800)")
    p.add_argument("--allow", action="append", default=[], metavar="RULE",
                   help="pre-approve a permission rule for this turn, e.g. 'Bash(make test:*)'")
    p.add_argument("--check", action="store_true", help="verify the token and the instrument; run nothing")
    p.add_argument("--status", action="store_true", help="show the conversation this session would continue")
    p.add_argument("--arm", action="store_true", help="record that relay mode is on before the first request (shown by the status line)")
    p.add_argument("--end", action="store_true", help="forget this session's conversation; the next request starts anew")
    args = p.parse_args()

    # "Here" is where the calling session was started, not wherever its shell has wandered since:
    # that is the directory whose CLAUDE.md, settings, skills and memory the session loaded.
    parent_cwd, inherited = parent_launch()
    project = os.path.realpath(args.project or parent_cwd or os.getcwd())
    if not os.path.isdir(project):
        die(f"project directory not found: {project}")
    parent = args.parent or os.environ.get("CLAUDE_CODE_SESSION_ID") or None
    if parent and not UUID.match(parent):
        die(f"not a session id: {parent}")
    if args.check:
        return cmd_check(args)
    if args.status:
        return cmd_status(args, project, parent)
    if args.arm:
        return cmd_arm(args, project, parent)
    if args.end:
        return cmd_end(project, parent)
    return cmd_turn(args, project, parent, parent_cwd, inherited)


if __name__ == "__main__":
    sys.exit(main())
