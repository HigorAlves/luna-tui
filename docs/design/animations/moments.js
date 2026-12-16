/*
  moments.js — every buddy's own greeting and file drop. Loaded after
  buddies.js by buddy-moments.html.

  A moment is a timeline: where the buddy is and how it looks at time t
  (its pose), props drawn behind and in front of it, and cues that play the
  engine's emotes and waves at set times. The island around it — growing out
  of the notch, the drop zone, the progress, the collapse — is shared, so
  every buddy fits the same island timing; what happens inside is its own.

  The engine runs on a virtual clock (CLOCK) and seeded randomness, so a
  frame can be replayed exactly: scrubbing replays from zero.
*/

/* ---------------- determinism ---------------- */
let _seed = 1;
const srand = s => { _seed = (s >>> 0) || 1 };
function rand(){ _seed = (_seed + 0x6D2B79F5) >>> 0; let t = _seed; t = Math.imul(t ^ t >>> 15, t | 1); t ^= t + Math.imul(t ^ t >>> 7, t | 61); return ((t ^ t >>> 14) >>> 0) / 4294967296 }
Math.random = rand;   // the engine's blinks and particles replay identically
/** A fixed table of random values, the same every time. */
function table(n, seed, f){ const keep = _seed; srand(seed); const out = Array.from({length:n}, (_, i) => f(i, rand)); _seed = keep; return out }

/* ---------------- timing helpers ---------------- */
/** Keyframes: [[t, value, ease?], …] — the ease shapes the segment arriving at that key. */
function kf(t, keys, ease = E.inOut){
  if(t <= keys[0][0]) return keys[0][1];
  for(let i = 1; i < keys.length; i++) if(t <= keys[i][0]){ const k = seg(t, keys[i-1][0], keys[i][0]); return lerp(keys[i-1][1], keys[i][1], (keys[i][2] || ease)(k)) }
  return keys[keys.length-1][1];
}
const Eb = t => { const c1 = 1.70158, c3 = c1 + 1; return 1 + c3*Math.pow(t-1,3) + c1*Math.pow(t-1,2) };
/** 0 → 1 → 0 over [a, b]. */
const bump = (t, a, b) => (t <= a || t >= b) ? 0 : Math.sin(Math.PI*seg(t, a, b));
/** A jump from y0 to y1 peaking h above the higher end, over [a, b]. */
function arc(t, a, b, y0, y1, h){ const u = seg(t, a, b); return lerp(y0, y1, u) - h*4*u*(1-u) }
/** A spring settling on 1 from 0, for things that pop in. */
const pop = (t, a, d = .32) => Eb(seg(t, a, a + d));

/* ---------------- drawing helpers ---------------- */
function text(X, s, x, y, size, weight, color, align = 'left', base = 'middle'){
  X.font = `${weight} ${size}px -apple-system, system-ui, sans-serif`; X.fillStyle = color; X.textAlign = align; X.textBaseline = base; X.fillText(s, x, y);
}
function mono(X, s, x, y, size, color, align = 'left'){
  X.font = `600 ${size}px ui-monospace, Menlo, monospace`; X.fillStyle = color; X.textAlign = align; X.textBaseline = 'middle'; X.fillText(s, x, y);
}
function glowDot(X, x, y, r, col, a = 1){
  const g = X.createRadialGradient(x, y, 0, x, y, r); g.addColorStop(0, rgba(col, a)); g.addColorStop(1, rgba(col, 0));
  X.fillStyle = g; X.beginPath(); X.arc(x, y, r, 0, TAU); X.fill();
}
function star4(X, x, y, r, rot, col, a){
  X.save(); X.translate(x, y); X.rotate(rot); X.globalAlpha *= a; X.fillStyle = col; X.beginPath();
  for(let i = 0; i < 8; i++){ const rr2 = i % 2 ? r*.28 : r, an = i*Math.PI/4; X.lineTo(Math.cos(an)*rr2, Math.sin(an)*rr2) }
  X.closePath(); X.fill(); X.restore();
}
/** The dragged file: a page with a folded corner and a blue stripe. */
function drawDoc(X, cx, cy, sc = 1, rot = 0, a = 1, tint = null){
  const w = 34, h = 42, fold = 8;
  X.save(); X.translate(cx, cy); X.rotate(rot); X.scale(sc, sc); X.globalAlpha *= a;
  X.fillStyle = tint || '#F4F4F6'; X.beginPath(); X.moveTo(-w/2+2, -h/2); X.lineTo(w/2-fold, -h/2); X.lineTo(w/2, -h/2+fold); X.lineTo(w/2, h/2-2);
  X.quadraticCurveTo(w/2, h/2, w/2-2, h/2); X.lineTo(-w/2+2, h/2); X.quadraticCurveTo(-w/2, h/2, -w/2, h/2-2); X.lineTo(-w/2, -h/2+2); X.quadraticCurveTo(-w/2, -h/2, -w/2+2, -h/2); X.fill();
  X.fillStyle = 'rgba(0,0,0,.16)'; X.beginPath(); X.moveTo(w/2-fold, -h/2); X.lineTo(w/2-fold, -h/2+fold); X.lineTo(w/2, -h/2+fold); X.fill();
  X.fillStyle = '#3B82F6'; rr(X, -w/2+w*.18, -h/2+h*.58, w*.64, h*.16, 2); X.fill();
  X.restore();
}
function drawCursor(X, c, down = false, a = 1){
  X.save(); X.translate(c.x, c.y); if(down) X.scale(.88, .88); X.globalAlpha *= a;
  X.fillStyle = '#fff'; X.strokeStyle = '#000'; X.lineWidth = 1.1; X.lineJoin = 'round';
  X.beginPath(); X.moveTo(0,0); X.lineTo(0,16); X.lineTo(4,12.4); X.lineTo(7,19); X.lineTo(9.6,17.8); X.lineTo(6.7,11.4); X.lineTo(11.6,11.4); X.closePath(); X.fill(); X.stroke(); X.restore();
}
/** A speech balloon above a point, typing its line in. */
function balloon(X, x, y, s, k, typed = 1){
  if(k <= .01) return;
  const fs = 12.5, shown = s.slice(0, Math.ceil(s.length*typed));
  X.font = `600 ${fs}px -apple-system, system-ui, sans-serif`;
  const w = X.measureText(s).width + 20, h = 26;
  X.save(); X.translate(x, y); X.scale(Eb(k), Eb(k)); X.globalAlpha *= Math.min(1, k*1.5);
  X.fillStyle = '#fff'; rr(X, -10, -h, w, h, 13); X.fill();
  X.beginPath(); X.moveTo(-2, -2); X.lineTo(-8, 7); X.lineTo(8, -2); X.fill();
  text(X, shown, 0, -h/2, fs, 600, '#16181E');
  X.restore();
}
/** Luna's hands, as the greeting has always drawn them; `wave` in seconds. */
function lunaHands(X, x, y, s, kL, kR, wave){
  const R = s/2, hw = R*1.0, hh = R*.95, hb = hh*2, P = CHARS.luna.P;
  const fill = (x0,y0,x1,y1) => { const g = X.createLinearGradient(x0,y0,x1,y1); g.addColorStop(0, P.top); g.addColorStop(1, P.bottom); return g };
  X.save(); X.translate(x, y);
  if(kL > .01){ const r = hb*.15*kL, hx = lerp(-hw*.35, -hw-hb*.22, kL), hy = lerp(hh*.85, hh*.62, kL) + (wave >= 0 ? Math.sin(wave*6)*hb*.02 : 0);
    X.fillStyle = fill(hx+r, hy-r, hx-r, hy+r); X.beginPath(); X.arc(hx, hy, r, 0, TAU); X.fill() }
  if(kR > .01){ const L = hb*.40*kR, T2 = hb*.22*kR; let hx = lerp(hw*.35, hw+hb*.20, kR), hy = lerp(hh*.85, hh*.20, kR), ang = -.61;
    if(wave >= 0){ const w = wave*TAU*2.5; ang += Math.sin(w)*.21; hy += Math.sin(w+.8)*hb*.04 }
    X.save(); X.translate(hx, hy); X.rotate(ang); X.fillStyle = fill(L/2, -T2/2, -L/2, T2/2); rr(X, -L/2, -T2/2, L, T2, T2/2); X.fill(); X.restore() }
  X.restore();
}

/* ---------------- the stage: one canvas, one buddy, one moment ---------------- */
const BOT_PX = 220, DT = 1/120;

class Stage {
  /** `frame(stage, t)` draws everything at t; the moment's cues and pose drive the engine. */
  constructor(canvas, W, H){
    this.cv = canvas; this.X = canvas.getContext('2d'); this.W = W; this.H = H;
    this.t = 0; this.def = null; this.key = null;
  }
  load(def, key){ this.def = def; this.key = key; this.reset() }
  reset(){
    this.t = 0; this.seed = 7; this.fired = 0; this.vt = 0;
    this.use();
    const c = document.createElement('canvas'); c.width = BOT_PX;
    this.bot = new Bot(c, {who: this.key, follow: false});
    this.cues = [...(this.def.cues || [])].sort((a, b) => a[0] - b[0]);
    this.done();
  }
  /** This stage's clock and randomness, while it runs. */
  use(){ CLOCK.now = () => this.vt*1000; _seed = this.seed }
  done(){ this.seed = _seed }
  advance(to){
    if(to < this.t - 1e-9) this.reset();
    this.use();
    while(this.t < to - 1e-9){
      const dt = Math.min(DT, to - this.t);
      this.t += dt; this.vt = this.t;
      while(this.fired < this.cues.length && this.cues[this.fired][0] <= this.t){ this.cues[this.fired][1](this.bot, this); this.fired++ }
      const p = this.def.pose(this.t, this);
      this.bot.look = p.look || {x:0, y:0};
      this.bot.fixedEye = p.eye || null;
      this.bot.update(dt, this.t);
    }
    this.done();
  }
  /** Draws the buddy as `p` places it: centre, size, squash about an anchor, turn, fade, clip. */
  buddy(p){
    const X = this.X; if(!p || (p.alpha ?? 1) <= .005 || p.s < 1) return;
    this.use(); this.bot.fixedEye = p.eye || null; this.bot.draw(this.t); this.done();
    const w = p.s/.6, ay = (p.ay ?? 0)*p.s;
    X.save();
    if(p.clip) { X.beginPath(); X.rect(p.clip.x ?? -1e4, p.clip.y0 ?? -1e4, p.clip.w ?? 2e4, (p.clip.y1 ?? 1e4) - (p.clip.y0 ?? -1e4)); X.clip() }
    X.globalAlpha *= p.alpha ?? 1;
    X.translate(p.x, p.y + ay); X.rotate(p.rot || 0); X.scale(p.sx ?? 1, p.sy ?? 1); X.translate(0, -ay);
    if(p.behind) p.behind(X, p);
    X.drawImage(this.bot.c, -w/2, -w/2, w, w);
    if(p.over) p.over(X, p);
    X.restore();
  }
}

/* ---------------- the greeting: the island opens, the buddy says hello ---------------- */
const G = {
  W:640, H:200, CX:320,
  NOTCH:{w:184, h:32}, BIG:{w:640, h:150}, SMALL:{w:288, h:32},
  CARD:{x:10, y:36, w:620, h:104, r:20},
  REST:{x:320, y:92, s:96}, FLOOR:132,
  T:{settle:3.015, ring:3.33, end:4.14, collapse:.36, loop:5.76},
};
G.EAR = {x:G.CX - G.SMALL.w/2 + 27, y:16, s:20};

/** The island's outline at t: out of the notch, open, then folding into compact. */
function greetIsland(t){
  const tc = G.T.end;
  // Eases out of the notch in half a second, with a 4 % swell past full size on the way.
  const k = seg(t, 0, .5), g = Math.sin(k*Math.PI/2) + 0.04*k*Math.sin(k*Math.PI);
  let w = lerp(G.NOTCH.w, G.BIG.w, g), h = lerp(G.NOTCH.h, G.BIG.h, g), r = lerp(12, 30, clamp(g, 0, 1)), card = seg(t, .18, .45);
  if(t > tc){ const e = E.inOut(seg(t, tc, tc + G.T.collapse)); w = lerp(G.BIG.w, G.SMALL.w, e); h = lerp(G.BIG.h, G.SMALL.h, e); r = lerp(30, 14, e); card *= 1 - seg(t, tc, tc + .18) }
  return {w, h, r, card};
}

/** Settling into the middle, the content look, a blink — then down into the compact island's ear. */
function greetPose(def, t, st){
  const T = G.T;
  if(t < T.settle) return def.pose(t, st);
  const a = def.pose(T.settle, st), R = {...G.REST, ...(def.rest || {})};
  const k = E.inOut(seg(t, T.settle, T.settle + .405));
  const p = {...a, x:lerp(a.x, R.x, k), y:lerp(a.y, R.y, k), s:lerp(a.s, R.s, k), sx:lerp(a.sx ?? 1, 1, k), sy:lerp(a.sy ?? 1, 1, k),
             rot:lerp(a.rot || 0, 0, k), alpha:lerp(a.alpha ?? 1, 1, k), clip:k > .5 ? null : a.clip, ay:0, eye:t < T.ring ? 'content' : null,
             look:{x:0, y:t < T.ring ? .25 : 0}, behind:k < .6 ? a.behind : null, over:k < .6 ? a.over : null};
  if(t > T.end){ const e = E.inOut(seg(t, T.end, T.end + T.collapse)); p.x = lerp(R.x, G.EAR.x, e); p.y = lerp(R.y, G.EAR.y, e); p.s = lerp(R.s, G.EAR.s, e) }
  return p;
}

const SHARED_GREET_CUES = [[G.T.ring, b => b.setState('working')]];

function drawGreeting(st, t){
  const X = st.X, def = st.def, K = st.cv.width/G.W;
  st.advance(t);
  X.setTransform(K, 0, 0, K, 0, 0); X.clearRect(0, 0, G.W, G.H);
  X.fillStyle = '#0B0D12'; X.fillRect(0, 0, G.W, G.H);
  const isl = greetIsland(t), ix = G.CX - isl.w/2;
  X.fillStyle = '#000'; X.beginPath(); X.moveTo(ix, 0); X.lineTo(ix + isl.w, 0); X.lineTo(ix + isl.w, isl.h - isl.r); X.quadraticCurveTo(ix + isl.w, isl.h, ix + isl.w - isl.r, isl.h);
  X.lineTo(ix + isl.r, isl.h); X.quadraticCurveTo(ix, isl.h, ix, isl.h - isl.r); X.closePath(); X.fill();
  X.save(); X.beginPath(); X.rect(ix, 0, isl.w, Math.max(isl.h, 40)); X.clip();
  if(isl.card > 0){
    X.save(); X.globalAlpha = isl.card; X.fillStyle = '#14161A'; rr(X, G.CARD.x, G.CARD.y, G.CARD.w, G.CARD.h, G.CARD.r); X.fill(); X.restore();
    X.save(); rr(X, G.CARD.x, G.CARD.y, G.CARD.w, G.CARD.h, G.CARD.r); X.clip(); X.globalAlpha = isl.card;
    if(def.back) def.back(X, t, st);
    X.restore();
  }
  const p = greetPose(def, t, st);
  st.buddy(p);
  if(def.front && t < G.T.end + .2){ X.save(); X.globalAlpha = 1 - seg(t, G.T.end, G.T.end + .2); def.front(X, t, st, p); X.restore() }
  X.restore();
  X.fillStyle = '#050506'; rr(X, G.CX - G.NOTCH.w/2, -12, G.NOTCH.w, G.NOTCH.h + 12, 12); X.fill();
  const beats = def.beats || [];
  let label = beats.length ? beats[0][1] : '';
  for(const [bt, l] of beats) if(t >= bt) label = l;
  if(t >= G.T.settle) label = 'Settles in the middle';
  if(t >= G.T.ring) label = 'The ring and pip appear';
  if(t >= G.T.end) label = 'Folds into the compact island';
  return label;
}

/* ---------------- the file drop: a file arrives, the buddy takes it its own way ---------------- */
const D = {
  W:640, H:250, ISL_H:176,
  CARD:{x:10, y:36, w:588, h:130, r:20},
  REST:{x:132, y:103, s:62}, CHOOSE:{x:62, y:103, s:52}, FLOOR:146,
  PATH:[[0,600,262],[.385,470,150],[.88,330,70],[1.375,210,50],[1.815,140,30],[2.145,140,30]],
  T:{lock:1.54, drop:2.145, prog0:3.355, prog1:5.555, back:6.325, choose:6.875, end:8.36},
  BAR:{x0:290, x1:575, y:116},
};
function cursorAt(t){
  const P = D.PATH;
  for(let i = 1; i < P.length; i++){ const [t0,x0,y0] = P[i-1], [t1,x1,y1] = P[i]; if(t <= t1){ const k = E.inOut(seg(t, t0, t1)); return {x:lerp(x0, x1, k), y:lerp(y0, y1, k)} } }
  const l = P[P.length-1]; return {x:l[1], y:l[2]};
}
/** Where the dragged file is while the cursor holds it. */
const heldFile = t => { const c = cursorAt(t); return {x:c.x, y:c.y + 16} };
function progressAt(t){
  if(t < D.T.prog0) return 0;
  const u = seg(t, D.T.prog0, D.T.prog1);
  return u < .4 ? .6*E.out(u/.4) : u < .85 ? .6 + .32*E.inOut((u-.4)/.45) : .92 + .08*E.in((u-.85)/.15);
}
/** The shared beats before the drop: the buddy notices the file, leans in, locks on. */
function approachPose(t){
  const c = heldFile(t), R = D.REST;
  const lean = seg(t, .33, 1.32)*clamp((c.x - R.x)*.12, -10, 22);
  const hop = -6*bump(t, D.T.lock, D.T.lock + .176);
  return {x:R.x + lean, y:R.y + hop, s:R.s, look:{x:clamp((c.x - R.x)/200, -1, 1), y:clamp((c.y - R.y)/140, -1, 1)}, eye:t > D.T.lock ? 'wide' : null};
}
/** After the buddy's success: over to the left, where the choose view puts it. */
function dropPose(def, t, st){
  const T = D.T;
  if(t < T.back) return def.pose(t, st);
  const a = def.pose(T.back, st), C = D.CHOOSE;
  const k = E.inOut(seg(t, T.back, T.choose));
  return {...a, x:lerp(a.x, C.x, k), y:lerp(a.y, C.y, k), s:lerp(a.s, C.s, k), sx:lerp(a.sx ?? 1, 1, k), sy:lerp(a.sy ?? 1, 1, k),
          rot:lerp(a.rot || 0, 0, k), alpha:lerp(a.alpha ?? 1, 1, k), clip:null, ay:0, look:{x:.6, y:0}, eye:null,
          behind:k < .5 ? a.behind : null, over:k < .5 ? a.over : null};
}

function drawDrop(st, t){
  const X = st.X, def = st.def, K = st.cv.width/D.W, T = D.T, C = D.CARD;
  st.advance(t);
  X.setTransform(K, 0, 0, K, 0, 0); X.clearRect(0, 0, D.W, D.H);
  X.fillStyle = '#0B0D12'; X.fillRect(0, 0, D.W, D.H);
  X.fillStyle = '#000'; rr(X, -30, -30, D.W + 60, D.ISL_H + 30, 30); X.fill();
  const prog = progressAt(t), success = seg(t, T.prog1, T.prog1 + .3)*(1 - seg(t, T.choose, T.choose + .5));
  const zone = 1 - seg(t, T.drop + .2, T.drop + .5), over = t > .25 && t < T.drop + .2;
  X.save(); rr(X, C.x, C.y, C.w, C.h, C.r); X.clip();
  X.fillStyle = '#121316'; X.fillRect(C.x, C.y, C.w, C.h);
  const wash = Math.max(over ? .3 : 0, .5*success);
  if(wash > 0){ const gw = X.createRadialGradient(C.x + C.w/2, C.y + C.h*1.3, 10, C.x + C.w/2, C.y + C.h*1.3, C.w*.6); gw.addColorStop(0, `rgba(20,195,124,${wash})`); gw.addColorStop(1, 'rgba(20,195,124,0)'); X.fillStyle = gw; X.fillRect(C.x, C.y, C.w, C.h) }
  if(def.back) def.back(X, t, st);
  X.restore();
  if(zone > 0){
    X.save(); X.globalAlpha = zone; X.setLineDash([6, 5]); X.lineWidth = 1.5; X.strokeStyle = over ? 'rgba(20,195,124,.55)' : 'rgba(255,255,255,.14)';
    rr(X, C.x + .75, C.y + .75, C.w - 1.5, C.h - 1.5, C.r); X.stroke(); X.setLineDash([]);
    text(X, 'Drop your files here', 250, 100, 13, 500, 'rgba(212,216,221,.9)'); X.restore();
  }
  const bar = seg(t, T.prog0 - .25, T.prog0)*(1 - seg(t, T.back, T.back + .25));
  if(bar > 0){
    const B = D.BAR;
    X.save(); X.globalAlpha = bar;
    text(X, prog < 1 ? 'Taking capture.png' : 'capture.png is safe', B.x0, B.y - 22, 12.5, 500, '#AEB1B6');
    text(X, Math.round(prog*100) + ' %', B.x1, B.y - 22, 12.5, 500, '#AEB1B6', 'right');
    X.fillStyle = 'rgba(255,255,255,.08)'; rr(X, B.x0, B.y - 2, B.x1 - B.x0, 4, 2); X.fill();
    if(prog > .005){ const g = X.createLinearGradient(B.x0, 0, B.x1, 0); g.addColorStop(0, '#309564'); g.addColorStop(1, '#14C37C'); X.fillStyle = g; rr(X, B.x0, B.y - 2, (B.x1 - B.x0)*prog, 4, 2); X.fill() }
    X.restore();
  }
  const choose = seg(t, T.choose - .2, T.choose + .2);
  if(choose > 0){ X.save(); X.globalAlpha = choose; X.translate(0, (1 - choose)*4);
    text(X, 'capture.png is ready.', 104, 86, 14, 600, '#F3F7FC'); text(X, 'What do you want to do with it?', 104, 106, 12.5, 400, '#9398A1'); X.restore() }
  const p = t < T.drop ? {...approachPose(t), ...(def.approach ? def.approach(t, st) : {})} : dropPose(def, t, st);
  st.buddy(p);
  if(def.front) def.front(X, t, st, p);
  if(t < T.drop) drawDoc(X, heldFile(t).x, heldFile(t).y, 1, 0, .94);
  const cur = t < T.drop + .1 ? cursorAt(t) : {x:cursorAt(T.drop).x + (t - T.drop - .1)*240, y:cursorAt(T.drop).y + (t - T.drop - .1)*160};
  const ca = 1 - seg(t, T.drop + .2, T.drop + .6);
  if(ca > 0) drawCursor(X, cur, t >= T.drop && t < T.drop + .12, ca);
  const beats = def.beats || [];
  let label = t < .25 ? 'The file approaches' : t < T.lock ? 'Notices it' : t < T.drop ? 'Locked on' : beats.length ? beats[0][1] : '';
  if(t >= T.drop) for(const [bt, l] of beats) if(t >= bt) label = l;
  if(t >= T.back) label = 'Over to the choices';
  return label;
}

/* ---------------- the moments ---------------- */
const MOMENTS = {};

/* Small reusable props */
const NIGHT = table(34, 11, (i, r) => ({x:G.CARD.x + 14 + r()*(G.CARD.w - 28), y:G.CARD.y + 8 + r()*G.CARD.h*.72, s:1 + r()*2.2, d:r()*1.2, f:2 + r()*3}));
function nightSky(X, t, a, rect = G.CARD){
  if(a <= 0) return;
  X.save(); X.globalAlpha *= a;
  const g = X.createLinearGradient(0, rect.y, 0, rect.y + rect.h); g.addColorStop(0, '#0B1230'); g.addColorStop(1, '#1A2350');
  X.fillStyle = g; X.fillRect(rect.x, rect.y, rect.w, rect.h);
  for(const s of NIGHT){ if(s.y > rect.y + rect.h) continue; const k = seg(t, .36 + s.d, .72 + s.d)*(.55 + .45*Math.sin(t*s.f + s.x)); X.fillStyle = `rgba(255,248,220,${k})`; X.beginPath(); X.arc(s.x, s.y, s.s*.6, 0, TAU); X.fill() }
  X.restore();
}
/** A burst of four-point sparkles from a point, over [t0, t0+d]. */
function sparkleBurst(X, t, t0, x, y, n, r, col = '#FFF4C2', d = .8, seed = 3){
  if(t < t0 || t > t0 + d) return;
  const k = seg(t, t0, t0 + d);
  for(const s of table(n, seed, (i, rr2) => ({a:i/n*TAU + rr2()*.5, v:.6 + rr2()*.6, s:.6 + rr2()*.7})))
    star4(X, x + Math.cos(s.a)*r*s.v*E.out(k), y + Math.sin(s.a)*r*s.v*E.out(k), 5*s.s*(1 - k*.6), k*2, col, 1 - k);
}

MOMENTS.luna = {
  greet: {
    title:'Moonrise',
    blurb:'Night falls on the card. Luna rises over the horizon, a shooting star crosses, and she waves.',
    beats:[[0, 'Night falls'], [.495, 'Moonrise'], [1.665, 'A shooting star — and a wave'], [2.475, 'She shines']],
    cues:[[1.665, b => { b.wave(); b.emitAt('txt', 1, {x:.7, y:-.45, vx:.14, vy:-.08, life:1.3, ch:'hi!'}) }], [2.475, b => b.emote('shine')], ...SHARED_GREET_CUES],
    pose(t){
      const rise = E.out(seg(t, .495, 1.665)), R = G.REST;
      const wave = t >= 1.665 && t < 2.97 ? t - 1.665 : -1;
      const kL = pop(t, 1.62, .198)*(1 - seg(t, 2.745, 2.97)), kR = pop(t, 1.656, .198)*(1 - seg(t, 2.772, 2.997));
      const star = seg(t, 1.8, 2.34);
      return {x:R.x, y:lerp(G.CARD.y + G.CARD.h + 56, R.y - 2, rise), s:R.s, rot:Math.sin(t*1.7)*.05*(1 - seg(t, 1.44, 1.8)),
              clip:{y1:G.CARD.y + G.CARD.h}, look:t < 1.8 ? {x:.15, y:-.55} : t < 2.385 ? {x:lerp(-.7, .8, star), y:-.4} : {x:0, y:0},
              behind:(X, p) => lunaHands(X, 0, 0, p.s, kL, kR, wave)};
    },
    back(X, t){
      const night = seg(t, .18, .54)*(1 - seg(t, 2.79, 3.33));
      nightSky(X, t, night);
      if(night > 0){ const h = X.createRadialGradient(G.CX, G.CARD.y + G.CARD.h + 30, 10, G.CX, G.CARD.y + G.CARD.h + 30, 260);
        h.addColorStop(0, `rgba(200,210,255,${.25*night*seg(t, .45, 1.26)})`); h.addColorStop(1, 'rgba(200,210,255,0)'); X.fillStyle = h; X.fillRect(G.CARD.x, G.CARD.y, G.CARD.w, G.CARD.h) }
      const k = seg(t, 1.8, 2.34);
      if(k > 0 && k < 1){ const x0 = 110, y0 = 52, x1 = 560, y1 = 92, hx = lerp(x0, x1, E.out(k)), hy = lerp(y0, y1, E.out(k)), tx = lerp(x0, x1, E.out(Math.max(0, k - .22))), ty = lerp(y0, y1, E.out(Math.max(0, k - .22)));
        const g = X.createLinearGradient(tx, ty, hx, hy); g.addColorStop(0, 'rgba(255,255,255,0)'); g.addColorStop(1, 'rgba(255,255,255,.95)');
        X.strokeStyle = g; X.lineWidth = 2.2; X.lineCap = 'round'; X.beginPath(); X.moveTo(tx, ty); X.lineTo(hx, hy); X.stroke(); glowDot(X, hx, hy, 6, WHITE, .9) }
    },
  },
  drop: {
    title:'Gravity well',
    blurb:'The file falls into orbit around Luna and spirals in. Stardust gathers around her as it is taken.',
    beats:[[D.T.drop, 'Pulled into orbit'], [3.245, 'Lands in a crater'], [D.T.prog0, 'Stardust gathers'], [D.T.prog1, 'She shines']],
    cues:[[3.245, b => b.emote('spin')], [D.T.prog1, b => b.emote('shine')]],
    orbit(t){
      const k = seg(t, D.T.drop, 3.245), R = D.REST, f0 = heldFile(D.T.drop);
      const a0 = Math.atan2(f0.y - R.y, f0.x - R.x), a = a0 + E.in(k)*TAU*1.6, r = lerp(Math.hypot(f0.x - R.x, f0.y - R.y), 4, E.in(k));
      return {x:R.x + Math.cos(a)*r, y:R.y + Math.sin(a)*r*.62, sc:lerp(1, .18, E.in(k)), rot:a + Math.PI/2, front:Math.sin(a) > 0, k};
    },
    pose(t){
      const R = D.REST, o = this.orbit(t);
      const look = t < 3.245 ? {x:clamp((o.x - R.x)/50, -1, 1), y:clamp((o.y - R.y)/40, -1, 1)} : {x:.0, y:-.1};
      return {x:R.x, y:R.y + Math.sin(t*2)*1.5, s:R.s, look, eye:t < 3.245 ? 'wide' : t < D.T.prog1 ? 'content' : null};
    },
    back(X, t){ const o = this.orbit(t); if(t >= D.T.drop && t < 3.245 && !o.front) drawDoc(X, o.x, o.y, o.sc, o.rot*.3) },
    front(X, t){
      const R = D.REST, o = this.orbit(t);
      if(t >= D.T.drop && t < 3.245 && o.front) drawDoc(X, o.x, o.y, o.sc, o.rot*.3);
      sparkleBurst(X, t, 3.245, R.x + 8, R.y - 6, 7, 26);
      const p = progressAt(t), on = seg(t, D.T.prog0 - .22, D.T.prog0), out = seg(t, D.T.prog1, D.T.prog1 + .77);
      if(on > 0 && out < 1){ const N = 30;
        for(let i = 0; i < N; i++){ const a = i/N*TAU + t*.6, lit = i/N < p, r = 46 + out*40;
          glowDot(X, R.x + Math.cos(a)*r, R.y + Math.sin(a)*r*.55, lit ? 4.2 : 2.4, lit ? [255,240,190] : [150,160,190], (lit ? .95 : .35)*on*(1 - out)) } }
      sparkleBurst(X, t, D.T.prog1, R.x, R.y, 10, 50, '#FFF4C2', .9, 9);
    },
  },
};

/** Cardboard, for a cat who fits. */
function catBox(X, x, y, k, a = 1, front = true){
  if(k <= .01) return;
  const w = 64*k, h = 30*k;
  X.save(); X.globalAlpha *= a; X.translate(x, y);
  if(!front){ X.fillStyle = '#A8784A'; X.beginPath(); X.moveTo(-w/2, -h); X.lineTo(-w/2 - 10*k, -h - 12*k); X.lineTo(-w/2 + 16*k, -h - 10*k); X.lineTo(-w/2 + 20*k, -h); X.fill();
    X.beginPath(); X.moveTo(w/2, -h); X.lineTo(w/2 + 10*k, -h - 12*k); X.lineTo(w/2 - 16*k, -h - 10*k); X.lineTo(w/2 - 20*k, -h); X.fill(); X.restore(); return }
  const g = X.createLinearGradient(0, -h, 0, 0); g.addColorStop(0, '#D9A66B'); g.addColorStop(1, '#B98450');
  X.fillStyle = g; rr(X, -w/2, -h, w, h, 3*k); X.fill();
  X.fillStyle = 'rgba(0,0,0,.12)'; X.fillRect(-w/2, -h, w, 4*k);
  X.strokeStyle = 'rgba(90,55,25,.45)'; X.lineWidth = 1.2; X.beginPath(); X.moveTo(-w*.18, -h*.55); X.lineTo(w*.18, -h*.55); X.stroke();
  X.restore();
}
const PURR = t => [0, 1, 2].map(i => ((t*1.4 + i/3) % 1));

MOMENTS.cat = {
  greet: {
    title:'Peekaboo',
    blurb:'Two ears appear over the edge, then two eyes check the room. Miso hops up, stretches, and purrs.',
    beats:[[0, ''], [.45, 'Ears over the edge'], [1.17, 'Eyes check the room'], [1.89, 'Hops up'], [2.34, 'A long stretch, a purr']],
    cues:[[2.52, b => b.emote('purr')], ...SHARED_GREET_CUES],
    pose(t){
      const R = G.REST, edge = G.CARD.y + G.CARD.h;
      let y = kf(t, [[.45, 222], [.81, 170, E.out], [1.17, 170], [1.395, 114, E.out], [1.89, 114]]);
      if(t >= 1.89) y = arc(t, 1.89, 2.25, 114, R.y, 26);
      const rot = t > .81 && t < 1.17 ? Math.sin((t - .81)*TAU*2.5)*.07 : 0;
      const land = bump(t, 2.25, 2.412), str = bump(t, 2.394, 2.835);
      return {x:R.x, y, s:R.s, rot, ay:.49, sx:1 + .14*land + .24*str, sy:1 - .16*land - .17*str, clip:{y1:edge},
              look:t < 1.395 ? {x:0, y:-.2} : t < 1.62 ? {x:-.8, y:0} : t < 1.845 ? {x:.8, y:0} : {x:0, y:0},
              eye:t > 2.394 && t < 2.835 ? 'closed' : t < 1.89 && t > 1.17 ? 'wide' : null};
    },
  },
  drop: {
    title:'If it fits',
    blurb:'Miso crouches and wiggles, pounces on the file, and the file turns into a box. Miso sits in it and purrs.',
    beats:[[D.T.drop, 'The file lands'], [2.53, 'Pounce'], [2.882, 'If it fits, Miso sits'], [D.T.prog0, 'Purring'], [D.T.prog1, 'Happy cat'], [5.885, 'Hops out']],
    cues:[[2.882, b => b.emote('surprised')], [D.T.prog0, b => b.emote('purr')], [4.51, b => b.emote('purr')], [D.T.prog1, b => b.emote('love')]],
    BOX:{x:206, y:D.FLOOR},
    approach(t){
      if(t < D.T.lock) return {};
      const w = Math.sin(t*34)*.05;
      return {ay:.49, sy:.9, sx:1.08 + w, rot:w*.4};   // crouched, wiggling, ready
    },
    filePos(t){ const f0 = heldFile(D.T.drop), k = seg(t, D.T.drop, 2.508); return {x:lerp(f0.x, this.BOX.x, k), y:lerp(f0.y, this.BOX.y - 21, E.in(k)), rot:k*.6} },
    pose(t){
      const R = D.REST, B = this.BOX, sitY = B.y - 34;
      let x = R.x, y = R.y, sx = 1, sy = 1;
      if(t < 2.53){ const w = Math.sin(t*34)*.05; sx = 1.08 + w; sy = .9 }
      else if(t < 2.882){ x = lerp(R.x, B.x, E.inOut(seg(t, 2.53, 2.882))); y = arc(t, 2.53, 2.882, R.y, sitY, 30) }
      else if(t < 5.885){ x = B.x + (t > D.T.prog0 && t < D.T.prog1 ? Math.sin(t*60)*.6 : 0); y = sitY + bump(t, 2.882, 3.08)*5 }
      else { x = lerp(B.x, R.x + 14, E.inOut(seg(t, 5.885, 6.325))); y = arc(t, 5.885, 6.325, sitY, R.y, 26) }
      const f = this.filePos(t);
      return {x, y, s:D.REST.s, sx, sy, ay:.49,
              look:t < 2.53 ? {x:clamp((f.x - x)/80, -1, 1), y:clamp((f.y - y)/60, -1, 1)} : {x:0, y:0},
              eye:t < 2.882 ? 'wide' : t > D.T.prog0 && t < D.T.prog1 ? 'content' : null};
    },
    back(X, t){
      const B = this.BOX, k = Eb(seg(t, 2.772, 3.08)), a = 1 - seg(t, 6.16, 6.545);
      catBox(X, B.x, B.y, k, a, false);
    },
    front(X, t){
      const B = this.BOX;
      if(t >= D.T.drop && t < 2.86){ const f = this.filePos(t); drawDoc(X, f.x, f.y, lerp(1, .8, seg(t, 2.695, 2.86)), f.rot, 1 - seg(t, 2.75, 2.86)) }
      const k = Eb(seg(t, 2.772, 3.08)), a = 1 - seg(t, 6.16, 6.545);
      catBox(X, B.x, B.y, k, a, true);
      if(t > D.T.prog0 && t < D.T.prog1 + .22){ const fade = seg(t, D.T.prog0, D.T.prog0 + .33)*(1 - seg(t, D.T.prog1, D.T.prog1 + .22));
        for(const u of PURR(t)){ X.strokeStyle = `rgba(255,214,170,${(1 - u)*.7*fade})`; X.lineWidth = 1.6; X.beginPath(); X.arc(B.x + 30, B.y - 52, 6 + u*12, -.8, .8); X.stroke() } }
    },
  },
};

/* ---------------- shared bits for the rest ---------------- */
/** The body centre and R of a buddy drawn at size p.s, in its own local coordinates. */
function faceOf(key, p, t){ const C = CHARS[key], R = p.s/2; return {C, R, cy:R*((C.P.cy || 0) + (C.bob ? C.bob(t) : 0))} }
/** A screen-faced buddy's screen, covered by something to show (Chip's visor, Pixel's CRT). */
function onScreen(X, key, p, t, draw){
  const {C, R, cy} = faceOf(key, p, t), r = screenRect(R, C.P, 0);
  X.save(); X.translate(0, cy); rr(X, r.x, r.y, r.w, r.h, r.r); X.fillStyle = '#04070A'; X.fill(); X.clip(); draw(r, R); X.restore();
}
/** A tag from a buddy, the engine's speech pill. */
const say = (b, ch, life = 1.3) => b.emitAt('txt', 1, {x:.7, y:-.45, vx:.14, vy:-.08, life, ch});
/** Deterministic dust puffs from a landing. */
function dust(X, t, t0, x, y, n = 4, seed = 5){
  if(t < t0 || t > t0 + .6) return;
  const k = seg(t, t0, t0 + .6);
  for(const d of table(n, seed, (i, r) => ({dir:i % 2 ? 1 : -1, v:.6 + r()*.6, s:3 + r()*3})))
    { X.fillStyle = `rgba(220,224,232,${.5*(1 - k)})`; X.beginPath(); X.arc(x + d.dir*E.out(k)*22*d.v, y - 2 - k*6, d.s*(1 + k), 0, TAU); X.fill() }
}
/** Rising sparks or embers, deterministic, between t0 and t1. */
function embers(X, t, t0, t1, x, y, spread, n, col, seed = 21){
  if(t < t0 || t > t1 + 1) return;
  for(const e of table(n, seed, (i, r) => ({d:r()*(t1 - t0), dx:(r() - .5)*spread, v:28 + r()*40, s:1 + r()*1.8, w:r()*6}))){
    const age = t - t0 - e.d; if(age < 0 || age > 1 || t0 + e.d > t1) continue;
    glowDot(X, x + e.dx + Math.sin(age*5 + e.w)*4, y - age*e.v, e.s*3, col, (1 - age)*.9);
  }
}
/** A check mark. */
function check(X, x, y, s, col, w = 2.4){ X.strokeStyle = col; X.lineWidth = w; X.lineCap = 'round'; X.lineJoin = 'round'; X.beginPath(); X.moveTo(x - s*.5, y); X.lineTo(x - s*.12, y + s*.38); X.lineTo(x + s*.55, y - s*.4); X.stroke() }

/* ---------------- Chip ---------------- */
MOMENTS.buddy = {
  greet: {
    title:'Boot up',
    blurb:'Chip drops out of the notch powered off, boots — a scan line, a progress bar on the visor — and comes on with a beep.',
    beats:[[0, ''], [.36, 'Drops in, powered off'], [.81, 'Booting'], [1.44, 'Lights on — beep'], [2.07, 'Hello']],
    cues:[[1.458, b => b.emote('beep')], [1.8, b => say(b, 'hello!')], [2.115, b => { b.wave(); b.hop(2, .12) }], ...SHARED_GREET_CUES],
    pose(t){
      const R = G.REST, on = t >= 1.44;
      const y = t < .765 ? lerp(-30, R.y, E.in(seg(t, .36, .765))) : R.y + 6*bump(t, .765, 0.9);
      return {x:R.x, y, s:R.s, sy:1 - .1*bump(t, .765, .882), ay:.48, look:{x:0, y:0},
              over:on && t > 1.575 ? null : (X, p) => onScreen(X, 'buddy', p, t, (r) => {
                if(t < .81) return;
                const k = seg(t, .855, 1.35), scan = r.y + ((t*2.2) % 1)*r.h;
                X.fillStyle = 'rgba(124,255,178,.12)'; X.fillRect(r.x, scan - 2, r.w, 4);
                X.fillStyle = 'rgba(124,255,178,.25)'; rr(X, r.x + r.w*.15, r.y + r.h*.62, r.w*.7, r.h*.14, 2); X.fill();
                X.fillStyle = '#7CFFB2'; rr(X, r.x + r.w*.15, r.y + r.h*.62, r.w*.7*k, r.h*.14, 2); X.fill();
                if(t > 1.44){ X.fillStyle = `rgba(255,255,255,${1 - seg(t, 1.44, 1.575)})`; X.fillRect(r.x, r.y, r.w, r.h) }
              })};
    },
    back(X, t){ const k = bump(t, .756, 0.945); if(k > 0){ X.fillStyle = `rgba(124,196,255,${.35*k})`; X.fillRect(G.CARD.x, G.REST.y + 36, G.CARD.w, 2) } },
  },
  drop: {
    title:'Scan and save',
    blurb:'Chip scans the file with its eyes, pulls it in through the antenna, and shows the progress on its visor.',
    beats:[[D.T.drop, 'Holds it up'], [2.42, 'Scans it'], [2.992, 'Pulls it in'], [D.T.prog0, 'Progress on the visor'], [D.T.prog1, 'Saved — beep']],
    cues:[[2.42, b => b.emote('beep')], [3.245, b => b.hop(1, .14)], [D.T.prog1, b => b.emote('beep')], [5.83, b => b.emote('happy')]],
    file(t){ const f0 = heldFile(D.T.drop), R = D.REST, ant = {x:R.x, y:R.y - 46};
      if(t < 2.365) return {x:lerp(f0.x, 206, E.inOut(seg(t, D.T.drop, 2.365))), y:lerp(f0.y, 92, E.inOut(seg(t, D.T.drop, 2.365))), sc:1};
      if(t < 2.992) return {x:206, y:92 + Math.sin(t*6)*2, sc:1};
      const k = E.in(seg(t, 2.992, 3.245)); return {x:lerp(206, ant.x, k), y:lerp(92, ant.y, k), sc:lerp(1, .1, k)} },
    pose(t){
      const R = D.REST, f = this.file(t);
      return {x:R.x, y:R.y, s:R.s, look:t < 3.245 ? {x:clamp((f.x - R.x)/60, -1, 1), y:clamp((f.y - R.y)/50, -1, 1)} : {x:0, y:0},
              over:t >= D.T.prog0 - .11 && t < 6.05 ? (X, p) => onScreen(X, 'buddy', p, t, (r) => {
                const pr = progressAt(t);
                if(t < D.T.prog1){ X.fillStyle = 'rgba(124,255,178,.25)'; rr(X, r.x + r.w*.12, r.y + r.h*.4, r.w*.76, r.h*.22, 2); X.fill();
                  X.fillStyle = '#7CFFB2'; rr(X, r.x + r.w*.12, r.y + r.h*.4, r.w*.76*pr, r.h*.22, 2); X.fill() }
                else check(X, 0, r.y + r.h*.5, r.h*.62, '#7CFFB2', 2.2);
              }) : null};
    },
    front(X, t){
      if(t < D.T.drop || t > 3.256) return;
      const f = this.file(t), R = D.REST;
      if(t > 2.42 && t < 2.992){ const k = (t - 2.42)/.572, y = 92 - 22 + ((k*2) % 1)*44;
        X.fillStyle = 'rgba(124,255,178,.18)'; X.beginPath(); X.moveTo(R.x + 14, R.y - 4); X.lineTo(206 - 19, y - 3); X.lineTo(206 - 19, y + 3); X.fill();
        drawDoc(X, f.x, f.y, f.sc); X.fillStyle = 'rgba(124,255,178,.9)'; X.fillRect(206 - 20, y - 1, 40, 2); return }
      drawDoc(X, f.x, f.y, f.sc);
      if(t > 3.168) glowDot(X, R.x, R.y - 46, 12, [124,255,178], 1 - seg(t, 3.168, 3.256));
    },
  },
};

/* ---------------- Wisp ---------------- */
MOMENTS.ghost = {
  greet: {
    title:'Boo!',
    blurb:'The card goes dark. Two eyes open in the dark, the rest of Wisp fades in around them — and boo!',
    beats:[[0, 'The lights go out'], [.54, 'Two eyes in the dark'], [1.08, 'Fades in'], [1.575, 'Boo!'], [2.205, 'Giggles']],
    cues:[[1.575, b => b.emote('boo')], [2.205, b => b.emote('laugh')], ...SHARED_GREET_CUES],   // the boo says boo! itself
    pose(t){
      const R = G.REST, boo = bump(t, 1.548, 1.98);
      return {x:R.x + Math.sin(t*1.6)*6*(1 - seg(t, 2.52, 2.97)), y:R.y + 2 + Math.sin(t*2.1)*2 + 4*boo, s:R.s*lerp(.7, 1, E.out(seg(t, 1.035, 1.44)))*(1 + .16*boo),
              alpha:seg(t, 1.035, 1.35), look:{x:0, y:0}};
    },
    back(X, t){
      const dark = seg(t, .135, .45)*(1 - seg(t, 1.665, 2.16));
      if(dark > 0){ X.fillStyle = `rgba(2,3,6,${.92*dark})`; X.fillRect(G.CARD.x, G.CARD.y, G.CARD.w, G.CARD.h) }
    },
    front(X, t){
      const a = seg(t, .54, .765)*(1 - seg(t, 1.035, 1.17)); if(a <= 0) return;
      const blink = 1 - .9*bump(t, 0.9, 1.008), R = G.REST;
      for(const sd of [-1, 1]){ const ex = R.x + sd*R.s*.17, ey = R.y - R.s*.06;
        glowDot(X, ex, ey, 16, [180,200,255], .35*a); X.save(); X.translate(ex, ey); X.scale(1, blink); X.fillStyle = `rgba(235,240,255,${a})`; X.beginPath(); X.ellipse(0, 0, 4.2, 5.4, 0, 0, TAU); X.fill(); X.restore() }
    },
  },
  drop: {
    title:'Through and through',
    blurb:'The file drifts into Wisp and floats inside, seen through the ghost, then dissolves into little wisps.',
    beats:[[D.T.drop, 'Drifts in'], [2.75, 'Inside the ghost'], [D.T.prog0, 'Dissolves into wisps'], [D.T.prog1, 'Boo!']],
    cues:[[2.695, b => b.emote('surprised')], [D.T.prog1, b => b.emote('boo')], [5.94, b => b.emote('laugh')]],
    file(t){ const f0 = heldFile(D.T.drop), R = D.REST, k = E.inOut(seg(t, D.T.drop, 2.75));
      return {x:lerp(f0.x, R.x, k) + Math.sin(t*3)*2*k, y:lerp(f0.y, R.y + 4, k), sc:lerp(1, .62, k), rot:Math.sin(t*1.7)*.25*k} },
    pose(t){ const R = D.REST, f = this.file(t);
      return {x:R.x, y:R.y + Math.sin(t*2)*2, s:R.s, alpha:t > 2.64 && t < D.T.prog1 + .33 ? .82 : 1,
              look:t < 2.695 ? {x:clamp((f.x - R.x)/60, -1, 1), y:clamp((f.y - R.y)/50, -1, 1)} : {x:0, y:-.3}} },
    front(X, t){
      if(t < D.T.drop) return;
      const f = this.file(t), p = progressAt(t), a = t < 2.64 ? 1 : .55*(1 - p);
      if(a > .01) drawDoc(X, f.x, f.y, f.sc, f.rot, a);
      if(t > D.T.prog0 && t < D.T.prog1 + 1.1){ const R = D.REST;
        for(const w of table(10, 31, (i, r) => ({d:r()*2, x:(r() - .5)*26}))){ const age = (t - D.T.prog0 - w.d); if(age < 0 || age > 1.1 || D.T.prog0 + w.d > D.T.prog1) continue;
          X.strokeStyle = `rgba(236,240,255,${(1 - age/1.1)*.95})`; X.lineWidth = 2.2; X.lineCap = 'round'; X.beginPath();
          for(let i = 0; i <= 8; i++){ const u = i/8, px = R.x + w.x + Math.sin(u*5 + age*6)*4, py = R.y - 10 - age*34 - u*10; i ? X.lineTo(px, py) : X.moveTo(px, py) } X.stroke() } }
      sparkleBurst(X, t, D.T.prog1, D.REST.x, D.REST.y, 8, 40, '#E6ECFF', .8, 13);
    },
  },
};

/* ---------------- Sol ---------------- */
function sunglasses(X, R, cy, k){
  if(k <= .01) return;
  X.save(); X.translate(0, cy - R*.05 - (1 - k)*R*1.6); X.globalAlpha *= Math.min(1, k*2);
  for(const sd of [-1, 1]){ const g = X.createLinearGradient(0, -R*.16, 0, R*.18); g.addColorStop(0, '#3B3F4A'); g.addColorStop(1, '#0B0D12');
    X.fillStyle = g; rr(X, sd*R*.37 - R*.27, -R*.17, R*.54, R*.34, R*.14); X.fill();
    X.fillStyle = 'rgba(255,255,255,.35)'; X.beginPath(); X.moveTo(sd*R*.37 - R*.18, -R*.11); X.lineTo(sd*R*.37 - R*.04, -R*.11); X.lineTo(sd*R*.37 - R*.16, R*.06); X.fill() }
  X.strokeStyle = '#0B0D12'; X.lineWidth = R*.06; X.beginPath(); X.moveTo(-R*.12, -R*.06); X.quadraticCurveTo(0, -R*.13, R*.12, -R*.06); X.stroke();
  X.restore();
}
MOMENTS.sol = {
  greet: {
    title:'Sunrise',
    rest:{s:84},
    blurb:'Dawn spreads over the card. Sol comes up spinning, shines, and puts its sunglasses on.',
    beats:[[0, 'Dawn'], [.36, 'Comes up spinning'], [1.575, 'Shines'], [2.115, 'Sunglasses on']],
    cues:[[1.575, b => b.emote('shine')], [1.71, b => say(b, 'morning!')], ...SHARED_GREET_CUES],
    pose(t){
      const R = {...G.REST, s:84}, k = E.out(seg(t, .36, 1.53));
      const glasses = seg(t, 2.115, 2.385)*(1 - seg(t, 2.79, 3.015));
      return {x:R.x, y:lerp(G.CARD.y + G.CARD.h + 60, R.y, k), s:R.s*lerp(.8, 1, k), rot:lerp(-1.6, 0, k), clip:{y1:G.CARD.y + G.CARD.h},
              look:{x:0, y:t < 1.53 ? -.4 : 0}, over:(X, p) => { const f = faceOf('sol', p, t); sunglasses(X, f.R, f.cy, glasses) }};
    },
    back(X, t){
      const a = seg(t, .18, 1.08)*(1 - seg(t, 2.7, 3.24)); if(a <= 0) return;
      const C = G.CARD, g = X.createLinearGradient(0, C.y + C.h, 0, C.y);
      g.addColorStop(0, `rgba(255,170,90,${.55*a})`); g.addColorStop(.5, `rgba(240,110,120,${.25*a})`); g.addColorStop(1, `rgba(60,40,90,${.2*a})`);
      X.fillStyle = g; X.fillRect(C.x, C.y, C.w, C.h);
      glowDot(X, G.CX, C.y + C.h + 10, 220*seg(t, .27, 1.44), [255,200,120], .45*a);
    },
  },
  drop: {
    title:'Sunbathe',
    blurb:'The file floats up into Sol\'s light, warms to gold, and sinks into its core. The rays light up one by one.',
    beats:[[D.T.drop, 'Floats into the light'], [2.64, 'Warms to gold'], [2.86, 'Into the core'], [D.T.prog0, 'Rays light up'], [D.T.prog1, 'Shines']],
    cues:[[3.245, b => b.emote('happy')], [D.T.prog1, b => b.emote('shine')]],
    file(t){ const f0 = heldFile(D.T.drop), R = D.REST, up = E.inOut(seg(t, D.T.drop, 2.64)), sink = E.in(seg(t, 2.86, 3.245));
      return {x:lerp(f0.x, R.x, up), y:lerp(lerp(f0.y, R.y - 50, up), R.y, sink), sc:lerp(1, .15, sink), warm:seg(t, 2.475, 2.805)} },
    pose(t){ const R = D.REST, f = this.file(t), p = progressAt(t);
      return {x:R.x, y:R.y, s:R.s, rot:(t > D.T.prog0 ? (t - D.T.prog0)*.5*(1 - seg(t, D.T.prog1, D.T.back)) : 0),
              look:t < 3.245 ? {x:clamp((f.x - R.x)/60, -1, 1), y:clamp((f.y - R.y)/50, -1, 1)} : {x:0, y:0}, eye:t > D.T.prog0 && t < D.T.prog1 && p > .1 ? 'content' : null} },
    front(X, t){
      const R = D.REST, f = this.file(t);
      if(t >= D.T.drop && t < 3.245){ if(f.warm > 0) glowDot(X, f.x, f.y, 34, [255,200,110], .5*f.warm);
        drawDoc(X, f.x, f.y + Math.sin(t*9)*f.warm*1.2, f.sc, 0, 1, f.warm > .5 ? '#FFE7B0' : null) }
      const on = seg(t, D.T.prog0 - .22, D.T.prog0)*(1 - seg(t, D.T.prog1 + .44, D.T.back)), p = progressAt(t);
      if(on > 0){ const N = 12;
        for(let i = 0; i < N; i++){ const a = i/N*TAU - Math.PI/2, lit = i/N < p + 1e-6 && p > 0, r0 = 40, r1 = 48 + (lit ? 4 : 0);
          X.strokeStyle = lit ? `rgba(255,214,120,${on})` : `rgba(255,255,255,${.14*on})`; X.lineWidth = lit ? 3 : 2; X.lineCap = 'round';
          X.beginPath(); X.moveTo(R.x + Math.cos(a)*r0, R.y + Math.sin(a)*r0); X.lineTo(R.x + Math.cos(a)*r1, R.y + Math.sin(a)*r1); X.stroke() } }
      sparkleBurst(X, t, D.T.prog1, R.x, R.y, 10, 54, '#FFE29A', .9, 17);
    },
  },
};

/* ---------------- Hoot ---------------- */
function nest(X, x, y, k){
  if(k <= .01) return;
  X.save(); X.translate(x, y); X.scale(k, k);
  X.fillStyle = '#7A5230'; X.beginPath(); X.ellipse(0, -6, 30, 10, 0, 0, Math.PI); X.fill();
  X.strokeStyle = '#A0703F'; X.lineWidth = 2; X.lineCap = 'round';
  for(let i = 0; i < 9; i++){ const a = -.3 + i*.08; X.beginPath(); X.moveTo(-30 + i*7, -8 + (i % 2)*3); X.lineTo(-20 + i*7, -2 - (i % 3)); X.stroke() }
  X.restore();
}
MOMENTS.owl = {
  greet: {
    title:'Lands',
    blurb:'Hoot flies in from the side, lands with a little skid, ruffles its feathers and turns its head all the way round.',
    beats:[[0, ''], [.315, 'Flies in'], [1.35, 'Lands'], [1.62, 'Ruffles'], [2.16, 'Hoo — and a head turn']],
    cues:[...[.4, .7, 1.0, 1.3].map(c => [c, b => b.wave()]), [1.62, b => b.emote('ruffle')], [2.115, b => say(b, 'hoo!')], [2.25, b => b.emote('headturn')], ...SHARED_GREET_CUES],
    pose(t){
      const R = G.REST, k = seg(t, .315, 1.35);
      const x = t < 1.35 ? lerp(720, R.x - 6, E.out(k)) : R.x - 6 + 6*E.out(seg(t, 1.35, 1.62));
      const y = t < 1.35 ? lerp(58, R.y, E.in(k)) - Math.sin(k*Math.PI*3)*8*(1 - k) : R.y;
      const land = bump(t, 1.35, 1.512);
      return {x, y, s:R.s, rot:t < 1.35 ? -.18*(1 - k) : -.08*land, sy:1 - .14*land, sx:1 + .1*land, ay:.53, look:{x:t < 1.35 ? -.6 : 0, y:0}};
    },
    front(X, t){ dust(X, t, 1.35, G.REST.x, G.REST.y + G.REST.s*.53, 4, 41) },
  },
  drop: {
    title:'Catch and nest',
    blurb:'Hoot catches the falling file in mid-air, tucks it into a nest as an egg, sits on it — and it hatches a check.',
    beats:[[D.T.drop, 'Swoops'], [2.53, 'Catches it'], [2.805, 'Into the nest'], [D.T.prog0, 'Keeps it warm'], [D.T.prog1, 'It hatches']],
    cues:[[2.2, b => b.wave()], [2.53, b => b.wave()], [D.T.prog1, b => b.emote('proud')]],
    NEST:{x:200, y:D.FLOOR},
    pose(t){
      const R = D.REST, N = this.NEST, sitY = N.y - 40;
      let x = R.x, y = R.y;
      if(t < 2.53){ const k = E.out(seg(t, D.T.drop, 2.53)); x = lerp(R.x, 176, k); y = lerp(R.y, 62, k) }
      else if(t < 3.025){ const k = E.inOut(seg(t, 2.53, 3.025)); x = lerp(176, N.x, k); y = arc(t, 2.53, 3.025, 62, sitY, 8) }
      else if(t < 5.885){ x = N.x; y = sitY + Math.sin(t*2)*.8 }
      else { x = lerp(N.x, R.x + 10, E.inOut(seg(t, 5.885, 6.325))); y = arc(t, 5.885, 6.325, sitY, R.y, 18) }
      const blink = t > D.T.prog0 && t < D.T.prog1 && ((t - D.T.prog0) % 1.1) < .35;
      return {x, y, s:R.s, rot:t < 2.53 ? -.15*bump(t, D.T.drop, 2.53) : 0, ay:.53, sy:t > 3.025 && t < 5.885 ? .94 : 1,
              look:t < 2.53 ? {x:.6, y:-.5} : t < 3.025 ? {x:0, y:.6} : {x:0, y:0}, eye:blink ? 'content' : null};
    },
    file(t){ const f0 = heldFile(D.T.drop); if(t < 2.53) return {x:lerp(f0.x, 180, seg(t, D.T.drop, 2.53)), y:lerp(f0.y, 88, E.in(seg(t, D.T.drop, 2.53))), held:false};
      const p = this.pose(t); return {x:p.x + 2, y:p.y + 24, held:true} },
    back(X, t){ nest(X, this.NEST.x, this.NEST.y, Eb(seg(t, 2.585, 2.86))*(1 - seg(t, 6.16, 6.49))) },
    front(X, t){
      const N = this.NEST, p = progressAt(t);
      if(t >= D.T.drop && t < 2.882){ const f = this.file(t); drawDoc(X, f.x, f.y, f.held ? .7 : 1, f.held ? .3 : 0) }
      if(t >= 2.882 && t < D.T.prog1 + .055){ const wob = Math.sin(t*14)*.12*p*bump((t*1.3) % 1, .2, .6);
        X.save(); X.translate(N.x + 12, N.y - 12); X.rotate(wob); X.fillStyle = '#F7F1E3'; X.beginPath(); X.ellipse(0, -7, 8, 10, 0, 0, TAU); X.fill();
        X.fillStyle = 'rgba(59,130,246,.85)'; X.fillRect(-5, -6, 10, 2.4); X.restore() }
      if(t >= D.T.prog1){ const k = seg(t, D.T.prog1, D.T.prog1 + .385), a = 1 - seg(t, 6.16, 6.49);
        X.save(); X.globalAlpha = a; X.translate(N.x + 12, N.y - 16 - 6*Eb(k)); X.scale(Eb(k), Eb(k));
        X.fillStyle = '#FFD84D'; X.beginPath(); X.arc(0, 0, 9, 0, TAU); X.fill(); check(X, 0, 0, 9, '#16181E', 2); X.restore();
        sparkleBurst(X, t, D.T.prog1, N.x + 12, N.y - 18, 6, 22, '#FFE680', .7, 19) }
      nest(X, N.x, N.y, 0);
    },
  },
};

/* ---------------- Ember ---------------- */
MOMENTS.flame = {
  greet: {
    title:'Ignite',
    rest:{s:76, y:96},
    blurb:'A spark falls from the notch, catches, and Ember flares up out of it, throwing embers.',
    beats:[[0, ''], [.405, 'A spark falls'], [.81, 'Catches'], [1.44, 'Flares up'], [2.16, 'Says hi']],
    cues:[[1.44, b => b.emote('flare')], [2.07, b => say(b, 'hi!')], [2.475, b => b.emote('happy')], ...SHARED_GREET_CUES],
    pose(t){
      const R = {...G.REST, s:76, y:96}, g = Eb(seg(t, .855, 1.395)), fl = Math.sin(t*23)*.04*seg(t, .855, 1.44)*(1 - seg(t, 1.44, 1.8));
      return {x:R.x, y:R.y, s:R.s*Math.max(.001, g), sx:1 + fl, sy:1 - fl, ay:.53, alpha:t > .855 ? 1 : 0, look:{x:0, y:0}};
    },
    front(X, t){
      const R = G.REST, foot = R.y + R.s*.53 - 4;
      if(t > .405 && t < 0.945){ const k = seg(t, .405, .765), y = t < .765 ? lerp(24, foot, E.in(k)) : foot - 6*bump(t, .765, 0.9);
        glowDot(X, R.x, y, 14, [255,170,60], .9); glowDot(X, R.x, y, 4, [255,240,200], 1) }
      embers(X, t, 1.395, 2.88, R.x, R.y - 20, 50, 26, [255,170,70]);
    },
  },
  drop: {
    title:'Turned to gold',
    blurb:'The file hovers over Ember, glows gold without burning, shrinks to a glowing ember and drops in. Ember burns taller as it is taken.',
    beats:[[D.T.drop, 'Hovers over the flame'], [2.53, 'Glows gold'], [2.86, 'An ember'], [3.08, 'Drops in'], [D.T.prog0, 'Burns taller'], [D.T.prog1, 'Flares']],
    cues:[[3.245, b => b.emote('happy')], [D.T.prog1, b => b.emote('flare')]],
    file(t){ const f0 = heldFile(D.T.drop), R = D.REST, k = E.inOut(seg(t, D.T.drop, 2.53)), g = seg(t, 2.53, 2.86), sh = E.in(seg(t, 2.86, 3.08)), fall = E.in(seg(t, 3.08, 3.245));
      return {x:lerp(f0.x, R.x, k), y:lerp(lerp(f0.y, R.y - 52, k), R.y - 10, fall), sc:lerp(1, .12, sh), gold:g} },
    pose(t){ const R = D.REST, p = progressAt(t), f = this.file(t), tall = 1 + .22*p*(1 - seg(t, D.T.prog1 + .33, D.T.back));
      return {x:R.x, y:R.y, s:R.s, sy:tall, sx:1 - .06*(tall - 1), ay:.53,
              look:t < 3.245 ? {x:clamp((f.x - R.x)/60, -1, 1), y:clamp((f.y - R.y)/50, -1, 1)} : {x:0, y:0}} },
    front(X, t){
      const R = D.REST, f = this.file(t);
      if(t >= D.T.drop && t < 3.245){ if(f.gold > 0) glowDot(X, f.x, f.y, 30, [255,200,80], .55*f.gold);
        if(f.sc > .2) drawDoc(X, f.x, f.y, f.sc, 0, 1, f.gold > .4 ? '#FFD98A' : null); else glowDot(X, f.x, f.y, 8, [255,210,120], 1) }
      embers(X, t, D.T.prog0, D.T.prog1, R.x, R.y - 26, 30, 22, [255,170,70], 23);
      embers(X, t, D.T.prog1, D.T.prog1 + .33, R.x, R.y - 20, 70, 18, [255,200,90], 29);
    },
  },
};

/* ---------------- Sprout ---------------- */
function pot(X, x, y, k){
  if(k <= .01) return;
  X.save(); X.translate(x, y); X.scale(k, k);
  X.fillStyle = '#C8693F'; X.beginPath(); X.moveTo(-14, -20); X.lineTo(14, -20); X.lineTo(10, 0); X.lineTo(-10, 0); X.fill();
  X.fillStyle = '#B25A33'; rr(X, -16, -24, 32, 6, 2); X.fill();
  X.fillStyle = '#5A3A22'; X.beginPath(); X.ellipse(0, -23, 12, 2.6, 0, 0, TAU); X.fill();
  X.restore();
}
MOMENTS.cactus = {
  greet: {
    title:'Sprouts',
    rest:{s:80, y:88},
    blurb:'A mound of soil, a twitch — and Sprout shoots up out of it with a wobble, then flowers.',
    beats:[[0, ''], [.36, 'Something in the soil'], [.675, 'Shoots up'], [1.35, 'Grows'], [1.98, 'Flowers']],
    cues:[[1.35, b => b.emote('grow')], [1.98, b => b.emote('bloom')], [2.34, b => say(b, 'hi!')], ...SHARED_GREET_CUES],
    pose(t){
      const R = {...G.REST, s:80, y:88}, g = Eb(seg(t, .675, 1.215)), w = Math.sin((t - .675)*16)*.05*bump(t, 0.9, 1.53);
      return {x:R.x, y:R.y, s:R.s, sy:Math.max(.02, g), sx:lerp(1.3, 1, seg(t, .675, 1.08)), rot:w, ay:.6, alpha:t > .675 ? 1 : 0, look:{x:0, y:-.2}};
    },
    back(X, t){
      const R = {...G.REST, s:80, y:88}, y = R.y + R.s*.6, k = seg(t, .36, .54)*(1 - seg(t, .765, 0.99)), tw = Math.sin(t*40)*1.5*bump(t, .45, .675);
      if(k > 0){ X.fillStyle = `rgba(110,72,40,${k})`; X.beginPath(); X.ellipse(R.x + tw, y, 30, 9, 0, Math.PI, 0); X.fill() }
      for(const d of table(6, 51, (i, r) => ({a:-.3 - r()*2.5, v:30 + r()*30}))){ const age = t - .675; if(age < 0 || age > .6) continue;
        X.fillStyle = `rgba(120,80,45,${1 - age/.6})`; X.beginPath(); X.arc(R.x + Math.cos(d.a)*d.v*age*2, y + Math.sin(d.a)*d.v*age*2 + 90*age*age, 2.4, 0, TAU); X.fill() }
    },
  },
  drop: {
    title:'Plant it',
    blurb:'The file is planted in a little pot. Sprout waters it, a seedling grows as the file is taken, and it blooms.',
    beats:[[D.T.drop, 'Into the pot'], [2.75, 'Planted'], [D.T.prog0, 'Watered — a seedling grows'], [D.T.prog1, 'It blooms']],
    cues:[[2.805, b => b.emote('happy')], [D.T.prog1, b => b.emote('bloom')]],
    POT:{x:198, y:D.FLOOR},
    pose(t){ const R = D.REST, P = this.POT;
      return {x:R.x, y:R.y, s:R.s, rot:t > D.T.prog0 && t < 4.62 ? .1 : 0, ay:.6, look:t < 2.86 ? {x:.8, y:.4} : {x:.7, y:.1}} },
    front(X, t){
      const P = this.POT, k = Eb(seg(t, 2.145, 2.42)), a = 1 - seg(t, 6.16, 6.49), p = progressAt(t), R = D.REST;
      X.save(); X.globalAlpha = a;
      if(t >= D.T.drop && t < 2.75){ const f0 = heldFile(D.T.drop), m = seg(t, D.T.drop, 2.53), sink = seg(t, 2.53, 2.75);
        X.save(); X.beginPath(); X.rect(0, 0, 640, P.y - 23); X.clip(); drawDoc(X, lerp(f0.x, P.x, m), lerp(f0.y, P.y - 34, E.in(m)) + sink*30, lerp(1, .6, m)); X.restore() }
      const stem = 30*E.out(p);
      if(t > D.T.prog0 && stem > .5){ X.strokeStyle = '#4CAF50'; X.lineWidth = 2.6; X.lineCap = 'round'; X.beginPath(); X.moveTo(P.x, P.y - 23); X.quadraticCurveTo(P.x + 3, P.y - 23 - stem*.5, P.x, P.y - 23 - stem); X.stroke();
        for(const [at, sd] of [[.35, -1], [.65, 1]]) if(p > at){ const lk = Eb(seg(p, at, at + .15)); X.save(); X.translate(P.x, P.y - 23 - stem*at*1.1); X.rotate(sd*.8); X.scale(lk, lk); X.fillStyle = '#66BB6A'; X.beginPath(); X.ellipse(sd*5, 0, 6, 3, 0, 0, TAU); X.fill(); X.restore() } }
      if(t > D.T.prog1){ const bk = Eb(seg(t, D.T.prog1, D.T.prog1 + .385)), cx = P.x, cy = P.y - 23 - 30;
        X.save(); X.translate(cx, cy); X.scale(bk, bk); X.fillStyle = '#F48FB1'; for(let i = 0; i < 5; i++){ const an = i/5*TAU; X.beginPath(); X.ellipse(Math.cos(an)*5, Math.sin(an)*5, 4.5, 3, an, 0, TAU); X.fill() } X.fillStyle = '#FFD54F'; X.beginPath(); X.arc(0, 0, 3, 0, TAU); X.fill(); X.restore() }
      pot(X, P.x, P.y, k);
      if(t > D.T.prog0 && t < 4.73){ const ck = seg(t, D.T.prog0, D.T.prog0 + .275)*(1 - seg(t, 4.455, 4.73));
        X.save(); X.globalAlpha *= ck; X.translate(R.x + 34, R.y - 22); X.rotate(.45); X.fillStyle = '#4FC3F7'; rr(X, -10, -7, 20, 14, 4); X.fill(); X.fillRect(9, -4, 10, 3); X.restore();
        for(let i = 0; i < 4; i++){ const u = ((t*1.8 + i/4) % 1); X.fillStyle = `rgba(125,195,255,${.9*(1 - u)*ck})`; X.beginPath(); X.ellipse(R.x + 52 + u*8, R.y - 16 + u*36, 1.4, 2.8, 0, 0, TAU); X.fill() } }
      X.restore();
    },
  },
};

/* ---------------- Pixel ---------------- */
function miniTerm(X, x, y, lines, chars, k = 1){
  if(k <= .01) return;
  const w = 122, h = 54;
  X.save(); X.translate(x, y); X.scale(k, k);
  X.fillStyle = '#0E1116'; rr(X, -w/2, -h/2, w, h, 7); X.fill(); X.fillStyle = '#262B33'; rr(X, -w/2, -h/2, w, 12, 7); X.fill(); X.fillRect(-w/2, -h/2 + 6, w, 6);
  ['#FF5F57', '#FEBC2E', '#28C840'].forEach((c, i) => { X.fillStyle = c; X.beginPath(); X.arc(-w/2 + 8 + i*8, -h/2 + 6, 2.2, 0, TAU); X.fill() });
  let n = chars;
  lines.forEach((l, i) => { const s = l.slice(0, Math.max(0, n)); n -= l.length + 2; mono(X, s, -w/2 + 7, -h/2 + 21 + i*11, 7.6, i === lines.length - 1 && l.startsWith('done') ? '#7CFFB2' : '#C8F7DC') });
  X.restore();
}
MOMENTS.terminal = {
  greet: {
    title:'Power on',
    blurb:'Pixel switches on like an old CRT — a bright line opens into a picture — types hello, and its eyes appear.',
    beats:[[0, ''], [.405, 'Switches on'], [.72, 'Types hello'], [1.53, 'Eyes on'], [2.07, 'Hi']],
    cues:[[1.548, b => b.emote('type')], [2.115, b => say(b, 'hi!')], [2.52, b => b.emote('happy')], ...SHARED_GREET_CUES],
    pose(t){
      const R = G.REST, k = E.out(seg(t, .45, .702));
      return {x:R.x, y:R.y, s:R.s, sy:Math.max(.02, k), sx:lerp(1.35, 1, k), alpha:t > .405 ? 1 : 0, look:{x:0, y:0},
              over:t < 1.548 ? (X, p) => onScreen(X, 'terminal', p, t, (r) => {
                if(t < .72){ X.fillStyle = `rgba(230,255,240,${1 - seg(t, .495, .72)})`; X.fillRect(r.x, r.y, r.w, r.h); return }
                const s = '$ hello'.slice(0, Math.floor(seg(t, .765, 1.305)*7)), cur = (t*3 % 1) < .5 ? '_' : '';
                mono(X, s + cur, r.x + r.w*.12, r.y + r.h*.5, r.h*.34, '#7CFFB2');
              }) : null};
    },
    front(X, t){ const k = bump(t, .405, .54); if(k > 0){ X.fillStyle = `rgba(230,255,240,${k})`; X.fillRect(G.REST.x - 54, G.REST.y - 0.9, 120, 2) } },
  },
  drop: {
    title:'cp',
    blurb:'The file drops into Pixel\'s screen; a terminal beside it types the copy and draws the progress in ASCII.',
    beats:[[D.T.drop, 'Into the screen'], [2.64, 'Types the command'], [D.T.prog0, 'An ASCII progress bar'], [D.T.prog1, 'done ✓']],
    cues:[[2.64, b => b.emote('type')], [D.T.prog0 + .66, b => b.emote('type')], [D.T.prog1, b => b.emote('happy')]],
    pose(t){ const R = D.REST, f0 = heldFile(D.T.drop), k = seg(t, D.T.drop, 2.64);
      return {x:R.x, y:R.y, s:R.s, look:t < 2.64 ? {x:clamp((lerp(f0.x, R.x, k) - R.x)/60, -1, 1), y:-.5} : {x:.8, y:-.2}} },
    front(X, t){
      const R = D.REST;
      if(t >= D.T.drop && t < 2.64){ const f0 = heldFile(D.T.drop), k = E.in(seg(t, D.T.drop, 2.64)); drawDoc(X, lerp(f0.x, R.x, k), lerp(f0.y, R.y - 4, k), lerp(1, .1, k)) }
      const open = Eb(seg(t, 2.585, 2.86))*(1 - seg(t, D.T.back - .11, D.T.back + .165));
      if(open > 0){ const p = progressAt(t), n = Math.round(p*8), bar = '[' + '#'.repeat(n) + '.'.repeat(8 - n) + ']';
        const lines = ['$ cp capture.png ~/luna', t < D.T.prog0 ? '' : bar + ' ' + Math.round(p*100) + '%'];
        if(t >= D.T.prog1) lines.push('done ✓');
        miniTerm(X, 226, 86, lines, (t - 2.695)*34 + (t >= D.T.prog0 ? 40 : 0) + (t >= D.T.prog1 ? 20 : 0), open) }
    },
  },
};

/* ---------------- Kai ---------------- */
function wig(X, x, y, S, rot){
  X.save(); X.translate(x, y); X.rotate(rot);
  const ax = S*.58, ay = S*.36, g = X.createLinearGradient(0, -ay, 0, ay); g.addColorStop(0, '#6B5141'); g.addColorStop(1, '#2A1C15');
  X.fillStyle = g; X.beginPath(); for(let i = 0; i <= 60; i++){ const a = Math.PI + i/60*Math.PI, l = 1 + .07*Math.cos(13*a); X.lineTo(Math.cos(a)*ax*l, Math.sin(a)*ay*l + ay*.3) } X.closePath(); X.fill();
  X.strokeStyle = 'rgba(255,230,210,.22)'; X.lineWidth = 1.2; X.stroke();
  X.fillStyle = 'rgba(255,235,215,.16)'; for(let i = 0; i < 6; i++){ const a = Math.PI*1.15 + i*.14; X.beginPath(); X.arc(Math.cos(a)*ax*.6, Math.sin(a)*ay*.6 + ay*.1, S*.05, 0, TAU); X.fill() }
  X.restore();
}
MOMENTS.kai = {
  greet: {
    title:'Wig flip',
    blurb:'Kai jumps up into view, his wig flies off at the top of the jump, lands back on his head, and he fixes his glasses.',
    beats:[[0, ''], [.45, 'Jumps up'], [.855, 'The wig flies off'], [1.125, 'Lands'], [1.575, 'Wig back on'], [1.71, 'Fixes his glasses'], [2.25, 'Hey!']],
    cues:[[.855, b => { b.mem.wigOff = true }], [1.575, b => { b.mem.wigOff = false }], [1.71, b => b.emote('glasses')], [2.25, b => { b.emote('wink'); say(b, 'hey!') }], ...SHARED_GREET_CUES],
    pose(t){
      const R = G.REST, y = arc(t, .45, 1.125, 205, R.y, 44);
      const land = bump(t, 1.125, 1.278);
      return {x:R.x, y:t < 1.125 ? y : R.y, s:R.s, sy:1 - .12*land, sx:1 + .08*land, ay:.56, clip:t < 1.125 ? {y1:G.CARD.y + G.CARD.h} : null, look:{x:0, y:t > .855 && t < 1.575 ? -.8 : 0}};
    },
    front(X, t){
      if(t < .855 || t > 1.575) return;
      const R = G.REST, k = seg(t, .855, 1.575), y0 = arc(.855, .45, 1.125, 205, R.y, 44) - R.s*.5 + 2, y1 = R.y - R.s*.5 + 2;
      const x = R.x + Math.sin(k*Math.PI)*52, y = Math.max(70, lerp(y0, y1, E.inOut(k)) - Math.sin(k*Math.PI)*14), rot = Math.sin(k*TAU*1.5)*.7*(1 - k) + .1*k;
      wig(X, x, y, R.s*1.0, rot);
    },
  },
  drop: {
    title:'Keepie-uppie',
    blurb:'The file lands on Kai\'s head and he keeps it up — header after header while it is taken — then heads it into the net.',
    beats:[[D.T.drop, 'Lands on his head'], [2.53, 'Keepie-uppie'], [5.335, 'Header into the net'], [D.T.prog1, 'Goal!']],
    HEADS:[2.3, 2.85, 3.4, 3.95, 4.5],
    NET:{x:226, y:D.FLOOR},
    cues:[[D.T.prog1, b => { b.emote('dance'); say(b, 'goal!') }]],
    fileAt(t){
      const R = D.REST, head = R.y - R.s*.5 - 18, H = this.HEADS;
      if(t < H[0]){ const f0 = heldFile(D.T.drop); return {x:lerp(f0.x, R.x, seg(t, D.T.drop, H[0])), y:lerp(f0.y, head, E.in(seg(t, D.T.drop, H[0]))), rot:(t - D.T.drop)*3} }
      for(let i = 0; i < H.length; i++){ const a = H[i], b = H[i + 1] ?? 4.85; if(t < b) return {x:R.x + Math.sin(i*1.7)*3, y:arc(t, a, b, head, head, 34), rot:(t - a)*4} }
      const k = seg(t, 5.335, 5.61), N = this.NET; return {x:lerp(R.x, N.x, k), y:arc(t, 5.335, 5.61, head, N.y - 16, 24), rot:k*6};
    },
    pose(t){ const R = D.REST, H = [...this.HEADS, 4.85];
      let hop = 0; for(const h of H) hop = Math.max(hop, bump(t, h - .1, h + .1));
      const f = this.fileAt(t);
      return {x:R.x, y:R.y - 6*hop, s:R.s, rot:-.06*hop, ay:.56, look:t < 5.61 ? {x:clamp((f.x - R.x)/60, -1, 1), y:-.7} : {x:0, y:0}} },
    back(X, t){ const N = this.NET, a = seg(t, 2.42, 2.75)*(1 - seg(t, 6.16, 6.49)), rip = bump(t, 5.588, 5.94);
      if(a <= 0) return; X.save(); X.globalAlpha = a; X.strokeStyle = 'rgba(255,255,255,.75)'; X.lineWidth = 2; X.beginPath(); X.moveTo(N.x - 18, N.y); X.lineTo(N.x - 18, N.y - 34); X.lineTo(N.x + 22, N.y - 34); X.lineTo(N.x + 22, N.y); X.stroke();
      X.strokeStyle = 'rgba(255,255,255,.22)'; X.lineWidth = 1; for(let i = 1; i < 6; i++){ X.beginPath(); X.moveTo(N.x - 18 + i*6.6, N.y - 34); X.lineTo(N.x - 18 + i*6.6 + rip*3, N.y); X.stroke() }
      for(let i = 1; i < 5; i++){ X.beginPath(); X.moveTo(N.x - 18, N.y - 34 + i*6.8); X.lineTo(N.x + 22, N.y - 34 + i*6.8 + rip*2); X.stroke() } X.restore() },
    front(X, t){ if(t < D.T.drop || t > 6.27) return; const f = this.fileAt(t); drawDoc(X, f.x, f.y, .62, f.rot, 1 - seg(t, 5.83, 6.27)) },
  },
};

/* ---------------- Memo ---------------- */
function paperStack(X, x, y, n, k, a = 1){
  if(k <= .01) return;
  const w = 52, h = 66;
  X.save(); X.globalAlpha *= a; X.translate(x, y); X.scale(k, k);
  for(let i = n - 1; i >= 0; i--){ X.save(); X.translate(i*4, -i*2); X.rotate(i*.03);
    X.fillStyle = 'rgba(0,0,0,.18)'; rr(X, -w/2 + 3, -h + 4, w, h, 3); X.fill(); X.fillStyle = '#FFFEF8'; rr(X, -w/2, -h, w, h, 3); X.fill();
    X.strokeStyle = 'rgba(96,165,250,.45)'; X.lineWidth = 1; for(let j = 1; j < 8; j++){ X.beginPath(); X.moveTo(-w/2 + 4, -h + j*h/8); X.lineTo(w/2 - 4, -h + j*h/8); X.stroke() }
    X.restore() }
  X.restore();
}
/** Bruk's helmet as a prop at size S: an iron dome with a rim band and two horns, for the greeting's drop-in. */
function orcHelmet(X, x, y, S, rot = 0, a = 1){
  X.save(); X.translate(x, y); X.rotate(rot); X.globalAlpha *= a;
  const ax = S*.50, ay = S*.30, rim = S*.08;
  // horns, behind the dome
  for(const sd of [-1, 1]){
    X.fillStyle = '#D9CDB4'; X.beginPath(); X.moveTo(sd*ax*.72, ay*.1); X.quadraticCurveTo(sd*ax*1.2, -ay*.6, sd*ax*1.0, -ay*1.9); X.quadraticCurveTo(sd*ax*1.0, -ay*.3, sd*ax*.5, 0); X.closePath(); X.fill();
  }
  const g = X.createLinearGradient(0, -ay, 0, ay*.4); g.addColorStop(0, '#7B8491'); g.addColorStop(1, '#5B6470');
  X.fillStyle = g; X.beginPath(); X.ellipse(0, 0, ax, ay, 0, Math.PI, TAU); X.lineTo(ax, rim); X.lineTo(-ax, rim); X.closePath(); X.fill();
  X.fillStyle = '#2E343D'; rr(X, -ax, 0, ax*2, rim, rim*.4); X.fill();
  X.restore();
}
/** The forearm from the body's side to the fist. */
function orcArm(X, x0, y0, x1, y1, S, a = 1){
  X.save(); X.globalAlpha *= a; X.strokeStyle = '#5E9E4A'; X.lineWidth = S*.17; X.lineCap = 'round';
  X.beginPath(); X.moveTo(x0, y0); X.quadraticCurveTo((x0 + x1)/2 + S*.1, Math.min(y0, y1) - S*.1, x1, y1); X.stroke(); X.restore();
}
/** A green fist, knuckles up, at size S. */
function orcFist(X, x, y, S, a = 1){
  X.save(); X.translate(x, y); X.globalAlpha *= a;
  X.fillStyle = '#5E9E4A'; rr(X, -S*.14, -S*.14, S*.28, S*.28, S*.07); X.fill();
  X.strokeStyle = 'rgba(0,0,0,.28)'; X.lineWidth = S*.03; X.lineCap = 'round';
  X.beginPath(); for(const k of [-1, 0, 1]){ X.moveTo(k*S*.075, -S*.12); X.lineTo(k*S*.075, -S*.04) } X.stroke();
  X.restore();
}
/** The flattened file: the doc's paper as a slab, squashed to sy. */
function orcSlab(X, x, y, sx, sy, a = 1){
  if(a <= .01) return;
  const w = 34*sx, h = 42*sy;
  X.save(); X.translate(x, y); X.globalAlpha *= a;
  X.fillStyle = '#F4F4F6'; rr(X, -w/2, -h, w, h, Math.min(3, h/2)); X.fill();
  X.fillStyle = '#3B82F6'; rr(X, -w*.32, -h*.6, w*.64, Math.max(1.2, h*.16), 1); X.fill();
  X.restore();
}

MOMENTS.orc = {
  greet: {
    title:'Stomp',
    blurb:'Bruk stomps in from the left, dust at every step. He stops, looks up, and the helmet drops onto his head with a clang. Then a flex.',
    beats:[[0, ''], [.3, 'Stomps in'], [2.0, 'Stops'], [2.1, 'The helmet drops out of the notch'], [2.6, 'Flex']],
    cues:[[0, b => { b.mem.helmetOff = true }],
          [2.55, b => { b.mem.helmetOff = false; b.hop(1, .1); b.emitAt('txt', 1, {x:.6, y:-.9, vx:.1, vy:-.2, life:.9, ch:'clang'}) }],
          [2.6, b => b.emote('flex')], ...SHARED_GREET_CUES],
    STEPS:[.3, .7, 1.1, 1.5],
    pose(t){
      const R = G.REST, x = kf(t, [[.3, -80], [1.9, R.x, E.lin]]);
      let y = R.y, sx = 1, sy = 1, jitter = 0;
      for(const s of this.STEPS){
        const land = bump(t, s + .25, s + .4);
        y -= 10*bump(t, s, s + .4); sx += .06*land; sy -= .06*land;
        if(t > s + .25 && t < s + .37) jitter += Math.sin(t*180)*2;
      }
      return {x:x + jitter, y, s:R.s, sx, sy, ay:.49, look:t < 2.0 ? {x:.4, y:.1} : t < 2.55 ? {x:0, y:-.6} : {x:0, y:0}};
    },
    front(X, t, st, p){
      const R = G.REST, foot = R.y + R.s*.49;
      for(const s of this.STEPS) dust(X, t, s + .25, kf(t, [[.3, -80], [1.9, R.x, E.lin]]) - 14, foot, 4, 5 + Math.round(s*10));
      // The helmet comes down the notch's own column, so the notch hides it until it emerges: a steady fall, no easing.
      if(t >= 2.1 && t < 2.55){ const k = seg(t, 2.1, 2.55); orcHelmet(X, p.x, lerp(14, p.y - p.s*.40, k), p.s, (1 - k)*.12) }
    },
  },
  drop: {
    title:'Smash',
    blurb:'The file lands. Bruk raises a fist and brings it down; the file goes flat, and lies there while the upload fills. Then a flex.',
    beats:[[D.T.drop, 'The file lands'], [D.T.drop + .4, 'Fist up'], [D.T.drop + .75, 'Smash'], [D.T.prog0, 'Flat'], [D.T.prog1, 'Proud']],
    cues:[[D.T.drop + .75, b => b.emote('surprised')], [D.T.prog1, b => b.emote('flex')]],
    SLAB:{x:206, y:D.FLOOR},
    filePos(t){ const f0 = heldFile(D.T.drop), k = seg(t, D.T.drop, D.T.drop + .363); return {x:lerp(f0.x, this.SLAB.x, k), y:lerp(f0.y, this.SLAB.y - 21, E.in(k)), rot:k*.3} },
    pose(t){
      const R = D.REST, smash = D.T.drop + .75, j = (t > smash && t < smash + .15) ? Math.sin(t*200)*3 : 0;
      const f = this.filePos(t);
      return {x:R.x + j, y:R.y, s:R.s, sx:1, sy:1, ay:.49,
              look:t < smash ? {x:clamp((f.x - R.x)/80, -1, 1), y:.6} : {x:.5, y:.4},
              eye:t > smash - .05 && t < smash + .3 ? 'wide' : t > D.T.prog0 && t < D.T.prog1 ? 'happy' : null};
    },
    front(X, t){
      const S = this.SLAB, smash = D.T.drop + .75, fistUp = D.T.drop + .4, fade = 1 - seg(t, D.T.back, D.T.back + .4);
      if(t >= D.T.drop && t < smash){ const f = this.filePos(t); drawDoc(X, f.x, f.y, 1, f.rot, 1) }
      else if(t >= smash){ const k = Eb(seg(t, smash, smash + .12)); orcSlab(X, S.x, S.y - 2, lerp(1, 1.3, k), lerp(1, .18, k), fade) }
      if(t >= fistUp && t < smash + .14){
        const up = E.out(seg(t, fistUp, fistUp + .2)), down = E.in(seg(t, fistUp + .2, smash)), a = 1 - seg(t, smash + .03, smash + .14);
        const fx = S.x - 8, fy = lerp(D.REST.y - 6, S.y - 72, up) + down*(S.y - 26 - (S.y - 72));
        orcArm(X, D.REST.x + D.REST.s*.42, D.REST.y + D.REST.s*.12, fx, fy, D.REST.s, a);
        orcFist(X, fx, fy, D.REST.s, a);
      }
      dust(X, t, smash, S.x, S.y, 5, 11);
    },
  },
};

MOMENTS.clip = {
  greet: {
    title:'Bends into shape',
    blurb:'A straight wire drops out of the notch and bends itself into a paperclip, taps the glass, and offers to help.',
    beats:[[0, ''], [.405, 'A straight wire drops in'], [0.9, 'Bends into a clip'], [1.53, 'Taps the glass'], [1.845, 'It looks like…']],
    cues:[[.009, b => { b.mem.pose = 'line'; b.mem.poseName = 'line'; b.mem.poseK = 1 }], [0.9, b => { b.mem.pose = null }], [1.53, b => b.emote('tap')], ...SHARED_GREET_CUES],
    pose(t){ const R = G.REST, y = t < .81 ? lerp(-40, R.y, E.out(seg(t, .405, .81))) : R.y;
      return {x:R.x - 40, y, s:R.s, rot:Math.sin(t*7)*.06*bump(t, .81, 1.44), look:{x:t > 1.8 ? .5 : 0, y:0}} },
    front(X, t){ const k = seg(t, 1.845, 2.025)*(1 - seg(t, 2.79, 2.97));
      balloon(X, G.REST.x - 7.2, G.REST.y - 16.2, 'Hi! It looks like you\'re starting your day.', k, seg(t, 1.89, 2.61)) },
  },
  drop: {
    title:'Clip it',
    blurb:'The file becomes a sheet of paper. Memo hops onto its edge and clips it — more pages join the stack as it is taken.',
    beats:[[D.T.drop, 'Becomes a page'], [2.695, 'Clipped'], [D.T.prog0, 'The stack grows'], [D.T.prog1, 'Filed']],
    PAGE:{x:206, y:D.FLOOR},
    cues:[[3.135, b => b.emote('proud')], [D.T.prog1, b => b.emote('wink')]],
    pose(t){ const R = D.REST, P = this.PAGE, top = P.y - 66 + 3;
      let x = R.x, y = R.y;
      if(t > 2.695 && t < 3.135){ x = lerp(R.x, P.x, E.inOut(seg(t, 2.695, 3.135))); y = arc(t, 2.695, 3.135, R.y, top, 24) }
      else if(t >= 3.135 && t < 5.885){ x = P.x; y = top + 2*bump(t, 3.135, 3.3) }
      else if(t >= 5.885){ x = lerp(P.x, R.x + 10, E.inOut(seg(t, 5.885, 6.325))); y = arc(t, 5.885, 6.325, top, R.y, 20) }
      return {x, y, s:R.s, look:t < 2.695 ? {x:.8, y:.3} : {x:0, y:.2}} },
    back(X, t){ const P = this.PAGE, k = Eb(seg(t, D.T.drop + .165, 2.64)), p = progressAt(t);
      paperStack(X, P.x, P.y, 1 + Math.floor(p*3.01), k, 1 - seg(t, 6.16, 6.49)) },
    front(X, t){ const P = this.PAGE;
      if(t >= D.T.drop && t < 2.475){ const f0 = heldFile(D.T.drop), k = seg(t, D.T.drop, 2.475); drawDoc(X, lerp(f0.x, P.x, k), lerp(f0.y, P.y - 33, k), lerp(1, 1.3, k), 0, 1 - seg(t, 2.31, 2.475)) }
      const b = seg(t, D.T.prog1 + .055, D.T.prog1 + .22)*(1 - seg(t, 6.05, 6.27)); balloon(X, P.x + 18, P.y - 74, 'Filed!', b, 1) },
  },
};
