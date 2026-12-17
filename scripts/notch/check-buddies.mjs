#!/usr/bin/env node
// Checks that a buddy in docs/design/animations/buddies.js paints everywhere it must
// and that its moments give finite poses, through the headless Chrome
// scripts/notch/readme-media.mjs drives. No packages.
//
//   node scripts/notch/check-buddies.mjs <key>        e.g. orc, cat
import { launch, evaluate, open } from './readme-media.mjs';

const who = process.argv[2];
if (!who) { console.error('usage: node scripts/notch/check-buddies.mjs <key>'); process.exit(2) }
const fail = [];
const check = (ok, what) => { if (!ok) fail.push(what) };

const cdp = await launch();
try {
  await open(cdp, 'docs/design/animations/buddy-roster.html');
  const r = await evaluate(cdp, `(() => {
    const C = CHARS[${JSON.stringify(who)}];
    if (!C) return { missing: true };
    const errors = [], sig = Object.keys(C.emotes || {}).filter(k => !(k in EMOTES));
    let above = null;
    // A bot's radius is 30 % of its canvas; the mailbox morph is the page's, taken by a "main" bot.
    for (const R of [12, 48, 150]) for (const state of Object.keys(STATES)) for (const m of [0, 1]) {
      try {
        const c = document.createElement('canvas'); c.width = c.height = Math.round(R / .3);
        const b = new Bot(c, { who: ${JSON.stringify(who)}, state, follow: false });
        // The roster page reads its morph from the slider, so the slider is what sets it.
        b.main = true; ui.mbMorph.value = m; b.draw(0.3); b.main = false;
        if (R === 150 && state === 'idle' && m === 0) {
          // Ink above the body's top edge, left and right of centre: a hat, horns, ears that stick up.
          const W = c.width, top = Math.floor(W / 2 + R * ((C.P.cy || 0) - C.P.hh) - 2);
          const d = c.getContext('2d').getImageData(0, 0, W, top).data;
          let left = 0, right = 0; for (let i = 3; i < d.length; i += 4) if (d[i] > 0) { ((i >> 2) % W) < W / 2 ? left++ : right++ }
          above = { left, right };
        }
      } catch (e) { errors.push(R + ' ' + state + ' m' + m + ': ' + e.message) }
    }
    ui.mbMorph.value = 0;
    return { errors, sig, last: ORDER[ORDER.length - 1], above };
  })()`);
  check(!r.missing, `CHARS.${who} exists`);
  if (!r.missing) {
    check(r.errors.length === 0, `paints everywhere: ${r.errors.slice(0, 3).join('; ')}`);
    check(r.sig.length >= 1, `has a signature emote (found ${r.sig.join(', ') || 'none'})`);
    if (who === 'orc') {
      check(r.last === 'orc', `ORDER ends with orc (ends with ${r.last})`);
      check(r.above && r.above.left > 50 && r.above.right > 50, `ink above the body on both sides, the horns (${JSON.stringify(r.above)})`);
    }
  }

  // The moments page: the greeting and the drop give finite poses, settle where the island expects, and draw.
  await open(cdp, 'docs/design/animations/buddy-moments.html');
  const m = await evaluate(cdp, `(() => {
    const M = MOMENTS[${JSON.stringify(who)}]; if (!M) return { missing: true };
    const fin = p => p && ['x','y','s'].every(k => Number.isFinite(p[k]));
    const bad = [], c = document.createElement('canvas'); c.width = 640; c.height = 250; const X = c.getContext('2d');
    for (let t = 0; t <= G.T.end + G.T.collapse; t += .05) {
      let p; try { p = M.greet.pose(t) } catch (e) { bad.push('greet ' + t.toFixed(2) + ': ' + e.message); continue }
      if (!fin(p)) bad.push('greet ' + t.toFixed(2));
      try { M.greet.back && M.greet.back(X, t); M.greet.front && M.greet.front(X, t, undefined, p) } catch (e) { bad.push('greet draw ' + t.toFixed(2) + ': ' + e.message) }
    }
    const s = M.greet.pose(G.T.settle), dx = Math.abs(s.x - G.REST.x), dy = Math.abs(s.y - G.REST.y);
    for (let t = 0; t <= D.T.choose + 1; t += .05) {
      let p; try { p = M.drop.pose(t) } catch (e) { bad.push('drop ' + t.toFixed(2) + ': ' + e.message); continue }
      if (!fin(p)) bad.push('drop ' + t.toFixed(2));
      try { M.drop.back && M.drop.back(X, t); M.drop.front && M.drop.front(X, t, undefined, p) } catch (e) { bad.push('drop draw ' + t.toFixed(2) + ': ' + e.message) }
    }
    return { bad, dx, dy };
  })()`);
  check(!m.missing, `MOMENTS.${who} exists`);
  if (!m.missing) {
    check(m.bad.length === 0, `moments give finite poses and draw: ${m.bad.slice(0, 3).join('; ')}`);
    check(m.dx <= 2 && m.dy <= 2, `greeting settles at REST (off by ${m.dx?.toFixed(1)}, ${m.dy?.toFixed(1)})`);
  }
} finally { await cdp.close() }

if (fail.length) { console.error(`check-buddies ${who}: ${fail.length} failed\n  ` + fail.join('\n  ')); process.exit(1) }
console.log(`check-buddies ${who}: ok`);
