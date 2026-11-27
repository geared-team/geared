---
name: persona-review
description: Run a persona review of Geared. Agents play buyers and users (engineering managers, FinOps, internal tools), use every page on several datasets, answer their job questions with the product, criticize it by angle (UX, data coverage, speed of use, latency, drilling, trust), and the coordinator merges the findings into one ranked critique. Use when asked to review the product through personas, find product gaps, or repeat the persona research.
---

# Persona review of Geared

You coordinate. Agents do the walkthroughs. You check their numbers and merge their reports. The first run (Nov 27, 2026) found that only 73 of about 230 persona questions were fully answered. Repeat the review after a batch of fixes to see what changed.

## 1. Environments

Run `.claude/skills/persona-review/scripts/environments.sh`. It checks three Geared servers and prints the person, session and change ids for each:

| Name | Port | Database | Plays |
|---|---|---|---|
| solo | 4000 | `geared_dev` | a new install: 1 person, no GitHub token |
| mid | 4001 | `geared_demo` | 21 people, 4 teams, demo seeds |
| large | 4002 | `geared_viz_scale` | about 100 people, 8 teams, about 1M events in 30 days |

- Start a missing server with the command the script prints, in the background (`run_in_background`). The mid and large servers need `GEARED_GITHUB_TOKEN=synthetic-not-used`, or Leverage stays blank, and `GEARED_GITHUB_SYNC=off`, so the hourly sync does not call GitHub. The solo server has no token on purpose.
- Every database must be at the latest migration. Stop the servers before you migrate, and migrate with `GEARED_DEV_DB=<db> mix ecto.migrate`.
- A missing database: the mid database comes from `priv/repo/demo_seeds.exs`, and the large one from `priv/repo/scale_seeds.exs` (see the header of each file). Ask the user before you create or reseed a database, because it takes time and replaces data.
- The solo database holds the real usage of the product owner. The personas may read it, but their reports must never quote an email, session id, repository or anything that identifies the person or their work. Check the reports with grep before you publish.

## 2. Brief

1. Make an output folder in the session scratchpad, for example `<scratchpad>/personas-<date>/`.
2. List the pages from the router: `grep -E '^\s+live "' lib/geared_web/router.ex`. Write them as URLs with the ids from step 1 (person, session, change).
3. Fill `brief.md` and save it as `<out>/BRIEF.md`:
   - `{SKILL}`: the absolute path of this skill folder.
   - `{OUT}`: the output folder.
   - `{ENVIRONMENTS}`: one bullet per environment with its URL, size, data limits, person, session and change ids, and the wait it needs.
   - `{SOLO_PRIVACY}`: the rule from step 1 about the solo database.
   - `{PAGES}`: the page list.

## 3. Personas

Start one background agent per persona from `personas.md`, all in one message. Each prompt says: read `<out>/BRIEF.md` first and follow it, then the persona block and its file name. Add or change personas when the user asks: a new persona needs a role, a goal, who they report to, what they distrust, and starting questions. Keep each persona's job different.

While they run:
- Pass on what one agent learns that the others need, such as a data issue or a broken page.
- Agents must never kill processes that are not theirs. Remind an agent that does.
- If an agent asks you to do something a safety check blocked for it, do not do it for the agent. Tell the user.
- If the user changes a product decision during the run, tell the agents, so they mark the affected gaps "being removed".

## 4. Verify

Before you merge, check the claims that will lead the critique:
- Recheck every cross-page contradiction on the server it came from, with `scripts/capture.mjs` and grep. Mark rechecked findings as rechecked.
- Count the verdicts from section 2 of each report (Answered, Partly, Not answered).
- Grep each report for identifiers from the solo database.
- Make sure each agent wrote a "Critique by angle" section. If one is missing, ask for it.
- Treat latency measured while all agents ran as load, not as product speed, unless the agent also measured a quiet server.

## 5. Merge and publish

Merge the reports into one critique and publish it as an Artifact (load the Artifact quickstart and the design guidance first). Structure:

1. The setup: personas, environments, counts and the verdict split.
2. What all personas hit: about 10 findings, ranked by how many personas hit them and how much they block, each with evidence, the personas, and a fix.
3. Already decided or in progress, and what the demo data could not show.
4. By angle, each with the one change that helps most.
5. Steps and clicks per top question, and a latency table.
6. By team size, missing data and role.
7. By persona: each top 10, condensed, and what works.
8. What to build next, in waves (trust first, then drill and export, then new answers).

Write the page in ASD-STE100 Simplified Technical English. To compare with an earlier run, keep the earlier artifact and add a "Changed since the last review" section.

## Lessons from the first run

- Several agents capturing at once overloaded the machine, and fixed waits captured "Loading the data...". `capture.mjs` waits for the data and fails loudly instead.
- A shared debug port made one agent capture another server's page. `capture.mjs` lets Chrome pick a free port and records the real URL.
- One agent ran `pkill` on the shared capture script and killed the others' captures.
- The demo data has no prompt features, permission modes or installed skill lists, so turn classes, plan mode and installed skills could not be judged.
- No server has logins, so lead and member views come from the code.
