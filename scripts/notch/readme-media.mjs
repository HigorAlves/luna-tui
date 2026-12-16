#!/usr/bin/env node
// Renders the README's pictures from the design studies: each buddy's
// greeting and file drop (docs/design/animations/buddy-moments.html, scrubbed frame
// by frame on its virtual clock), the roster's state strip and the island
// study's desktops, as GIFs in docs/notch/readme/. Needs Google Chrome and ffmpeg;
// no packages.
//
//   node scripts/notch/readme-media.mjs
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const out = join(root, 'docs/notch/readme');
const CHROME = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const FPS = 20;

// ---- a headless Chrome, spoken to over the DevTools protocol ----
async function launch() {
  const profile = mkdtempSync(join(tmpdir(), 'luna-readme-'));
  const port = 9300 + Math.floor(Math.random() * 500);
  const proc = spawn(CHROME, ['--headless=new', `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`,
    '--allow-file-access-from-files', '--hide-scrollbars', '--force-device-scale-factor=1', 'about:blank'], { stdio: 'ignore' });
  let target;
  for (let i = 0; i < 100 && !target; i++) {
    await new Promise(r => setTimeout(r, 100));
    try { target = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === 'page') } catch {}
  }
  if (!target) throw new Error('Chrome did not start');
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((ok, no) => { ws.onopen = ok; ws.onerror = no });
  let id = 0; const waiting = new Map(), listeners = [];
  ws.onmessage = e => {
    const m = JSON.parse(e.data);
    if (m.id && waiting.has(m.id)) { const { ok, no } = waiting.get(m.id); waiting.delete(m.id); m.error ? no(new Error(m.error.message)) : ok(m.result) }
    else if (m.method) for (const l of listeners) l(m);
  };
  const send = (method, params = {}) => new Promise((ok, no) => { const n = ++id; waiting.set(n, { ok, no }); ws.send(JSON.stringify({ id: n, method, params })) });
  const once = method => new Promise(ok => { const l = m => { if (m.method === method) { listeners.splice(listeners.indexOf(l), 1); ok(m.params) } }; listeners.push(l) });
  const close = async () => {
    ws.close();
    const exited = new Promise(r => proc.once('exit', r));
    proc.kill();
    await exited;
    rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  };
  return { send, once, close };
}

async function evaluate(cdp, expression) {
  const r = await cdp.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text);
  return r.result.value;
}

async function open(cdp, file, hash = '') {
  await cdp.send('Page.enable');
  const loaded = cdp.once('Page.loadEventFired');
  await cdp.send('Page.navigate', { url: pathToFileURL(join(root, file)).href + hash });
  await loaded;
}

function writeFrame(dir, n, dataURL) {
  writeFileSync(join(dir, String(n).padStart(4, '0') + '.png'), Buffer.from(dataURL.split(',')[1], 'base64'));
}

// ---- frames into a GIF: one palette for the whole clip ----
function gif(frames, file, { width, fps = FPS, filters = '' } = {}) {
  const scale = width ? `scale=${width}:-1:flags=lanczos,` : '';
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-framerate', String(fps), '-i', join(frames, '%04d.png'),
    '-vf', `${filters}${scale}split[a][b];[a]palettegen=max_colors=192:stats_mode=full[p];[b][p]paletteuse=dither=sierra2_4a`,
    '-loop', '0', file]);
  console.log(`${file.replace(root + '/', '')}  ${(statSync(file).size / 1024).toFixed(0)} KB`);
}

export { launch, evaluate, open, writeFrame, gif, desks, framesAt, slideshow, islandTabs, root, out, FPS };

// ---- the pictures ----
const BUDDIES = ['luna', 'buddy', 'ghost', 'cat', 'sol', 'owl', 'flame', 'cactus', 'terminal', 'kai', 'clip', 'orc'];

/** One buddy's moment (`greet` or `drop`), scrubbed frame by frame, cropped to the island. */
async function moment(cdp, who, which, { from = 0, to, fps = FPS, crop }) {
  await evaluate(cdp, `sel = ${JSON.stringify(who)}; load(); ${which}.playing = false; 1`);
  const dir = mkdtempSync(join(tmpdir(), `luna-${which}-`));
  const n = Math.round((to - from) * fps);
  for (let i = 0; i <= n; i++) {
    writeFrame(dir, i, await evaluate(cdp, `(() => {
      ${which}.t = ${from + i / fps}; ${which}.paint();
      const src = document.getElementById(${JSON.stringify(which)}), c = document.createElement('canvas');
      c.width = src.width; c.height = ${crop};
      c.getContext('2d').drawImage(src, 0, 0);
      return c.toDataURL();
    })()`));
  }
  return dir;
}

/** Screenshots of `selector` while the page's own clock runs on Chrome's virtual time. */
async function live(cdp, selector, { seconds, fps = 15 }) {
  const clip = await evaluate(cdp, `(() => { const e = document.querySelector(${JSON.stringify(selector)}); e.scrollIntoView(); const r = e.getBoundingClientRect(); return {x:r.left+scrollX, y:r.top+scrollY, width:r.width, height:r.height, scale:1} })()`);
  const dir = mkdtempSync(join(tmpdir(), 'luna-live-'));
  await cdp.send('Emulation.setVirtualTimePolicy', { policy: 'pause' });
  for (let i = 0; i < seconds * fps; i++) {
    const tick = cdp.once('Emulation.virtualTimeBudgetExpired');
    await cdp.send('Emulation.setVirtualTimePolicy', { policy: 'advance', budget: 1000 / fps });
    await tick;
    writeFrame(dir, i, 'data:,' + (await cdp.send('Page.captureScreenshot', { format: 'png', clip })).data);
  }
  return dir;
}

/** Element screenshots of the island study's mock desktops, by index. With
 *  `height`, each chosen desk is made that tall for the captures and put back
 *  after: the island sits at the desk's top, so a shorter view only gets more
 *  desktop under it, and the frames of a slideshow come out the same size. */
async function desks(cdp, indexes, { height } = {}) {
  const setHeight = h => evaluate(cdp, `[...document.querySelectorAll('.desk')].forEach((d, i) => { if (${JSON.stringify(indexes)}.includes(i)) d.style.height = ${JSON.stringify(h)} }); 1`);
  if (height) await setHeight(`${height}px`);
  const rects = await evaluate(cdp, `[...document.querySelectorAll('.desk')].map(d => { const r = d.getBoundingClientRect(); return {x:r.left+scrollX, y:r.top+scrollY, width:r.width, height:r.height, scale:1} })`);
  const dir = mkdtempSync(join(tmpdir(), 'luna-desk-'));
  for (const [n, i] of indexes.entries())
    writeFrame(dir, n, 'data:,' + (await cdp.send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: rects[i] })).data);
  if (height) await setHeight('');
  return dir;
}

/** Where the island study's frames are among its desks, by name (`data-f`):
 *  a frame added elsewhere in the study never shifts a picture. */
async function framesAt(cdp, names) {
  const at = await evaluate(cdp, `(() => { const desks = [...document.querySelectorAll('.desk')];
    return ${JSON.stringify(names)}.map(n => desks.indexOf(document.querySelector('.fr[data-f="' + n + '"] .desk'))); })()`);
  const missing = names.filter((_, i) => at[i] < 0);
  if (missing.length) throw new Error(`The island study has no frame ${missing.join(', ')}`);
  return at;
}

/** Desktop stills shown one after another, 2.4 s each. The frame directory
 *  it makes goes on `temp` before ffmpeg runs, so a failure still cleans up. */
function slideshow(frames, file, temp) {
  const slides = mkdtempSync(join(tmpdir(), 'luna-slides-')); temp.push(slides);
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-framerate', '1/2.4', '-i', join(frames, '%04d.png'), '-vf', 'scale=680:-1:flags=lanczos,fps=10', join(slides, '%04d.png')]);
  gif(slides, file, { fps: 10 });
}

/** The rest of the island: Sessions, GitHub and Focus, on the busy day. The
 *  island study must already be open on #luna-busy. */
async function islandTabs(cdp, temp) {
  const d = await desks(cdp, await framesAt(cdp, ['sessions', 'github', 'focus']), { height: 284 }); temp.push(d);   // Sessions and GitHub are 248 + 36 tall; Focus is raised to match
  slideshow(d, join(out, 'island-tabs.gif'), temp);
}

async function main() {
  mkdirSync(out, { recursive: true });
  const cdp = await launch();
  await cdp.send('Emulation.setDeviceMetricsOverride', { width: 1400, height: 900, deviceScaleFactor: 2, mobile: false });
  const temp = [];
  try {
    // Luna's hello, and the island folding away after it.
    await open(cdp, 'docs/design/animations/buddy-moments.html');
    const greetTo = await evaluate(cdp, 'G.T.end + G.T.collapse + .4');
    let d = await moment(cdp, 'luna', 'greet', { to: greetTo, crop: 300 }); temp.push(d);
    gif(d, join(out, 'hello-luna.gif'), { width: 640 });

    // Every buddy's hello at once, three across, four down.
    const tiles = [];
    for (const who of BUDDIES) { const t = await moment(cdp, who, 'greet', { to: greetTo, fps: 12, crop: 300 }); temp.push(t); tiles.push(t) }
    const inputs = tiles.flatMap(t => ['-framerate', '12', '-i', join(t, '%04d.png')]);
    const scaled = tiles.map((_, i) => `[${i}]scale=320:-1:flags=lanczos[t${i}]`).join(';');
    const layout = tiles.map((_, i) => `${(i % 3) * 332}_${Math.floor(i / 3) * 87}`).join('|');   // 12 pt between tiles
    d = mkdtempSync(join(tmpdir(), 'luna-grid-')); temp.push(d);
    execFileSync('ffmpeg', ['-v', 'error', '-y', ...inputs, '-filter_complex',
      `${scaled};${tiles.map((_, i) => `[t${i}]`).join('')}xstack=inputs=${tiles.length}:layout=${layout}:fill=0x0B0D12`,
      join(d, '%04d.png')]);
    gif(d, join(out, 'hellos.gif'), { fps: 12 });

    // Miso and the file: if it fits, it sits.
    d = await moment(cdp, 'cat', 'drop', { to: await evaluate(cdp, 'D.T.end'), fps: 15, crop: 352 }); temp.push(d);
    gif(d, join(out, 'drop-miso.gif'), { width: 640, fps: 15 });

    // What the ring says, state by state.
    await open(cdp, 'docs/design/animations/buddy-roster.html', '#luna');
    d = await live(cdp, '#stateStrip', { seconds: 4 }); temp.push(d);
    gif(d, join(out, 'states.gif'), { width: 880, fps: 15 });
    await cdp.send('Emulation.setVirtualTimePolicy', { policy: 'advance' });

    // The island: closed with something waiting, then what it asks.
    await open(cdp, 'docs/design/island/island-redesign.html', '#luna-busy');
    await new Promise(r => setTimeout(r, 800));
    d = await desks(cdp, [1]); temp.push(d);
    execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', join(d, '0000.png'), '-vf', 'scale=720:-1:flags=lanczos', join(out, 'island-closed.png')]);
    d = await desks(cdp, await framesAt(cdp, ['approval', 'question', 'finished'])); temp.push(d);
    slideshow(d, join(out, 'island-asks.gif'), temp);

    // The rest of the island: every session, GitHub, the focus timer.
    await islandTabs(cdp, temp);
  } finally {
    await cdp.close();
    for (const t of temp) rmSync(t, { recursive: true, force: true });
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) await main();
