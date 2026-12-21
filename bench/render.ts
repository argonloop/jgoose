// Renders bench/results.excalidraw to SVG + PNG with Excalidraw's own exportToSvg in headless Chrome (DevTools protocol).
// Usage (from repo root): bun bench/render.ts bench/results.svg bench/results.png
// Serves bench/ on 127.0.0.1:8765 itself; needs Google Chrome and network access to esm.sh.
import { spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const server = Bun.serve({ port: 8765, hostname: "127.0.0.1", fetch(req) { const p = new URL(req.url).pathname; return new Response(Bun.file(import.meta.dir + (p === "/scene.json" ? "/results.excalidraw" : "/render.html"))); } });
const CH = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
try {
  const profile = await mkdtemp(join(tmpdir(), "jgoose-render-chrome-"));
  try {
    // Chrome reads NUL-terminated CDP messages on fd 3 and replies on fd 4.
    const proc = spawn(CH, ["--headless=new", "--disable-gpu", "--remote-debugging-pipe", `--user-data-dir=${profile}`, "--window-size=1600,1200", "about:blank"], { stdio: ["ignore", "ignore", "inherit", "pipe", "pipe"] });
    const [, , , input, output] = proc.stdio;
    let failure: Error | undefined;
    let pending: { id: number; resolve: (result: any) => void; reject: (error: Error) => void } | undefined;
    const fail = (error: Error) => {
      failure ??= error;
      pending?.reject(failure);
    };
    proc.on("error", fail);
    proc.once("exit", (code, signal) => fail(new Error(`Chrome exited (${signal ?? code})`)));
    const closed = new Promise<void>(resolve => proc.once("close", () => resolve()));

    try {
      if (!input || !output) throw new Error("Chrome debugger pipes unavailable");
      input.on("error", fail);
      output.on("error", fail);
      output.once("close", () => fail(new Error("Chrome debugger pipe closed")));
      let buffer = "";
      output.setEncoding("utf8");
      output.on("data", (chunk: string) => {
        buffer += chunk;
        let end: number;
        while ((end = buffer.indexOf("\0")) !== -1) {
          const frame = buffer.slice(0, end);
          buffer = buffer.slice(end + 1);
          try {
            const message = JSON.parse(frame);
            if (pending && message.id === pending.id) {
              if (message.error) pending.reject(new Error(message.error.message));
              else pending.resolve(message.result);
            }
          } catch (error) {
            fail(new Error("Invalid Chrome debugger response", { cause: error }));
          }
        }
      });

      let id = 0;
      let sessionId: string | undefined;
      // Rendering awaits each command before sending the next one.
      const send = async (method: string, params = {}) => {
        if (failure) throw failure;
        const request = { id: ++id, method, params, sessionId };
        const reply = Promise.withResolvers<any>();
        pending = { id, resolve: reply.resolve, reject: reply.reject };
        const timeout = setTimeout(() => fail(new Error(`Chrome debugger timed out on ${method}`)), 15_000);
        try {
          input.write(JSON.stringify(request) + "\0");
          return await reply.promise;
        } finally {
          clearTimeout(timeout);
          pending = undefined;
        }
      };

      const { targetId } = await send("Target.createTarget", { url: "about:blank" });
      ({ sessionId } = await send("Target.attachToTarget", { targetId, flatten: true }));
      const ev = async (expr: string) => {
        const { result, exceptionDetails } = await send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true });
        if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
        return result.value;
      };
      await send("Page.enable");
      await send("Page.navigate", { url: "http://127.0.0.1:8765/render.html" });
      let title = "";
      for (let i = 0; i < 120; i++) { await Bun.sleep(500); title = await ev("document.title"); if (title === "DONE" || title.startsWith("ERR")) break; }
      if (title !== "DONE") throw new Error(`Render failed (${title}): ${await ev("document.getElementById('err')?.textContent")}`);
      await Bun.sleep(1500); // fonts
      const svg = await ev("document.querySelector('#out svg').outerHTML");
      const dims = await ev("(()=>{const s=document.querySelector('#out svg');return [s.width.baseVal.value, s.height.baseVal.value]})()");
      await send("Emulation.setDeviceMetricsOverride", { width: Math.ceil(dims[0]), height: Math.ceil(dims[1]), deviceScaleFactor: 2, mobile: false });
      await Bun.sleep(800);
      const { data } = await send("Page.captureScreenshot", { format: "png", clip: { x: 0, y: 0, width: dims[0], height: dims[1], scale: 1 } });
      await Bun.write(process.argv[2], svg);
      await Bun.write(process.argv[3], Buffer.from(data, "base64"));
      console.log("ok", dims, svg.length);
    } finally {
      input?.destroy();
      output?.destroy();
      if (proc.pid && proc.exitCode === null && proc.signalCode === null) proc.kill();
      const forceKill = setTimeout(() => {
        if (proc.pid && proc.exitCode === null && proc.signalCode === null) proc.kill("SIGKILL");
      }, 1000);
      try { await closed; } finally { clearTimeout(forceKill); }
    }
  } finally {
    await rm(profile, { recursive: true, force: true });
  }
} finally {
  server.stop(true);
}
