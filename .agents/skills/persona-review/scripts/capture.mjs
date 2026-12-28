// Captures one Geared page for a persona review.
//
// usage: node capture.mjs <url> <out-prefix> [--max 120] [--width 1440] [--theme light]
//
// Starts its own headless Chrome on a free port (no collisions when several
// agents capture at once), loads the page, waits until the LiveView data is
// there ("Loading the data..." is gone) and the page is on the requested
// host and path, then waits 1 s more for the page to settle. Saves:
//   <out-prefix>.txt  the visible text, with the real URL and the load time
//   <out-prefix>.png  a full-page screenshot at 1x
// Exits with code 2 when the data did not load in --max seconds, so the
// caller can retry instead of quoting an empty page.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, writeFileSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const args = process.argv.slice(2);
const [url, out] = args;
const opt = (name, fallback) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : fallback;
};
const maxMs = Number(opt("max", 120)) * 1000;
const width = Number(opt("width", 1440));
const theme = opt("theme", "light");
if (!url || !out) {
  console.error("usage: node capture.mjs <url> <out-prefix> [--max 120] [--width 1440] [--theme light]");
  process.exit(1);
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const dir = mkdtempSync(join(tmpdir(), "persona-capture-"));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
  "--headless=new", "--disable-gpu", "--hide-scrollbars", `--user-data-dir=${dir}`,
  `--window-size=${width},1000`, "--remote-debugging-port=0", "about:blank",
], { stdio: "ignore" });

const cleanup = async () => {
  chrome.kill();
  await sleep(300);
  rmSync(dir, { recursive: true, force: true });
};

try {
  // Chrome writes the port it picked to DevToolsActivePort.
  const portFile = join(dir, "DevToolsActivePort");
  let port;
  for (let i = 0; i < 100 && !port; i++) {
    if (existsSync(portFile)) port = readFileSync(portFile, "utf8").split("\n")[0].trim();
    if (!port) await sleep(100);
  }
  if (!port) throw new Error("Chrome did not start");

  let targets = [];
  for (let i = 0; i < 50 && !targets.length; i++) {
    try { targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json(); } catch {}
    if (!targets.length) await sleep(100);
  }
  const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener("open", r));
  let id = 0;
  const pending = new Map();
  ws.addEventListener("message", (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
  });
  const send = (method, params = {}) => new Promise((r) => {
    const i = ++id;
    pending.set(i, r);
    ws.send(JSON.stringify({ id: i, method, params }));
  });
  const evaluate = async (expression) =>
    (await send("Runtime.evaluate", { expression, returnByValue: true })).result.result.value;

  await send("Page.enable");
  await send("Emulation.setDeviceMetricsOverride", { width, height: 1000, deviceScaleFactor: 1, mobile: width < 640 });
  await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: theme }] });

  const want = new URL(url);
  const started = Date.now();
  await send("Page.navigate", { url });

  let ready = false;
  while (Date.now() - started < maxMs) {
    await sleep(250);
    const state = await evaluate(`({href: location.href, loading: document.body ? document.body.innerText.includes("Loading the data...") : true, connected: !!document.querySelector(".phx-connected")})`);
    if (!state) continue;
    const here = new URL(state.href);
    if (here.host === want.host && here.pathname === want.pathname && state.connected && !state.loading) {
      ready = true;
      break;
    }
  }
  const loadMs = Date.now() - started;
  await sleep(1000);

  const text = await evaluate("document.querySelector('main')?.innerText || document.body.innerText");
  const href = await evaluate("location.href");
  writeFileSync(`${out}.txt`, `URL: ${href}\nREQUESTED: ${url}\nDATA READY: ${ready ? `${(loadMs / 1000).toFixed(1)} s` : `no, gave up after ${maxMs / 1000} s`}\nWIDTH: ${width}\n\n${text}`);
  const shot = await send("Page.captureScreenshot", { format: "png", captureBeyondViewport: true });
  writeFileSync(`${out}.png`, Buffer.from(shot.result.data, "base64"));
  console.log(`${out}.txt ${out}.png ${ready ? `ready in ${(loadMs / 1000).toFixed(1)} s` : "NOT READY"}`);
  ws.close();
  await cleanup();
  process.exit(ready ? 0 : 2);
} catch (error) {
  console.error(String(error));
  await cleanup();
  process.exit(1);
}
