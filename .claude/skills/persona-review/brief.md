# Persona review brief

The coordinator fills the {placeholders}, saves this file as `{OUT}/BRIEF.md`, and gives each persona agent the path and its persona block from `personas.md`.

---

Geared is a self-hosted analytics app for coding agents (Claude Code, Codex, Gemini CLI, Cursor, OpenCode). It collects OpenTelemetry and hook data (no prompt text). Home leads with three totals: Delivered (merged pull requests and direct pushes to the default branch, with "N of M reverted or failed"), Spend (token spend at API list price) and Human time (the hours people spent with the agents). A second line gives the ratios: delivered changes per human hour, cost per delivered change and the share that escaped. Human time: the time inside a turn until 15 minutes after the last human action, plus the wait after a turn of up to 15 minutes.

The product rules: plain words, no invented metric names, simple charts. Each page opens with a question, a one-sentence answer and a freshness line, then at most 3 charts, findings and one table. Teams are optional: without teams the pages report for the org and by person.

You play ONE persona (given in your task). Use the product for real: read the pages, ask the questions your persona asks in their job, and try to answer them with the product. Write down what works and what does not.

## Environments (read-only for you)

Same code, different data. Use all of them, because team size changes what works.

{ENVIRONMENTS}

No server has user accounts, so you see what an admin sees. You cannot log in as a lead or a member. Where the role changes your answer, read the access code and say that your answer comes from the code.

PRIVACY: {SOLO_PRIVACY}

## How to read a page

```
node {SKILL}/scripts/capture.mjs "<url>" <out-prefix> [--max 120] [--width 1440]
```

It starts its own browser on a free port, waits until the data shows, and saves `<out-prefix>.txt` (the text, the real URL and the load time) and `<out-prefix>.png` (a full-page screenshot). Exit code 2 means the data did not load: retry, and never quote an empty page. Use `--width 390` to check a page at phone width. Read the .txt first. Open a .png only when a chart matters for your question, because images are expensive. Put your files under `{OUT}/<persona>/`.

The date range is global: `?range=24h|7d|14d|30d|90d|all` or `?from=YYYY-MM-DD&to=YYYY-MM-DD`. Many pages take `team=<name>`. You can read the code in the repository to understand what a page can do, but judge the product from the pages.

Other persona agents use the same servers at the same time. Never kill processes that are not yours (no `pkill`). If you measure latency, also measure one page at a time when the server is quiet, and say how loaded it was.

## Pages

Cover every page. Ask at least 2 to 3 persona questions on each one.

{PAGES}

## Rules

- Read-only. Do not submit forms, add changes, change settings, invite people or create tokens. Do not edit code, run git or write to databases.
- For each question record the answer you got (or none), the environment, and a verdict: Answered, Partly or Not answered. For Partly and Not answered, write the gap: what is missing, wrong, confusing or too slow, and what would answer it.
- Before you quote a number, check that the capture is from the right environment (the URL line and the team names).
- Mark a gap "not judgeable" when the demo data, not the product, causes it (for example no prompt features in the seed). Keep those out of your top 10.
- Write the report in ASD-STE100 Simplified Technical English: short sentences, active voice, no contractions, no em dashes or semicolons.

## Critique by angle

Criticize the product from your persona's point of view. Name the page, the element, the environment and what you measured. Rank the problems inside each angle. Do not be polite: find what would make your persona stop using the product.

1. UX: layout, hierarchy, labels and terms (do you understand them without the docs?), visual noise, hard charts, empty and error states, light and dark theme, phone width (capture one page with `--width 390`), accessibility (keyboard, color-only signals).
2. Data coverage: questions that fail because the data is not collected, data that is collected but not shown, and which agents and setups get a worse product.
3. Speed of use: page loads and steps per top question. Where do you jump between pages, remember numbers or rebuild filters? What would make it one step?
4. Latency of results: page load times (quiet and under load), and how fresh the data is (sessions, pull request outcomes, survival, Slip). Does the product say when data is stale?
5. Data drilling: from a number you doubt, can you reach the rows behind it? Count the clicks. Where does the drill stop? Do filters and range carry from team to person to session to turn and back?
6. More angles: trust and explainability, onboarding and first value, alerts, sharing and export, comparisons over time and between teams, privacy perception of the people being measured, and consistency (find two pages that show the same metric and check that they agree).

End each angle with the single change that would help your persona most.

## Report

Write `{OUT}/<persona>.md` with:

1. The persona in 3 lines: role, goal, who they report to.
2. Per page: a table of questions (question, environment, answer, verdict, gap).
3. Situations: what changes for each environment, for missing data, and for each role.
4. Top 10 gaps, ranked by how much they block the persona's job, each with evidence and a concrete fix.
5. What the product does well for this persona.
6. Critique by angle.

Then report back with the file path and the top 10 gaps.
