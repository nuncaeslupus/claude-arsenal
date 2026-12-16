// The README demo: `make demo` runs this to write demo/demo.gif.
// Starts the app, drives a short scenario with visible pauses, records it with
// Playwright and turns the video into a GIF with ffmpeg. Show the result, not
// the setup; keep it 15-30 s, offline, no secrets.
//
// Locally: CHROME_PATH=/path/to/chrome node demo/record.mjs
// In CI `make demo` runs `npx playwright install --with-deps chromium` first.
import { spawn, execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright";

const PORT = 4173;
const URL = `http://127.0.0.1:${PORT}/`;
const size = { width: 1280, height: 800 };

// TODO: the command that serves the built app on PORT.
const server = spawn("npx", ["vite", "preview", "--port", String(PORT), "--strictPort"], {
  stdio: "ignore",
});
const videoDir = mkdtempSync(join(tmpdir(), "demo-"));
try {
  for (let i = 0; i < 60; i++) {
    try {
      if ((await fetch(URL)).ok) break;
    } catch {}
    await new Promise((r) => setTimeout(r, 500));
  }
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || undefined });
  const context = await browser.newContext({ viewport: size, recordVideo: { dir: videoDir, size } });
  const page = await context.newPage();
  await page.goto(URL);
  await page.waitForTimeout(1500);
  // TODO: the scenario, e.g. await page.getByRole("button", { name: "Try the sample" }).click();
  await page.waitForTimeout(3000);
  await context.close();
  await browser.close();
  const webm = join(videoDir, readdirSync(videoDir).find((f) => f.endsWith(".webm")));
  execFileSync("ffmpeg", [
    "-v", "error", "-y", "-i", webm, "-vf",
    "fps=12,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128[p];[b][p]paletteuse=dither=bayer",
    "demo/demo.gif",
  ]);
} finally {
  server.kill();
  rmSync(videoDir, { recursive: true, force: true });
}
