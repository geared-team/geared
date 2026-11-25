import json, os, re, sys, collections, datetime as dt
from pathlib import Path

ROOT = Path.home() / ".claude" / "projects"
GAP = 5 * 60  # seconds; gaps above this do not count as active time


def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def kind_of(cwd):
    if "/Documents/Brain" in cwd:
        return "vault (Obsidian)"
    if "/Documents" in cwd:
        return "personal docs"
    if "/code" in cwd:
        return "code"
    return "home/other"


def is_human_prompt(d):
    if d.get("type") != "user" or d.get("isMeta") or d.get("isCompactSummary"):
        return False
    c = d.get("message", {}).get("content")
    if isinstance(c, str):
        text = c
    elif isinstance(c, list):
        if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c):
            return False
        text = " ".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
    else:
        return False
    t = text.strip()
    if not t or t.startswith("<command-") or t.startswith("<local-command") or t.startswith("Caveat:"):
        return False
    return True


sessions = {}
subagent_files = collections.Counter()
for path in ROOT.rglob("*.jsonl"):
    rel = path.relative_to(ROOT).parts
    is_sub = len(rel) > 2
    seen_msg = set()
    with open(path, errors="ignore") as fh:
        for line in fh:
            try:
                d = json.loads(line)
            except Exception:
                continue
            sid = d.get("sessionId")
            if not sid or "timestamp" not in d:
                continue
            s = sessions.setdefault(sid, dict(cwd=d.get("cwd", ""), project=rel[0], times=[], prompts=0, prompt_times=[],
                                              assistant_msgs=0, tools=collections.Counter(), tool_errors=0, interrupts=0,
                                              models=collections.Counter(), usage=collections.Counter(), usage_msgs=0,
                                              sub_tools=0, sub_msgs=0, compactions=0, edits=set(), commits=0, pr_creates=0,
                                              branches=set(), api_errors=0, subagent_files=set()))
            if is_sub:
                s["subagent_files"].add(str(path))
            try:
                t = ts(d["timestamp"])
            except Exception:
                continue
            if not is_sub:
                s["times"].append(t)
            if d.get("gitBranch"):
                s["branches"].add(d["gitBranch"])
            if d.get("isCompactSummary") or (d.get("type") == "system" and d.get("subtype") == "compact_boundary"):
                s["compactions"] += 1
            if d.get("isApiErrorMessage"):
                s["api_errors"] += 1
            if not is_sub and is_human_prompt(d):
                s["prompts"] += 1
                s["prompt_times"].append(t)
            m = d.get("message") or {}
            content = m.get("content")
            if d.get("type") == "user" and isinstance(content, list):
                for x in content:
                    if isinstance(x, dict) and x.get("type") == "tool_result" and x.get("is_error"):
                        s["tool_errors"] += 1
                    if isinstance(x, dict) and x.get("type") == "text" and "[Request interrupted by user" in x.get("text", ""):
                        s["interrupts"] += 1
            if d.get("type") == "assistant":
                mid = m.get("id")
                first = mid not in seen_msg
                seen_msg.add(mid)
                if first:
                    if is_sub:
                        s["sub_msgs"] += 1
                    else:
                        s["assistant_msgs"] += 1
                    if m.get("model"):
                        s["models"][m["model"]] += 1
                    u = m.get("usage")
                    if u:
                        s["usage_msgs"] += 1
                        for k in ("input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"):
                            s["usage"][k] += u.get(k) or 0
                if isinstance(content, list):
                    for x in content:
                        if isinstance(x, dict) and x.get("type") == "tool_use":
                            name = x.get("name", "?")
                            if is_sub:
                                s["sub_tools"] += 1
                            else:
                                s["tools"][name] += 1
                            inp = x.get("input") or {}
                            if name in ("Edit", "Write", "MultiEdit", "NotebookEdit") and inp.get("file_path"):
                                s["edits"].add(inp["file_path"])
                            if name == "Bash":
                                cmd = inp.get("command", "")
                                if re.search(r"\bgit (-C \S+ )?commit\b", cmd):
                                    s["commits"] += 1
                                if "gh pr create" in cmd:
                                    s["pr_creates"] += 1

rows = []
for sid, s in sessions.items():
    if not s["times"]:
        continue
    times = sorted(s["times"])
    active = sum(min((b - a).total_seconds(), GAP) for a, b in zip(times, times[1:]) if (b - a).total_seconds() <= GAP)
    pt = sorted(s["prompt_times"])
    human_active = 0
    rows.append(dict(sid=sid, kind=kind_of(s["cwd"]), cwd=s["cwd"].replace(str(Path.home()), "~"), start=times[0], end=times[-1],
                     wall_h=(times[-1] - times[0]).total_seconds() / 3600, active_h=active / 3600, prompts=s["prompts"],
                     amsgs=s["assistant_msgs"], tools=sum(s["tools"].values()), tool_mix=s["tools"], tool_errors=s["tool_errors"],
                     interrupts=s["interrupts"], models=s["models"], usage=s["usage"], usage_msgs=s["usage_msgs"],
                     sub_files=len(s["subagent_files"]), sub_tools=s["sub_tools"], sub_msgs=s["sub_msgs"], compactions=s["compactions"],
                     edits=len(s["edits"]), commits=s["commits"], prs=s["pr_creates"], api_errors=s["api_errors"],
                     prompt_hours=collections.Counter(t.astimezone().hour for t in pt), prompt_days=collections.Counter(t.astimezone().strftime("%a") for t in pt)))

out = Path(sys.argv[1])
import pickle
pickle.dump(rows, open(out, "wb"))
print("sessions:", len(rows), "| with usage data:", sum(1 for r in rows if r["usage_msgs"]))
