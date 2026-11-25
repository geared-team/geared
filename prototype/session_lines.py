import os, json, re, collections, datetime as dt, subprocess, bisect, pickle, sys
from pathlib import Path

ROOT = Path.home() / ".claude" / "projects"
GAP = 300            # agent activity gap (s)
ATTN_CAP = 15 * 60   # human reply latency counted as attention up to this cap (s)
def ts(s): return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
def sig(lines): return [l.strip() for l in lines if len(l.strip()) >= 4]

S = collections.defaultdict(lambda: dict(events=[], human=[], last_asst=None, attn=0.0, written_add=0, written_del=0,
                                         self_churn=0, authored=collections.defaultdict(collections.Counter),
                                         files=set(), commit_calls=[], kind="", edits=0))
seen = set()
for path in ROOT.rglob("*.jsonl"):
    is_sub = len(path.relative_to(ROOT).parts) > 2
    rows = []
    for line in open(path, errors="ignore"):
        try: d = json.loads(line)
        except Exception: continue
        u = d.get("uuid")
        if not u or u in seen or "timestamp" not in d: continue
        seen.add(u); rows.append(d)
    rows.sort(key=lambda d: d["timestamp"])
    for d in rows:
        sid = d.get("sessionId"); s = S[sid]; t = ts(d["timestamp"])
        cwd = d.get("cwd", "")
        if cwd and not s["kind"]: s["kind"] = "vault" if "/Documents/Brain" in cwd else ("code" if "/code" in cwd else "other")
        if not is_sub: s["events"].append(t)
        m = d.get("message") or {}; c = m.get("content")
        if d.get("type") == "assistant":
            if not is_sub: s["last_asst"] = t
            for x in (c if isinstance(c, list) else []):
                if not (isinstance(x, dict) and x.get("type") == "tool_use"): continue
                name, inp = x.get("name"), x.get("input") or {}
                edits = []
                if name == "Edit": edits = [(inp.get("file_path"), inp.get("old_string", ""), inp.get("new_string", ""))]
                elif name == "MultiEdit": edits = [(inp.get("file_path"), e.get("old_string", ""), e.get("new_string", "")) for e in inp.get("edits", [])]
                elif name == "Write": edits = [(inp.get("file_path"), None, inp.get("content", ""))]
                elif name == "Bash" and re.search(r"\bgit (-C \S+ )?commit\b", inp.get("command", "")):
                    s["commit_calls"].append(t)
                for fp, old, new in edits:
                    if not fp: continue
                    s["edits"] += 1; s["files"].add(fp)
                    auth = s["authored"][fp]
                    newl = sig(new.splitlines())
                    if old is None:  # Write: lines previously authored and now gone count as churn
                        newc = collections.Counter(newl)
                        for l, n in list(auth.items()):
                            gone = max(0, n - newc.get(l, 0)); s["self_churn"] += gone
                        s["written_add"] += len(newl); auth.clear(); auth.update(newc)
                        continue
                    oldl = sig(old.splitlines())
                    oc, nc = collections.Counter(oldl), collections.Counter(newl)
                    removed = oc - nc; added = nc - oc
                    s["written_del"] += sum(removed.values()); s["written_add"] += sum(added.values())
                    for l, n in removed.items():
                        hit = min(n, auth.get(l, 0))
                        if hit: s["self_churn"] += hit; auth[l] -= hit
                    auth.update(added)
        elif d.get("type") == "user" and not is_sub and not d.get("isMeta"):
            txt = c if isinstance(c, str) else ("".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text") if isinstance(c, list) and not any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c) else "")
            t2 = " ".join((txt or "").split())
            if t2 and not t2.startswith(("<", "[Request", "Another Claude session")):
                s["human"].append(t)
                if s["last_asst"]:
                    lat = (t - s["last_asst"]).total_seconds()
                    s["attn"] += lat if 0 <= lat <= ATTN_CAP else 60

# commits: unique by hash across ~/code clones
commits = {}
for repo in (Path.home() / "code").iterdir():
    if not (repo / ".git").exists(): continue
    r = subprocess.run(["git", "-C", str(repo), "log", "--all", "--since=2026-10-17", "--until=2026-11-26", "--author=" + os.environ["GEARED_GIT_AUTHOR"], "--format=@@%H|%aI", "--numstat"], capture_output=True, text=True)
    cur = None
    for l in r.stdout.splitlines():
        if l.startswith("@@"):
            h, iso = l[2:].split("|")
            first = h not in commits
            commits.setdefault(h, dict(t=ts(iso), repos=set(), add=0, dele=0, files=set()))["repos"].add(repo.name)
            cur = h if first else None
        elif cur and l.strip():
            p = l.split("\t")
            if len(p) == 3 and p[0].isdigit():
                commits[cur]["add"] += int(p[0]); commits[cur]["dele"] += int(p[1]); commits[cur]["files"].add(p[2])
# assign each commit to the session with the nearest agent commit call (<= 3 min)
calls = sorted((t, sid) for sid, s in S.items() for t in s["commit_calls"])
ct = [c[0] for c in calls]
sess_commits = collections.defaultdict(list)
for h, c in commits.items():
    i = bisect.bisect_left(ct, c["t"] - dt.timedelta(minutes=3)); best = None
    while i < len(ct) and ct[i] <= c["t"] + dt.timedelta(minutes=3):
        if best is None or abs((ct[i] - c["t"]).total_seconds()) < abs((ct[best] - c["t"]).total_seconds()): best = i
        i += 1
    if best is not None: sess_commits[calls[best][1]].append(h)

out = []
for sid, s in S.items():
    ev = sorted(s["events"])
    if not ev: continue
    active = sum(min((b - a).total_seconds(), GAP) for a, b in zip(ev, ev[1:]) if (b - a).total_seconds() <= GAP)
    hs = sess_commits.get(sid, [])
    out.append(dict(sid=sid, kind=s["kind"], wall_h=(ev[-1] - ev[0]).total_seconds() / 3600, agent_h=active / 3600,
                    human_msgs=len(s["human"]), human_h=s["attn"] / 3600, edits=s["edits"], files=len(s["files"]),
                    w_add=s["written_add"], w_del=s["written_del"], self_churn=s["self_churn"],
                    commits=hs, c_add=sum(commits[h]["add"] for h in hs), c_del=sum(commits[h]["dele"] for h in hs)))
pickle.dump((out, commits), open(sys.argv[1], "wb"))
print("sessions:", len(out), "| commits assigned:", sum(len(o["commits"]) for o in out), "of", len(commits))
