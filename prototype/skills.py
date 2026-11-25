import json, re, collections
from pathlib import Path

ROOT = Path.home() / ".claude" / "projects"
CPT = 3.8           # chars per token, rough average for markdown/prose
CACHE_READ = 0.20   # $/MTok, Opus 5.5 and Sonnet 5.5

skill_calls = collections.Counter(); skill_sessions = collections.defaultdict(set)
slash = collections.Counter()
loads = []          # (session, file_order_index, skill, chars)
listing_sizes = []; listing_names = set(); listing_count = collections.Counter()
fixed = collections.defaultdict(list)  # attachment type -> sizes (chars) of initial blocks
seen = set()

for path in ROOT.rglob("*.jsonl"):
    if len(path.relative_to(ROOT).parts) > 2:
        continue  # main threads only for occupancy; subagent skill calls counted below separately
    events = []
    pending = {}    # tool_use_id -> skill name
    with open(path, errors="ignore") as fh:
        for line in fh:
            try: d = json.loads(line)
            except Exception: continue
            u = d.get("uuid")
            if u and u in seen: continue
            if u: seen.add(u)
            t = d.get("type"); sid = d.get("sessionId")
            if t == "attachment":
                a = d.get("attachment") or {}
                at = a.get("type")
                if at == "skill_listing":
                    c = a.get("content") or ""
                    listing_sizes.append(len(c)); listing_count[sid] += 1
                    for n in a.get("names") or []: listing_names.add(n if isinstance(n, str) else str(n))
                    events.append(("listing", len(c)))
                elif at in ("deferred_tools_delta", "agent_listing_delta", "mcp_instructions_delta", "instructions", "session_context", "environment"):
                    size = len(json.dumps(a))
                    fixed[at].append(size)
                continue
            m = d.get("message") or {}
            c = m.get("content")
            if t == "assistant":
                if m.get("usage"): events.append(("call", m.get("id")))
                if isinstance(c, list):
                    for x in c:
                        if isinstance(x, dict) and x.get("type") == "tool_use" and x.get("name") == "Skill":
                            name = (x.get("input") or {}).get("skill", "?")
                            skill_calls[name] += 1; skill_sessions[name].add(sid)
                            pending[x.get("id")] = name
            elif t == "user":
                if d.get("isMeta") and d.get("sourceToolUseID") in pending and isinstance(c, list):
                    text = "".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
                    events.append(("load", pending[d["sourceToolUseID"]], len(text)))
                if isinstance(c, str) or isinstance(c, list):
                    s = c if isinstance(c, str) else "".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
                    mm = re.search(r"<command-name>/?([\w:.-]+)</command-name>", s or "")
                    if mm: slash[mm.group(1)] += 1
            elif t == "system" and d.get("subtype") == "compact_boundary":
                events.append(("compact",))
    # occupancy: each load stays until next compaction; count later API calls
    calls_seen = set()
    for i, e in enumerate(events):
        if e[0] != "load": continue
        n = 0; ids = set()
        for f in events[i + 1:]:
            if f[0] == "compact": break
            if f[0] == "call" and f[1] not in ids: ids.add(f[1]); n += 1
        loads.append((e[1], e[2], n))

print("== skills invoked by the model (Skill tool, main + loaded)")
by = collections.defaultdict(lambda: [0, 0, 0, 0])  # loads, chars, carried calls, token-turns
for name, chars, n in loads:
    b = by[name]; b[0] += 1; b[1] += chars; b[2] += n; b[3] += chars / CPT * n
rows = sorted(by.items(), key=lambda kv: -kv[1][3])
print(f"{'skill':28} {'calls':>5} {'loads':>5} {'avg tok':>8} {'avg calls carried':>17} {'token-turns (M)':>15} {'cache $':>8}")
for name, (nl, ch, carried, tt) in rows:
    print(f"{name[:28]:28} {skill_calls[name]:5} {nl:5} {ch/nl/CPT:8.0f} {carried/nl:17.0f} {tt/1e6:15.1f} {tt/1e6*CACHE_READ:8.0f}")
tot_tt = sum(v[3] for v in by.values())
print(f"TOTAL loaded-skill occupancy: {tot_tt/1e6:.0f}M token-turns ~ ${tot_tt/1e6*CACHE_READ:,.0f} in cache reads")
print("skills called but never matched to a load:", {k: v for k, v in skill_calls.items() if k not in by})

print("\n== user slash commands (top)")
print(slash.most_common(15))

print("\n== skills listing (fixed overhead)")
if listing_sizes:
    avg = sum(listing_sizes) / len(listing_sizes)
    print(f"listing blocks: {len(listing_sizes)}, avg {avg:,.0f} chars (~{avg/CPT:,.0f} tokens), max {max(listing_sizes):,} chars")
calls_total = sum(1 for _ in [0])
used = set(by) | set(skill_calls) | set(slash)
print(f"skills ever listed: {len(listing_names)} | ever used (model or slash): {len([n for n in listing_names if n in used])}")
never = sorted(n for n in listing_names if n not in used)
print("never used:", never)

print("\n== other fixed context blocks (avg chars per block, ~tokens)")
for k, v in fixed.items():
    print(f"  {k:24} blocks={len(v):6} avg={sum(v)/len(v):9,.0f} chars (~{sum(v)/len(v)/CPT:7,.0f} tok)")
