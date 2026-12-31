#!/usr/bin/env python3
"""uvm_review.py -- UVM 环境反模式静态扫描（UVM 环境工程规范）

用法:
    python uvm_review.py <path> [<path> ...] [--strict] [--json] [--quiet]

    <path> 可以是文件或目录（递归扫 .sv/.svh/.v/.svp）

退出码:
    0  无 error 级命中（或有命中但未开 --strict）
    1  开了 --strict 且存在 error 级命中
    2  用法错误

说明:
    - 注释与字符串先被剥离，避免把说明文字当成代码命中。
    - 这是启发式扫描，用于快速定位"书上明确不推荐"的写法；
      不替代编译器/lint，也不替代人工评审（见 references/anti-patterns.md §6）。
"""

import argparse
import json
import os
import re
import sys

SEV_ORDER = {"error": 0, "warning": 1, "info": 2}

# (id, severity, regex, message, fix, docs)
RULES = [
    ("UVM001", "error", r"`uvm_field_\w+",
     "字段自动化宏：触发隐式 auto-configuration，展开几百行代码，compare 从 2 次调用变 45 次",
     "手写 do_copy/do_compare/do_print；除自建基类外不要调 super.build_phase()"),
    ("UVM002", "error", r"`uvm_do\w*|`uvm_rand_send\w*|`uvm_send\w*|`uvm_create\w*",
     "sequence 宏：隐式 create/randomize/start_item，失败点不可定位",
     "改显式 create -> start_item -> randomize -> finish_item"),
    ("UVM003", "error", r"\bset_config_(int|string|object|real|time)\s*\(",
     "set/get_config_* 已废弃，与 config_db 行为不一致",
     "统一用 uvm_config_db#(cfg_class)"),
    ("UVM004", "error", r"\buvm_resource_db\b",
     "uvm_resource_db 行为怪异（正则匹配/最近优先/作用域模糊）",
     "用 uvm_config_db + 每个 agent 一个配置类"),
    ("UVM005", "error", r"\bdefault_sequence\b",
     "default_sequence / sequence library：0 时刻隐式启动，顺序与 objection 不可控",
     "在 test 的耗时 phase 里 seq.start(sequencer)"),
    ("UVM006", "error", r"\b(pre_body|post_body)\s*\(",
     "pre_body/post_body 是否被调用取决于 call_pre_post",
     "把逻辑写进 body() 的开头/结尾"),
    ("UVM008", "context", r"\bsuper\.build_phase\s*\(",
     "从 UVM 基类派生的组件调 super.build_phase() 会启动 auto-configuration",
     "只有继承自自建基类时才允许；否则删掉这一行"),
    ("UVM009", "warning", r"\bcomparer\s*\.\s*\w+",
     "do_compare 使用 uvm_comparer 策略类的方法：开销大且不支持所有类型",
     "直接返回 0/1，需要细节用 uvm_info"),
    ("UVM010", "warning", r"\buvm_report_catcher\b",
     "callback / report catcher 属横切机制，注册步骤多、有顺序与内存开销",
     "除降级已知问题外，改用派生类 + factory override"),
    ("UVM011", "warning", r"\$display\s*\(",
     "$display 绕过 UVM 消息过滤与文件行号，且无法被 verbosity 控制",
     "改用 `uvm_info/`uvm_error"),
    ("UVM012", "warning", r"covergroup\s+\w+\s*(\([^)]*\))?\s*@\s*\(",
     "covergroup 绑定固定事件采样（常配 iff 守卫）：每拍都采样，空转且语义误导",
     "covergroup 不绑事件，用显式 sample()"),
    ("UVM013", "warning", r"\b(phases?|uvm_phase)\b.*\b(jump|domain)\b|uvm_domain\b",
     "phase jumping / phase domain：书明确建议暂时不要使用",
     "用 fork/join、uvm_barrier、uvm_event 做同步点"),
    ("UVM014", "info", r"set\s*\(\s*(null|this)\s*,\s*\"\*\"",
     "config_db set 使用了通配 scope：谁都能取，作用域失控",
     "scope 限定到具体组件路径（如 \"uvm_test_top\"、\"m_env*\"）"),
    ("UVM015", "info", r"\bdrain_time\b",
     "drain_time 会让每个 phase 结束都多等一截（性能税）",
     "只在 uvm_top / 顶层 test 设，能不用就不用"),
]

# 文件名 / 内容相关规则（需要上下文判断）
def ctx_rules(path, text):
    low = os.path.basename(path).lower()
    hits = []

    # UVM008：super.build_phase() 是否允许，取决于父类是不是自建基类
    for m in re.finditer(r"\bsuper\.build_phase\s*\(", text):
        head = text[:m.start()]
        decls = list(re.finditer(r"\bclass\s+(\w+)\s+extends\s+(\w+)", head))
        if decls:
            base = decls[-1].group(2)
            if base.startswith("uvm_"):
                hits.append(("UVM008", "error", m.start(),
                             f"直接继承 {base} 却调用 super.build_phase()：会启动 auto-configuration",
                             "删掉这一行；只有继承自建基类时才允许调用"))
            else:
                hits.append(("UVM008", "info", m.start(),
                             f"继承自建基类 {base}，调用 super.build_phase() 是允许的",
                             "确认自建基类的 build_phase 里没有字段宏"))

    if re.search(r"(driver|monitor)", low):
        for m in re.finditer(r"(raise_objection|drop_objection)\s*\(", text):
            hits.append(("UVM020", "error", m.start(),
                         "driver/monitor 里 raise/drop objection：每事务开销，仿真变慢",
                         "挪到 test 的耗时 phase；transactor 用 phase_ready_to_end()"))
    if re.search(r"seq", low):
        for m in re.finditer(r"#\s*\d+(\.\d+)?\s*(ns|us|ms|ps|s)?\b", text):
            line = text[:m.start()].count("\n")
            src = text.splitlines()[line] if line < len(text.splitlines()) else ""
            if "timescale" in src or "include" in src:
                continue
            hits.append(("UVM021", "error", m.start(),
                         "sequence 里显式耗时（#delay）：伤复用，emulation 下非法",
                         "改成 item 的 delay 字段，由 driver 翻译成时钟周期"))
    if re.search(r"scoreboard|comparator", low):
        for m in re.finditer(r"\b(u_dut|dut|tb)\s*\.\s*\w+\s*\.\s*\w+", text):
            hits.append(("UVM022", "error", m.start(),
                         "scoreboard 直接层次引用 DUT 内部信号：与实现耦合，重构即失效",
                         "只接 monitor 的 analysis port"))
        mw = re.search(r"function\s+void\s+write\s*\(", text)
        if "clone" not in text and mw:
            hits.append(("UVM023", "warning", mw.start(),
                         "scoreboard/predictor 的 write() 未见 clone()：句柄跨端口后可能被原地修改",
                         "MCOW：$cast(e, t.clone()) 后再改"))
    if re.search(r"env|agent", low) and "uvm_config_db" in text:
        n = len(re.findall(r"uvm_config_db\s*#\s*\(", text))
        if n >= 4:
            hits.append(("UVM024", "info", 0,
                         f"config_db 使用 {n} 处：条目越多查找越慢（正则+层次匹配）",
                         "合并成每组件一个 cfg 对象，一次 set"))
    return hits

def strip_comments(text):
    """把注释替换为等长空白（保留行号），粗糙但足够。"""
    out = []
    i, n = 0, len(text)
    in_line = in_block = in_str = False
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_line:
            if c == "\n":
                in_line = False
                out.append(c)
            else:
                out.append(" ")
            i += 1
            continue
        if in_block:
            if c == "*" and nxt == "/":
                in_block = False
                out.append("  ")
                i += 2
                continue
            out.append("\n" if c == "\n" else " ")
            i += 1
            continue
        if in_str:
            if c == "\\":
                out.append("  ")
                i += 2
                continue
            if c == '"':
                in_str = False
            out.append(c)
            i += 1
            continue
        if c == "/" and nxt == "/":
            in_line = True
            out.append("  ")
            i += 2
            continue
        if c == "/" and nxt == "*":
            in_block = True
            out.append("  ")
            i += 2
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)

def collect(paths):
    files = []
    for p in paths:
        if os.path.isdir(p):
            for root, _dirs, names in os.walk(p):
                for nm in names:
                    if nm.endswith((".sv", ".svh", ".v", ".svp")):
                        files.append(os.path.join(root, nm))
        elif os.path.isfile(p):
            files.append(p)
        else:
            print(f"[uvm_review] skip (not found): {p}", file=sys.stderr)
    return sorted(set(files))

def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--strict", action="store_true", help="有 error 级命中则退出码 1")
    ap.add_argument("--json", action="store_true", help="JSON 输出")
    ap.add_argument("--quiet", action="store_true", help="只输出汇总")
    args = ap.parse_args()

    files = collect(args.paths)
    if not files:
        print("[uvm_review] no source files found", file=sys.stderr)
        return 2

    findings = []
    for f in files:
        try:
            raw = open(f, "r", encoding="utf-8", errors="replace").read()
        except OSError as e:
            print(f"[uvm_review] read error: {e}", file=sys.stderr)
            continue
        code = strip_comments(raw)
        lines = raw.splitlines()

        for rid, sev, pat, msg, fix in RULES:
            if sev == "context":
                continue          # 由 ctx_rules() 按上下文判定
            for m in re.finditer(pat, code):
                ln = code[:m.start()].count("\n") + 1
                findings.append({
                    "file": f, "line": ln, "rule": rid, "severity": sev,
                    "message": msg, "fix": fix,
                    "text": lines[ln - 1].strip()[:120] if ln <= len(lines) else "",
                })

        for rid, sev, pos, msg, fix, page in ctx_rules(f, code):
            ln = code[:pos].count("\n") + 1
            findings.append({
                "file": f, "line": ln, "rule": rid, "severity": sev,
                "message": msg, "fix": fix,
                "text": lines[ln - 1].strip()[:120] if ln <= len(lines) else "",
            })

    findings.sort(key=lambda d: (SEV_ORDER[d["severity"]], d["file"], d["line"]))

    counts = {"error": 0, "warning": 0, "info": 0}
    for d in findings:
        counts[d["severity"]] += 1

    if args.json:
        print(json.dumps({"files": len(files), "counts": counts, "findings": findings},
                         ensure_ascii=False, indent=2))
    else:
        if not args.quiet:
            for d in findings:
                print(f"{d['severity']:>7} {d['file']}:{d['line']} [{d['rule']}] {d['message']}")
                if d["text"]:
                    print(f"          | {d['text']}")
                print(f"          -> {d['fix']}")
        print(f"\n[uvm_review] files={len(files)} error={counts['error']} "
              f"warning={counts['warning']} info={counts['info']}")
        if counts["error"]:
            print("[uvm_review] error 级问题必须先修：见 references/anti-patterns.md")

    if args.strict and counts["error"]:
        return 1
    return 0

if __name__ == "__main__":
    sys.exit(main())
