import json, re, subprocess, collections, datetime as dt, concurrent.futures as cf, sys
from pathlib import Path

ROOT = Path.home() / ".claude" / "projects"
URL = re.compile(r"https://github\.com/([\w.-]+)/([\w.-]+)/pull/(\d+)")
def ts(s): return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))

calls = {}      # tool_use_id -> (session, time)
prs = {}        # url -> dict(session, created_by_agent_at)
attempts = 0
for path in ROOT.rglob("*.jsonl"):
    for line in open(path, errors="ignore"):
        if "pr create" not in line and "/pull/" not in line: continue
        try: d = json.loads(line)
        except Exception: continue
        m = d.get("message") or {}; c = m.get("content")
        if not isinstance(c, list): continue
        for x in c:
            if not isinstance(x, dict): continue
            if x.get("type") == "tool_use" and x.get("name") == "Bash" and "gh pr create" in (x.get("input") or {}).get("command", ""):
                if x.get("id") not in calls: attempts += 1
                calls[x.get("id")] = (d.get("sessionId"), d.get("timestamp"))
            if x.get("type") == "tool_result" and x.get("tool_use_id") in calls:
                cc = x.get("content"); text = cc if isinstance(cc, str) else json.dumps(cc)
                for o, r, n in URL.findall(text):
                    url = f"https://github.com/{o}/{r}/pull/{n}"
                    sid, t = calls[x["tool_use_id"]]
                    prs.setdefault(url, dict(session=sid, at=t))
print(f"gh pr create calls: {attempts} | PRs found in their output: {len(prs)}", file=sys.stderr)

FIELDS = "number,title,state,isDraft,createdAt,mergedAt,closedAt,additions,deletions,changedFiles,reviewDecision,reviews,comments,commits,statusCheckRollup,author,mergedBy,baseRefName"
def view(url):
    r = subprocess.run(["gh", "pr", "view", url, "--json", FIELDS], capture_output=True, text=True, timeout=60)
    return url, (json.loads(r.stdout) if r.returncode == 0 else {"error": r.stderr.strip()[:120]})
with cf.ThreadPoolExecutor(6) as ex:
    data = dict(ex.map(view, prs))
json.dump(dict(prs=prs, data=data), open(sys.argv[1], "w"), default=str)
print("fetched:", sum(1 for v in data.values() if "error" not in v), "| errors:", sum(1 for v in data.values() if "error" in v), file=sys.stderr)
