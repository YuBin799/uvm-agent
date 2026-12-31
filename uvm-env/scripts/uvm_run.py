#!/usr/bin/env python3
"""UVM run/evidence driver for the uvm-env skill.

Self-contained: no dependency on other skills' wrappers, no sentinel string.
Pass criterion is UVM-native:

    pass  <=>  process ended normally (rc == 0, no timeout)
               AND UVM report summary was found
               AND UVM_ERROR == 0 AND UVM_FATAL == 0

A log that prints "ALL CHECKS PASSED" but reports UVM_ERROR > 0 still FAILS.
A log with UVM_ERROR == 0 but no report summary (killed / hung / crashed) FAILS.

Subcommands
-----------
    build    run the compile/elaborate command, rc-based
    run      run one test (optionally one seed), then judge by UVM summary
    check    judge an existing log file (CI reuse, no re-run)
    regress  run a matrix of tests x seeds and aggregate

Exit codes: 0 pass / 1 fail / 2 no tool or no command (TOOL=none, never "pass").

Usage
-----
    uvm_run.py build   --cmd "make build"
    uvm_run.py run     --cmd "make sim TEST={test} SEED={seed}" --test smoke --seed 1
    uvm_run.py check   --log build/uvm/logs/smoke_1.log [--json]
    uvm_run.py regress --cmd "make sim TEST={test} SEED={seed}" \
                       --tests smoke,rw --seeds 1,7,13 [--timeout 3600]

``--cmd`` is executed by the platform default shell; pass ``--shell bash`` when the
command uses POSIX syntax on Windows. Placeholders ``{test}`` / ``{seed}`` are substituted. If absent, the
same values are exported as ``UVM_TEST_NAME`` / ``UVM_SEED`` so Makefiles can
pick them up. Logs go to ``--log-dir`` (default: build/uvm/logs).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

# "UVM_ERROR :    3" / "UVM_ERROR : 3" / "UVM_ERROR:3" / "UVM_FATAL : 0"
SUMMARY_RE = {
    "error": re.compile(r"^.*?\bUVM_ERROR\s*:\s*(\d+)", re.MULTILINE),
    "fatal": re.compile(r"^.*?\bUVM_FATAL\s*:\s*(\d+)", re.MULTILINE),
    "warning": re.compile(r"^.*?\bUVM_WARNING\s*:\s*(\d+)", re.MULTILINE),
}
# Lines that look like a summary print but are actually the per-message log lines
# (e.g. "UVM_ERROR @ 0: ... [ID] msg"). Those never carry " : <digits>" alone.
TIMEOUT_HINT = re.compile(r"\b(timeout|TIMEOUT|Watchdog|HUNG)\b")


def find_log_summary(text: str) -> dict | None:
    """Return {error, fatal, warning} from the UVM report summary, or None."""
    out = {}
    for key, rx in SUMMARY_RE.items():
        hits = rx.findall(text)
        if hits:
            out[key] = int(hits[-1])  # last occurrence = final summary
    if "error" not in out and "fatal" not in out:
        return None
    out.setdefault("error", 0)
    out.setdefault("fatal", 0)
    return out


def judge(text: str) -> tuple[bool, list[str]]:
    """Judge a finished simulation log."""
    reasons: list[str] = []
    summary = find_log_summary(text)
    if summary is None:
        return False, ["未找到 UVM report summary（仿真未正常结束 / 被 kill / 崩溃）"]
    if summary["error"] > 0:
        reasons.append(f"UVM_ERROR = {summary['error']}")
    if summary["fatal"] > 0:
        reasons.append(f"UVM_FATAL = {summary['fatal']}")
    if reasons:
        return False, reasons
    return True, [f"UVM_ERROR = 0, UVM_FATAL = 0 (warnings: {summary.get('warning', 0)})"]


def _decode(raw: bytes | str | None) -> str:
    """Decode tool output robustly (utf-8 -> locale -> gbk -> latin-1, never raise)."""
    if raw is None:
        return ""
    if isinstance(raw, str):
        return raw
    for enc in ("utf-8", sys.getfilesystemencoding() or "", "gbk", "latin-1"):
        if not enc:
            continue
        try:
            return raw.decode(enc)
        except (UnicodeDecodeError, LookupError):
            continue
    return raw.decode("latin-1", "replace")


def run_cmd(cmd: str, cwd: Path, timeout: int, shell: str | None = None) -> tuple[int | None, str, str]:
    """Run cmd; return (rc, stdout+stderr, note). rc None means timeout/not-run.

    ``shell`` selects the interpreter explicitly (e.g. "bash" for POSIX syntax on
    Windows); default is the platform default (cmd.exe on Windows).
    """
    env = dict(os.environ)
    if shell:
        exe = shutil.which(shell) or shell
        if not os.path.exists(exe):
            return None, "", f"TOOL=none: 找不到解释器 {shell}（可用 --shell 传完整路径）"
        # 显式构造调用式：cmd.exe 用 /c，其余（bash/sh/zsh）用 -c。
        # 不能依赖 shell=True + executable：Windows 下 Python 会硬拼 /c。
        flag = "/c" if os.path.basename(exe).lower().startswith("cmd") else "-c"
        argv, use_shell = [exe, flag, cmd], False
    else:
        argv, use_shell = cmd, True
    try:
        proc = subprocess.run(
            argv, shell=use_shell, cwd=str(cwd), timeout=timeout,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env,
        )
        return proc.returncode, _decode(proc.stdout), ""
    except subprocess.TimeoutExpired as exc:
        return None, _decode(exc.stdout), f"TIMEOUT after {timeout}s"
    except FileNotFoundError as exc:
        return None, "", f"TOOL=none: {exc}"


def write_log(log_dir: Path, name: str, text: str) -> Path:
    log_dir.mkdir(parents=True, exist_ok=True)
    path = log_dir / f"{name}.log"
    path.write_text(text, encoding="utf-8", errors="replace")
    return path


def emit(result: dict, as_json: bool, log_path: Path | None) -> int:
    if as_json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        head = "PASS" if result["ok"] else "FAIL"
        print(f"[{head}] {result.get('label', '')}".rstrip())
        for r in result.get("reasons", []):
            print(f"  - {r}")
        for k in ("tool", "rc", "test", "seed"):
            if result.get(k) not in (None, ""):
                print(f"  {k} = {result[k]}")
        if log_path:
            print(f"  log = {log_path}")
    if result.get("tool") == "none":
        return 2
    return 0 if result["ok"] else 1


def cmd_build(args) -> int:
    if not args.cmd:
        return emit({"ok": False, "tool": "none", "reasons": ["TOOL=none: 未提供 --cmd"]}, args.json, None)
    rc, out, note = run_cmd(args.cmd, Path.cwd(), args.timeout, args.shell)
    log_path = write_log(Path(args.log_dir), args.name or "build", out)
    ok = rc == 0 and not note
    reasons = [note] if note else ([f"rc = {rc}"] if rc != 0 else ["编译/elaborate 0 error"])
    tool = "none" if note.startswith("TOOL=none") else "cmd"
    return emit({"ok": ok, "tool": tool, "rc": rc, "label": "build", "reasons": reasons},
                args.json, log_path)


def _subst(cmd: str, test: str, seed: str) -> str:
    if "{test}" in cmd or "{seed}" in cmd:
        return cmd.replace("{test}", test).replace("{seed}", seed)
    os.environ["UVM_TEST_NAME"] = test
    os.environ["UVM_SEED"] = seed
    return cmd


def cmd_run(args) -> int:
    if not args.cmd:
        return emit({"ok": False, "tool": "none", "reasons": ["TOOL=none: 未提供 --cmd"]}, args.json, None)
    test = args.test or "uvm_test"
    seed = args.seed or "1"
    rc, out, note = run_cmd(_subst(args.cmd, test, seed), Path.cwd(), args.timeout, args.shell)
    log_path = write_log(Path(args.log_dir), args.name or f"{test}_{seed}", out)
    if note:
        tool = "none" if note.startswith("TOOL=none") else "cmd"
        return emit({"ok": False, "tool": tool, "rc": rc, "test": test, "seed": seed,
                     "reasons": [note], "label": "run"}, args.json, log_path)
    ok, reasons = judge(out)
    if rc != 0:
        ok = False
        reasons.insert(0, f"进程退出码 = {rc}（非正常结束）")
    return emit({"ok": ok, "tool": "cmd", "rc": rc, "test": test, "seed": seed,
                 "reasons": reasons, "label": f"run {test} seed {seed}"}, args.json, log_path)


def cmd_check(args) -> int:
    path = Path(args.log)
    if not path.exists():
        return emit({"ok": False, "tool": "none", "reasons": [f"log not found: {path}"]}, args.json, None)
    text = path.read_text(encoding="utf-8", errors="replace")
    ok, reasons = judge(text)
    if TIMEOUT_HINT.search(text):
        ok = False
        reasons.append("日志中出现 timeout/hung 迹象")
    return emit({"ok": ok, "tool": "log", "reasons": reasons, "label": f"check {path.name}"},
                args.json, path)


def cmd_regress(args) -> int:
    if not args.cmd:
        return emit({"ok": False, "tool": "none", "reasons": ["TOOL=none: 未提供 --cmd"]}, args.json, None)
    tests = [t.strip() for t in (args.tests or "").split(",") if t.strip()]
    seeds = [s.strip() for s in (args.seeds or "1").split(",") if s.strip()]
    if not tests:
        return emit({"ok": False, "tool": "cmd", "reasons": ["未提供 --tests"]}, args.json, None)

    log_dir = Path(args.log_dir)
    rows, failures, started = [], [], time.time()
    for test in tests:
        for seed in seeds:
            rc, out, note = run_cmd(_subst(args.cmd, test, seed), Path.cwd(), args.timeout, args.shell)
            log_path = write_log(log_dir, f"{test}_{seed}", out)
            if note:
                ok, reasons = False, [note]
            else:
                ok, reasons = judge(out)
                if rc != 0:
                    ok = False
                    reasons.insert(0, f"rc = {rc}")
            rows.append({"test": test, "seed": seed, "ok": ok,
                         "reasons": reasons, "log": str(log_path)})
            if not ok:
                failures.append(f"{test} seed {seed}: {'; '.join(reasons)}")

    total, passed = len(rows), sum(1 for r in rows if r["ok"])
    result = {"ok": passed == total, "tool": "cmd", "total": total, "passed": passed,
              "failed": total - passed, "seconds": round(time.time() - started, 1),
              "reasons": [f"{passed}/{total} passed"] + failures,
              "label": "regress", "rows": rows}
    return emit(result, args.json, None)


def main(argv=None) -> int:
    p = argparse.ArgumentParser(add_help=True, description="UVM run/evidence driver (no sentinel)")
    sub = p.add_subparsers(dest="action", required=True)

    def common(sp):
        sp.add_argument("--cmd", default="", help="仓库既定的编译 / 仿真命令（支持 {test} {seed} 占位）")
        sp.add_argument("--json", action="store_true", help="机器可读输出")
        sp.add_argument("--log-dir", default="build/uvm/logs", help="日志目录")
        sp.add_argument("--timeout", type=int, default=3600, help="单次运行超时秒数")
        sp.add_argument("--shell", default=None,
                        help="显式指定命令解释器（如 bash）；默认用平台默认（Windows 为 cmd.exe）")
        sp.add_argument("--name", default="", help="日志文件名（不含扩展名）")

    sp = sub.add_parser("build"); common(sp); sp.set_defaults(func=cmd_build)
    sp = sub.add_parser("run"); common(sp)
    sp.add_argument("--test", default=""); sp.add_argument("--seed", default="1")
    sp.set_defaults(func=cmd_run)
    sp = sub.add_parser("regress"); common(sp)
    sp.add_argument("--tests", default=""); sp.add_argument("--seeds", default="1")
    sp.set_defaults(func=cmd_regress)
    sp = sub.add_parser("check"); sp.add_argument("--log", required=True)
    sp.add_argument("--json", action="store_true"); sp.set_defaults(func=cmd_check)

    args = p.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
