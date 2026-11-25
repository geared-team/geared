import os, json, re, collections, datetime as dt, subprocess
from pathlib import Path

ROOT = Path.home() / ".claude" / "projects"
PRICE = {  # $/MTok: input, output, cache_read ; cache write assumed 2x input (1h TTL)
    "claude-opus-5-5": (4, 20, 0.20), "claude-opus-5": (5, 25, 0.50), "claude-sonnet-5-5": (2, 10, 0.20),
    "claude-sonnet-4-6": (3, 15, 0.30), "claude-fable-5-1": (10, 50, 0.25), "claude-haiku-5-5": (0.10, 0.50, 0.01),
}
NUDGE = re.compile(r"^(continue|continua|go ahead|go|yes|y|sim|ok|okay|pode|manda|push|do it|faz|vai|proceed|next|sure|isso|beleza|blz)[.!]*$", re.I)
CHECKIN = re.compile(r"(what'?s up|what’s up|whats up|e a[ií]|how'?s things|what now|whats next|what'?s next|what about now|what'?s waiting on me|status|novidades|como (est)?[aá]|alguma novidade|and now|e agora)\??$", re.I)

def ts(s): return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))

seen_msg, seen_uuid = set(), set()
usage = collections.defaultdict(collections.Counter)
prompt_kind = collections.Counter(); prompt_len = []
activity = []          # (time, session) for main-thread events
commit_calls = []      # times of agent git commit calls
for path in ROOT.rglob("*.jsonl"):
    is_sub = len(path.relative_to(ROOT).parts) > 2
    with open(path, errors="ignore") as fh:
        for line in fh:
            try: d = json.loads(line)
            except Exception: continue
            u = d.get("uuid")
            if u in seen_uuid: continue
            seen_uuid.add(u)
            try: t = ts(d["timestamp"])
            except Exception: continue
            if not is_sub: activity.append((t, d.get("sessionId")))
            m = d.get("message") or {}
            c = m.get("content")
            if d.get("type") == "assistant":
                mid = m.get("id")
                if mid and mid not in seen_msg:
                    seen_msg.add(mid)
                    if m.get("usage"):
                        for k, v in m["usage"].items():
                            if isinstance(v, (int, float)): usage[m.get("model", "?")][k] += v
                if isinstance(c, list):
                    for x in c:
                        if isinstance(x, dict) and x.get("type") == "tool_use" and x.get("name") == "Bash":
                            if re.search(r"\bgit (-C \S+ )?commit\b", (x.get("input") or {}).get("command", "")):
                                commit_calls.append(t)
            elif d.get("type") == "user" and not is_sub and not d.get("isMeta") and not d.get("isCompactSummary"):
                if isinstance(c, list):
                    if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c): continue
                    c = " ".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
                if not isinstance(c, str) or not c.strip(): continue
                s = " ".join(c.split())
                if s.startswith("Another Claude session sent a message"): prompt_kind["agent message"] += 1
                elif s.startswith("<task-notification"): prompt_kind["task notification"] += 1
                elif s.startswith("<") or s.startswith("[Request"): prompt_kind["other system/tag"] += 1
                elif NUDGE.match(s): prompt_kind["human: nudge/approval"] += 1
                elif len(s) <= 40 and CHECKIN.search(s): prompt_kind["human: check-in"] += 1
                else:
                    prompt_kind["human: instruction"] += 1; prompt_len.append(len(s))

print("== cost by model (API-equivalent, USD)")
total = 0
for model, u in sorted(usage.items(), key=lambda kv: -kv[1]["output_tokens"]):
    p = PRICE.get(model)
    if not p:
        print(f"  {model}: no price"); continue
    cost = (u["input_tokens"] * p[0] + u["output_tokens"] * p[1] + u["cache_read_input_tokens"] * p[2] + u["cache_creation_input_tokens"] * p[0] * 2) / 1e6
    total += cost
    print(f"  {model:18} out={u['output_tokens']/1e6:7.1f}M cache_read={u['cache_read_input_tokens']/1e9:6.2f}B cache_write={u['cache_creation_input_tokens']/1e6:6.0f}M  ${cost:10,.0f}")
print(f"  TOTAL ${total:,.0f}")

print("\n== user-role messages by kind (deduped)")
for k, v in prompt_kind.most_common(): print(f"  {v:6}  {k}")
if prompt_len:
    prompt_len.sort(); print(f"  instruction length: median {prompt_len[len(prompt_len)//2]} chars, p90 {prompt_len[int(len(prompt_len)*.9)]}")

print("\n== parallelism (5-min buckets with main-thread activity)")
buckets = collections.defaultdict(set)
for t, sid in activity: buckets[(t.replace(second=0, microsecond=0, minute=t.minute - t.minute % 5))].add(sid)
conc = collections.Counter(len(v) for v in buckets.values())
agent_hours = sum(len(v) for v in buckets.values()) * 5 / 60
wall_hours = len(buckets) * 5 / 60
print(f"  agent-hours {agent_hours:.0f} over {wall_hours:.0f} wall-clock hours -> avg parallel sessions {agent_hours/wall_hours:.2f}")
print("  buckets by concurrent sessions:", sorted(conc.items()))
days = collections.Counter(t.astimezone().date() for t in buckets)
print(f"  days with activity: {len(days)} of 40; avg active hours/day {wall_hours/len(days):.1f}")

print("\n== agent commits vs git history in ~/code (Oct 17 - Nov 25)")
commits = []
for repo in (Path.home() / "code").iterdir():
    if not (repo / ".git").exists(): continue
    r = subprocess.run(["git", "-C", str(repo), "log", "--all", "--since=2026-10-17", "--until=2026-11-26", "--author=" + os.environ["GEARED_GIT_AUTHOR"], "--format=%H|%aI|%(trailers:key=Co-authored-by,valueonly,separator=;)"], capture_output=True, text=True)
    for l in r.stdout.splitlines():
        h, iso, co = (l.split("|") + ["", ""])[:3]
        try: commits.append((repo.name, ts(iso), co))
        except Exception: pass
commit_calls.sort()
import bisect
def near(t, win=180):
    i = bisect.bisect_left(commit_calls, t - dt.timedelta(seconds=win))
    return i < len(commit_calls) and commit_calls[i] <= t + dt.timedelta(seconds=win)
matched = sum(1 for _, t, _ in commits if near(t))
coauth = sum(1 for *_, co in commits if "claude" in co.lower() or "anthropic" in co.lower())
repos = collections.Counter(r for r, t, _ in commits if near(t))
print(f"  commits by the selected author in the period: {len(commits)} across {len(set(r for r,_,_ in commits))} repos")
print(f"  within 3 min of an agent 'git commit' call: {matched} ({matched/max(1,len(commits)):.0%})")
print(f"  with a Claude co-author trailer: {coauth}")
print("  top repos with agent commits:", repos.most_common(8))
