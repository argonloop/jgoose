// Renders bench/results.excalidraw to SVG + PNG with Excalidraw's own exportToSvg in headless Chrome (DevTools protocol).
// Usage (from repo root): bun bench/render.ts bench/results.svg bench/results.png
// Serves bench/ on 127.0.0.1:8765 itself; needs Google Chrome and network access to esm.sh.
const server = Bun.serve({ port: 8765, hostname: "127.0.0.1", fetch(req) { const p = new URL(req.url).pathname; return new Response(Bun.file(import.meta.dir + (p === "/scene.json" ? "/results.excalidraw" : "/render.html"))); } });
const CH = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const proc = Bun.spawn([CH, "--headless=new", "--disable-gpu", "--remote-debugging-port=9333", `--user-data-dir=${require("os").tmpdir()}/jgoose-render-chrome`, "--window-size=1600,1200", "about:blank"], { stderr: "ignore", stdout: "ignore" });
let ws: WebSocket | null = null;
for (let i = 0; i < 50 && !ws; i++) {
  await Bun.sleep(200);
  try { const t = await (await fetch("http://127.0.0.1:9333/json")).json(); const p = t.find((x: any) => x.type === "page"); if (p) ws = new WebSocket(p.webSocketDebuggerUrl); } catch {}
}
await new Promise(r => ws!.onopen = r);
let id = 0; const pending = new Map<number, (v: any) => void>();
ws!.onmessage = (e) => { const m = JSON.parse(e.data as string); if (m.id && pending.has(m.id)) { pending.get(m.id)!(m); pending.delete(m.id); } };
const send = (method: string, params: any = {}) => new Promise<any>(r => { const i = ++id; pending.set(i, r); ws!.send(JSON.stringify({ id: i, method, params })); });
const ev = async (expr: string) => (await send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true })).result?.result?.value;
await send("Page.enable");
await send("Page.navigate", { url: "http://127.0.0.1:8765/render.html" });
let title = "";
for (let i = 0; i < 120; i++) { await Bun.sleep(500); title = await ev("document.title"); if (title === "DONE" || title === "ERR") break; }
if (title !== "DONE") { console.log("render failed:", title, await ev("document.getElementById('err')?.textContent")); proc.kill(); server.stop(); process.exit(1); }
await Bun.sleep(1500); // fonts
const svg = await ev("document.querySelector('#out svg').outerHTML");
await Bun.write(process.argv[2], svg);
const dims = await ev("(()=>{const s=document.querySelector('#out svg');return [s.width.baseVal.value, s.height.baseVal.value]})()");
await send("Emulation.setDeviceMetricsOverride", { width: Math.ceil(dims[0]), height: Math.ceil(dims[1]), deviceScaleFactor: 2, mobile: false });
await Bun.sleep(800);
const shot = await send("Page.captureScreenshot", { format: "png", clip: { x: 0, y: 0, width: dims[0], height: dims[1], scale: 1 } });
await Bun.write(process.argv[3], Buffer.from(shot.result.data, "base64"));
console.log("ok", dims, svg.length);
proc.kill(); server.stop(); process.exit(0);
