/*
  buddies.js — the twelve buddies and the engine that draws them, shared by
  buddy-roster.html (looks, states, emotes) and buddy-scenes.html
  (scenes on the desktop and in the island). A classic script: everything it
  declares is a global the pages use directly.

  Every glow is a radial gradient, never shadowBlur, so what is drawn here
  ports 1:1 to the Swift engine.
*/
/* ---------------- helpers (same maths as the prototype) ---------------- */
/** The engine's clock, in ms. A page can replace `CLOCK.now` to run time
    slower, pause it, or replay it frame by frame (buddy-moments.html). */
const CLOCK = { now: () => performance.now() };
const NOW = () => CLOCK.now();
const TAU = Math.PI*2;
const $ = id => document.getElementById(id);
const lerp = (a,b,t) => a+(b-a)*t;
const clamp = (v,lo,hi) => Math.max(lo,Math.min(hi,v));
const seg = (t,a,b) => clamp((t-a)/(b-a),0,1);
const smooth = (a,b,v) => { const k=clamp((v-a)/(b-a),0,1); return k*k*(3-2*k) };
const hexRgb = h => { h=h.replace('#',''); const n=parseInt(h,16); return [(n>>16)&255,(n>>8)&255,n&255] };
/** A colour [r, g, b] (0–255) at opacity `a`, as canvas CSS. */
const rgba = (c, a) => 'rgba(' + [0, 1, 2].map(i => c[i] | 0).join(',') + ',' + a + ')';
/** Two colours mixed, `t` of the way from `a` to `b`. */
const mix = (a, b, t) => [0, 1, 2].map(i => lerp(a[i], b[i], t));
const WHITE = [255,255,255], BLACK = [0,0,0];

const E = {
  out:   t => 1-Math.pow(1-t,3),
  in:    t => t*t*t,
  inOut: t => t<.5 ? 4*t*t*t : 1-Math.pow(-2*t+2,3)/2,
  lin:   t => t,
  back:  t => { const c1=1.3,c3=c1+1; return 1+c3*Math.pow(t-1,3)+c1*Math.pow(t-1,2) },
};

function rr(x,X,Y,W,H,R){
  R=Math.max(0,Math.min(R,W/2,H/2));
  x.beginPath(); x.moveTo(X+R,Y);
  x.arcTo(X+W,Y,X+W,Y+H,R); x.arcTo(X+W,Y+H,X,Y+H,R);
  x.arcTo(X,Y+H,X,Y,R); x.arcTo(X,Y,X+W,Y,R); x.closePath();
}
/** A drop of water `s` tall each way, round at the bottom. */
function waterDrop(x, s){
  x.beginPath();
  x.moveTo(0, -s);
  x.quadraticCurveTo(0.8*s, 0.2*s, 0, 0.6*s);
  x.quadraticCurveTo(-0.8*s, 0.2*s, 0, -s);
}
function heart(x,s){
  x.beginPath(); x.moveTo(0,s*.38);
  x.bezierCurveTo(-s*1.05,-s*.15,-s*.5,-s*.95,0,-s*.38);
  x.bezierCurveTo(s*.5,-s*.95,s*1.05,-s*.15,0,s*.38); x.closePath();
}
function starPath(x,ro,ri){
  x.beginPath();
  for(let i=0;i<10;i++){ const r=i%2?ri:ro, a=-Math.PI/2+i*Math.PI/5; x.lineTo(Math.cos(a)*r,Math.sin(a)*r) }
  x.closePath();
}
/** A filled triangle whose corners are rounded by stroking it in its own colour. */
function tri(x,ax,ay,bx,by,cx,cy,round,fill){
  x.beginPath(); x.moveTo(ax,ay); x.lineTo(bx,by); x.lineTo(cx,cy); x.closePath();
  x.fillStyle=fill; x.fill();
  if(round>0){ x.strokeStyle=fill; x.lineWidth=round; x.lineJoin='round'; x.stroke() }
}

/* ---------------- geometry: portable polygon samplers ---------------- */
const SEGS = 96;

/** Superellipse |x/hw|^n + |y/hh|^n = 1, sampled closed. Mirrors BuddyShape. */
function superellipse(hw,hh,n,segs=SEGS){
  const e=2/n, pts=[];
  for(let i=0;i<=segs;i++){
    const a=i/segs*TAU, ca=Math.cos(a), sa=Math.sin(a);
    pts.push([hw*Math.sign(ca)*Math.pow(Math.abs(ca),e), hh*Math.sign(sa)*Math.pow(Math.abs(sa),e)]);
  }
  return pts;
}
/** Where a ray from the centre leaves a rounded rect. Mirrors BuddyShape.rayRoundedRect. */
function rayRoundedRect(ca,sa,W,H,cr){
  const ax=Math.abs(ca), ay=Math.abs(sa);
  let t=Math.min(ax>1e-9?W/ax:Infinity, ay>1e-9?H/ay:Infinity);
  let px=ax*t, py=ay*t;
  if(px>W-cr && py>H-cr){
    const cx=W-cr, cy=H-cr, b=ax*cx+ay*cy, c=cx*cx+cy*cy-cr*cr;
    t=b+Math.sqrt(Math.max(0,b*b-c)); px=ax*t; py=ay*t;
  }
  return [Math.sign(ca)*px, Math.sign(sa)*py];
}
/**
 * The mailbox morph: each vertex travels to where the ray at its sample angle
 * leaves the mailbox rect. Mirrors BuddyShape.body, and works for any outline
 * sampled by angle — which is why every silhouette here is.
 */
function morphPts(pts,m,R){
  if(m<=0) return pts;
  const n=pts.length-1;
  return pts.map((p,i)=>{
    const a=i/n*TAU, q=rayRoundedRect(Math.cos(a),Math.sin(a),R*1.0,R*.94,R*.42);
    return [lerp(p[0],q[0],m), lerp(p[1],q[1],m)];
  });
}
function polyPath(pts){
  const p=new Path2D(); p.moveTo(pts[0][0],pts[0][1]);
  for(let i=1;i<pts.length;i++) p.lineTo(pts[i][0],pts[i][1]);
  p.closePath(); return p;
}
const geo = (pts,rx,ry) => ({pts, rx, ry, path:polyPath(pts)});
/** Attachments shrink into the mailbox, and are dropped when drawn too small to read. */
const hardware = (R,m) => (1-m)*smooth(7,9.5,R);

/* ---------------- states and emotes (the engine's) ---------------- */
/* ring: how the state ring moves; pip: the symbol in the state pip. */
const STATES = {
  idle:      {label:'Idle',      col:'#E6E9EE', tint:0,   eye:'pill',   glow:'#FFFFFF', ga:.35, go:.25, ring:null, pip:null},
  working:   {label:'Working',   col:'#50ABFB', tint:.72, eye:'pill',   glow:'#50ABFB', go:.55, ring:'spin', pip:'dots'},
  thinking:  {label:'Thinking',  col:'#B888FA', tint:.72, eye:'pill',   glow:'#B888FA', go:.5,  look:[.55,.55], ring:'orbit', pip:'dots'},
  searching: {label:'Searching', col:'#8D9BFF', tint:.72, eye:'pill',   glow:'#8D9BFF', go:.55, scan:1, ring:'sweep', pip:'search'},
  finished:  {label:'Finished',  col:'#14C37C', tint:.35, eye:'happy',  glow:'#14C37C', go:.5, ring:'solid', pip:'check'},
  error:     {label:'Error',     col:'#FB7570', tint:.78, eye:'flat',   glow:'#FB7570', go:.55, ring:'solid', pip:'cross'},
  approval:  {label:'Approval',  col:'#D69715', tint:.78, eye:'wide',   glow:'#D69715', go:.6,  bounce:1, ring:'pulse', pip:'!'},
  question:  {label:'Question',  col:'#15B9CC', tint:.75, eye:'pill',   glow:'#15B9CC', go:.55, tilt:.17, ring:'pulse', pip:'?'},
  ratelimit: {label:'Rate limit',col:'#F38230', tint:.72, eye:'tired',  glow:'#F38230', go:.45, sweat:1, ring:'dashed', pip:'pause'},
  sleeping:  {label:'Sleeping',  col:'#94A3B8', tint:.32, eye:'closed', glow:'#94A3B8', go:.2,  breathe:1, zz:1, ring:'dim', pip:'z'},
  dizzy:     {label:'Dazed',     col:'#EE74B3', tint:.7,  eye:'spiral', glow:'#EE74B3', go:.55, ring:'dashspin', pip:'@'},
};
/*
  Emotes every buddy has. Each is an eye shape plus body motion and, for
  some, a particle. A buddy adjusts them in two ways (its `emotes`):
  the same key adds to the shared motion (or replaces it with replace:true),
  and its painter reads o.em to move its own parts — Miso's ears, Sol's rays,
  Kai's mouth. A key no shared emote has is a signature emote: only that
  buddy does it.
*/
const EMOTES = {
  love:     {eye:'heart', d:2000, run(b,d){
              b.anim('blush',[[1,300,E.out],[1,d-600,E.lin],[0,300,E.inOut]]); b.emit('heart',4);
              b.anim('tilt',[[.1,350,E.inOut],[-.1,500,E.inOut],[.08,500,E.inOut],[0,400,E.inOut]]);
              b.anim('sx',[[1.06,110,E.out],[1,160,E.out],[1.05,110,E.out],[1,220,E.out]]) }},
  happy:    {eye:'happy', d:1400, run(b){ b.anim('blush',[[.6,200,E.out],[.6,600,E.lin],[0,500,E.inOut]]); b.hop(2,.16) }},
  laugh:    {eye:'happy', d:1700, run(b){
              b.anim('blush',[[.5,150,E.out],[.5,1000,E.lin],[0,400,E.inOut]]); b.hop(5,.07,90);
              b.anim('tilt',[[-.07,120,E.out],[.07,160,E.inOut],[-.05,160,E.inOut],[.04,160,E.inOut],[0,200,E.out]]) }},
  surprised:{eye:'dot', d:1400, run(b){
              b.anim('oy',[[-.3,140,E.out],[0,380,E.back]]); b.anim('es',[[1.3,120,E.out],[1.3,600,E.lin],[1,400,E.inOut]]);
              b.anim('sy',[[1.12,120,E.out],[1,380,E.back]]); b.anim('sx',[[.92,120,E.out],[1,380,E.back]]);
              b.emitAt('bang',1,{x:.6,y:-.8,vx:.05,vy:-.2,life:1}) }},
  proud:    {eye:'star', d:1800, run(b,d){
              b.emit('star',5);
              for(const k of['sx','sy']) b.anim(k,[[1.07,300,E.back],[1.07,d-700,E.lin],[1,400,E.inOut]]);
              b.anim('pitch',[[.28,300,E.out],[.28,d-700,E.lin],[0,400,E.inOut]]) }},
  wink:     {eye:'wink', d:1100, run(b){ b.anim('tilt',[[.14,180,E.out],[.14,500,E.lin],[0,350,E.inOut]]); b.emitAt('spark',1,{x:.45,y:-.35,vx:.15,vy:-.2,life:.9}) }},
  yawn:     {eye:'tired', d:2200, run(b){
              b.anim('sy',[[1.12,700,E.inOut],[1.12,500,E.lin],[.96,350,E.inOut],[1,400,E.out]]);
              b.anim('sx',[[.93,700,E.inOut],[.93,500,E.lin],[1.03,350,E.inOut],[1,400,E.out]]);
              b.anim('pitch',[[.3,700,E.inOut],[.3,500,E.lin],[0,700,E.inOut]]);
              b.anim('open',[[.35,700,E.inOut],[.1,500,E.lin],[1,500,E.out]]) }},
  sad:      {eye:'tired', d:2200, run(b,d){
              for(const [k,v] of [['oy',.12],['pitch',-.3],['sy',.95]]) b.anim(k,[[v,500,E.inOut],[v,d-1000,E.lin],[k==='sy'?1:0,500,E.inOut]]);
              b.emitAt('tear',1,{x:-.3,y:-.05,vx:0,vy:.25,life:1.2,grav:.9}) }},
  annoyed:  {eye:'line', d:1500, run(b){
              b.anim('ox',[[.06,60,E.out],[-.06,80,E.inOut],[.05,80,E.inOut],[-.04,80,E.inOut],[0,90,E.out]]);
              b.emitAt('vein',1,{x:.6,y:-.72,vx:0,vy:0,life:1.2}) }},
  confused: {eye:'dot', d:1800, run(b,d){
              b.anim('tilt',[[-.22,300,E.back],[-.22,d-700,E.lin],[0,400,E.inOut]]);
              b.anim('yaw',[[.35,300,E.inOut],[-.35,500,E.inOut],[0,500,E.inOut]]);
              b.emitAt('q',1,{x:.6,y:-.85,vx:.05,vy:-.15,life:1.4}) }},
  dance:    {eye:'happy', d:2400, run(b){
              const tk=[], ok=[];
              for(let i=0;i<6;i++){ tk.push([i%2?-.14:.14,200,E.inOut]); ok.push([i%2?.06:-.06,200,E.inOut]) }
              tk.push([0,200,E.out]); ok.push([0,200,E.out]);
              b.anim('tilt',tk); b.anim('ox',ok); b.hop(6,.08,100);
              b.emitAt('note',3,{x:.5,y:-.6,vx:.15,vy:-.3,life:1.4,spread:.5}) }},
};
/** Motions that are not an EMOTES entry, with how long each lasts (for the looping strip). */
const MOTIONS = {wave:1600, roll:700, slap:400};
/** The running emote if it is one of `ks`, else null. */
const emo = (o,...ks) => o && o.em && ks.includes(o.em.k) ? o.em : null;
/** 0 → 1 → 0 over an emote's progress: rises by `a`, falls from `b`. */
const env = (p,a=.15,b=.8) => smooth(0,a,p)*(1-smooth(b,1,p));
/** Which mouth a buddy with one should wear for the running emote and state. */
function mouthFor(o){
  if(emo(o,'laugh','dance')) return 'laugh';
  if(emo(o,'yawn')) return 'yawn';
  if(emo(o,'surprised','boo')) return 'o';
  if(emo(o,'sad') || o.state==='error') return 'frown';
  if(emo(o,'annoyed') || LOW[o.state]) return 'flat';
  return 'smile';
}
/** Draws that mouth: a curve, or a filled opening. */
function drawMouth(x,mx,my,w,R,kind,ink,p){
  x.strokeStyle=ink; x.fillStyle=ink; x.lineCap='round'; x.lineWidth=Math.max(.7,R*.035);
  if(kind==='laugh'){ x.beginPath(); x.moveTo(mx-w,my-R*.02); x.quadraticCurveTo(mx,my+R*.26,mx+w,my-R*.02); x.closePath(); x.fill(); return }
  if(kind==='o'||kind==='yawn'){ const k=kind==='yawn'?.6+.4*env(p,.3,.6):1; x.beginPath(); x.ellipse(mx,my+R*.04,w*.45*k,R*.09*k*(kind==='yawn'?1.5:1),0,0,TAU); x.fill(); return }
  const bend = kind==='smile' ? R*.09 : kind==='frown' ? -R*.07 : 0;
  x.beginPath(); x.moveTo(mx-w,my); x.quadraticCurveTo(mx,my+bend*2,mx+w,my); x.stroke();
}
const EYE_SHAPES = ['pill','wide','dot','line','flat','happy','closed','spiral','heart','star','tired','wink','cup'];
const SWATCHES = [
  {name:'Claude Code', color:'#F3F7FC'},
  {name:'Stripe',  color:'#635BFF'},
  {name:'n8n',     color:'#F7B32B'},
  {name:'Vercel',  color:'#38BDF8'},
  {name:'Resend',  color:'#2DD4A7'},
];
/** States in which a buddy with something to droop, droops it. */
const LOW = {error:1, ratelimit:1, sleeping:1, dizzy:1};

/* ---------------- shared paint ---------------- */

/** All thirteen engine eye shapes, plus the upload sequence's `content` arc. `sq` squares them off for a pixel screen. */
function eyeShape(x,shape,w,h,open,sd,ink,t,sq){
  x.fillStyle=ink; x.strokeStyle=ink;
  const cr = r => sq ? Math.min(r,w*.08) : r, cap = sq ? 'butt' : 'round';
  switch(shape){
    case 'wide': w*=1.16; h*=1.12;
    case 'pill': { const hh=Math.max(h*open,w*.3); rr(x,-w/2,-hh/2,w,hh,cr(Math.min(w/2,hh/2))); x.fill(); break }
    case 'dot': if(sq){ x.fillRect(-w*.4,-w*.4,w*.8,w*.8) } else { x.beginPath(); x.arc(0,0,w*.45,0,TAU); x.fill() } break;
    case 'line': x.rotate(-sd*.2); rr(x,-w*.78,-w*.21,w*1.56,w*.42,cr(w*.21)); x.fill(); break;
    case 'flat': rr(x,-w*.72,-w*.2,w*1.44,w*.4,cr(w*.2)); x.fill(); break;
    case 'happy': x.lineWidth=w*.5; x.lineCap=cap; x.beginPath(); x.arc(0,h*.18,w*.82,Math.PI*1.12,Math.PI*1.88); x.stroke(); break;
    case 'closed': x.lineWidth=w*.36; x.lineCap=cap; x.beginPath(); x.arc(0,-h*.08,w*.78,Math.PI*.15,Math.PI*.85); x.stroke(); break;
    case 'content': x.lineWidth=w*.5; x.lineCap=cap; x.beginPath(); x.arc(0,-h*.12,w*.85,Math.PI*.15,Math.PI*.85); x.stroke(); break;
    case 'spiral': { x.lineWidth=w*.22; x.lineCap=cap; x.beginPath(); for(let a=0;a<4.4*Math.PI;a+=.2){ const r=w*.06+a*w*.058, aa=a+t*9*sd, qx=Math.cos(aa)*r, qy=Math.sin(aa)*r; a?x.lineTo(qx,qy):x.moveTo(qx,qy) } x.stroke(); break }
    case 'heart': x.fillStyle='#FF4D6D'; heart(x,w*1.2); x.fill(); break;
    case 'star': x.fillStyle='#F7B32B'; x.rotate(t*1.5*sd); starPath(x,w*1.05,w*.46); x.fill(); break;
    case 'tired': rr(x,-w/2,-h*.02,w,h*.38,cr(w/2)); x.fill(); rr(x,-w*.62,-h*.1,w*1.24,w*.22,cr(w*.11)); x.fill(); break;
    case 'wink': if(sd<0){ rr(x,-w/2,-h/2,w,h,cr(w/2)); x.fill() } else { x.lineWidth=w*.5; x.lineCap=cap; x.beginPath(); x.arc(0,h*.18,w*.82,Math.PI*1.12,Math.PI*1.88); x.stroke() } break;
    case 'cup': { const hh=h*.55; x.beginPath(); x.moveTo(-w/2,-hh/2); x.lineTo(w/2,-hh/2); x.lineTo(w/2,hh/2-w/2); x.arc(0,hh/2-w/2,w/2,0,Math.PI); x.closePath(); x.fill(); break }
    default: rr(x,-w/2,-h/2,w,h,cr(w/2)); x.fill();
  }
}

/** The soft light an LED eye throws on a screen. A gradient, not a blur. */
function ledGlow(x,w,h,led,a){
  if(a<=0) return;
  const r=Math.max(w,h)*1.5, g=x.createRadialGradient(0,0,0,0,0,r);
  g.addColorStop(0,rgba(led,a)); g.addColorStop(1,rgba(led,0));
  x.fillStyle=g; x.beginPath(); x.arc(0,0,r,0,TAU); x.fill();
}

/**
 * How a buddy shows its state, beyond its face and motion (the State cue
 * buttons): 'glow' (today's corona), 'ring', 'pip', 'ringpip' or 'none'.
 * Every buddy calls corona() first, so this one switch covers all of them.
 */
function corona(x,o){
  if(o.cue && o.cue!=='glow') return;   // the ring is drawn by Bot.draw, around the whole painted buddy
  if(o.bc || !o.cfg) return;
  const {rx,ry}=o.g, cfg=o.cfg;
  const k=Math.max(o.tint,.25), a=(.45*k+.12)*cfg.go*(cfg.ga||1), reach=1.55+cfg.go*.5;
  const c=hexRgb(cfg.glow), r=Math.max(rx,ry)*reach, g=x.createRadialGradient(0,0,0,0,0,r);
  g.addColorStop(0,rgba(c,a)); g.addColorStop(.52,rgba(c,a)); g.addColorStop(1,rgba(c,0));
  x.fillStyle=g; x.beginPath(); x.ellipse(0,0,rx*reach,ry*reach,0,0,TAU); x.fill();
}

/**
 * The state ring follows the whole buddy — ears, tufts, rays, antenna,
 * arms, pot, wig — at a constant distance, as it already did for the shapes
 * whose body is their silhouette (Ember's tip, Wisp's hem).
 *
 * The buddy is painted into a layer first. Growing a shape by r is
 * stamping it around a circle of radius r (plus one of r/2, so small parts
 * leave no hole); the ring is the layer grown by gap + width minus the layer
 * grown by gap. Thin parts (an antenna stalk) are thickened by a small first
 * growth so the big circle of stamps cannot step over them. The ring's motion
 * is an angular mask around the buddy's centre.
 * Swift: the same two dilations (CIMorphologyMaximum, or the same stamping
 * into a drawLayer) and an AngularGradient mask.
 */
function stampAround(ctx,src,r){
  ctx.drawImage(src,0,0);
  if(r<=.5) return;
  const n=Math.max(8,Math.ceil(TAU*r/2.5));
  for(let i=0;i<n;i++){ const a=i/n*TAU; ctx.drawImage(src,Math.cos(a)*r,Math.sin(a)*r) }
  const h=Math.ceil(n/2);
  for(let i=0;i<h;i++){ const a=(i+.5)/h*TAU; ctx.drawImage(src,Math.cos(a)*r*.5,Math.sin(a)*r*.5) }
}

/**
 * What the ring looks like this frame: a colour, or an angular mask of arcs
 * over a faint full track. An arc spins while working, two orbit while
 * thinking, one sweeps while searching; the ring pulses when the user is
 * needed, is dashed when paused, dim and slowly breathing while asleep.
 */
function ringFill(ctx,cfg,t,cx,cy,pulse){
  const c=hexRgb(cfg.col);
  const arcs=(list,base,rot=0)=>{
    const g=ctx.createConicGradient(-Math.PI/2+rot*TAU,cx,cy), on=rgba(c,1), off=rgba(c,base), segs=[];
    for(const [s0,len] of list){ const st=((s0%1)+1)%1; if(st+len>1) segs.push([st,1],[0,st+len-1]); else segs.push([st,st+len]) }
    segs.sort((p,q)=>p[0]-q[0]);
    if(!segs.length) g.addColorStop(0,off);
    for(const [p,q] of segs){ g.addColorStop(p,off); g.addColorStop(p,on); g.addColorStop(q,on); g.addColorStop(q,off) }
    return g;
  };
  const dashes=(n,f,rot)=>arcs(Array.from({length:n},(_,i)=>[i/n,f/n]),0,rot);
  switch(cfg.ring){
    case 'spin':     return arcs([[t*.55,.28]],.22);
    case 'orbit':    return arcs([[t*.16,.12],[t*.16+.5,.12]],.22);
    case 'sweep':    return arcs([[(.5+.5*Math.sin(t*2.2))*.55,.2]],.22);
    case 'pulse':    return rgba(c,.55+.45*pulse);
    case 'dashed':   return dashes(16,.55,0);
    case 'dashspin': return dashes(16,.5,t*.4);
    case 'dim':      return rgba(c,.4+.12*Math.sin(t*1.2));
    default:         return rgba(c,1);
  }
}

/** Draws the ring for a bot whose buddy is already painted in its layer 0. */
function drawRing(x,bot,o,cx,cy,dpr,src=bot.layers[0]){
  const cfg=bot.cfg, {R,t,m}=o, vis=clamp(1-m*2,0,1);
  if(vis<=.01) return;
  const pulse=cfg.ring==='pulse' ? .5+.5*Math.sin(t*(cfg.pip==='!'?5.5:3.2)) : 0;
  const gap=Math.max(1.6,R*.1)*dpr, lw=Math.max(1.3,R*.055)*dpr*(1+.4*pulse), pre=Math.min(1.5*dpr,gap);
  const ax=bot.layer(1); stampAround(ax,src,pre);
  const bx=bot.layer(2), A=bot.layers[1];
  stampAround(bx,A,gap+lw-pre);
  bx.globalCompositeOperation='destination-out'; stampAround(bx,A,gap-pre);
  bx.globalCompositeOperation='source-in'; bx.fillStyle=ringFill(bx,cfg,t,cx*dpr,cy*dpr,pulse);
  bx.fillRect(0,0,bx.canvas.width,bx.canvas.height);
  bx.globalCompositeOperation='source-over';
  x.save(); x.setTransform(1,0,0,1,0,0); x.globalAlpha=vis; x.drawImage(bx.canvas,0,0); x.restore();
}

/**
 * The state pip: a small dot at the lower right in the state colour, with a
 * symbol — so the state never rests on colour alone. Too small to carry a
 * symbol, it is just the dot.
 */
function statePip(x,o){
  const cfg=o.cfg; if(!cfg || !cfg.pip || o.m>.5) return;
  const {R,t}=o, {rx,ry}=o.g;
  const pop=eased(o.mem,'pip'+cfg.pip,1,.25);
  const pulse=(cfg.ring==='pulse') ? 1+.12*Math.sin(t*(cfg.pip==='!'?5.5:3.2)) : 1;
  const r=Math.max(3.4,R*.22)*pop*pulse, px=rx*.72, py=ry*.68;
  const c=hexRgb(cfg.col), lum=(.2126*c[0]+.7152*c[1]+.0722*c[2])/255;
  const ink=lum>.55?'#0B0D12':'#FFFFFF';
  x.save(); x.translate(px,py);
  x.fillStyle='#0B0D12'; x.beginPath(); x.arc(0,0,r+Math.max(1.2,r*.22),0,TAU); x.fill();
  x.fillStyle=rgba(c,1); x.beginPath(); x.arc(0,0,r,0,TAU); x.fill();
  if(r>=4.5){
    x.strokeStyle=ink; x.fillStyle=ink; x.lineWidth=Math.max(1,r*.2); x.lineCap='round'; x.lineJoin='round';
    const u=r*.5;
    switch(cfg.pip){
      case 'dots': for(let i=-1;i<=1;i++){ const b=Math.max(0,Math.sin(t*(cfg.ring==='spin'?7:4)-i*.9))*u*.35; x.beginPath(); x.arc(i*u*.75,-b,Math.max(.7,r*.12),0,TAU); x.fill() } break;
      case 'search': x.beginPath(); x.arc(-u*.2,-u*.2,u*.55,0,TAU); x.stroke(); x.beginPath(); x.moveTo(u*.2,u*.2); x.lineTo(u*.75,u*.75); x.stroke(); break;
      case 'check': x.beginPath(); x.moveTo(-u*.75,0); x.lineTo(-u*.2,u*.55); x.lineTo(u*.8,-u*.55); x.stroke(); break;
      case 'cross': x.beginPath(); x.moveTo(-u*.6,-u*.6); x.lineTo(u*.6,u*.6); x.moveTo(u*.6,-u*.6); x.lineTo(-u*.6,u*.6); x.stroke(); break;
      case 'pause': x.beginPath(); x.moveTo(-u*.35,-u*.6); x.lineTo(-u*.35,u*.6); x.moveTo(u*.35,-u*.6); x.lineTo(u*.35,u*.6); x.stroke(); break;
      default: x.font=`800 ${r*1.35}px -apple-system, system-ui, sans-serif`; x.textAlign='center'; x.textBaseline='middle'; x.fillText(cfg.pip,0,r*.06);
    }
  }
  x.restore();
}

/**
 * The body fill every buddy shares: the task colour when there is one,
 * otherwise the buddy's own gradient, the state wash, the shadow rim and
 * the highlight — the same passes BotEngine.drawBody makes.
 */
function fillBody(x,o,top,bottom,gain){
  const {R,m,col,tint,bc}=o, {rx,ry,path}=o.g;
  if(bc){
    const g=x.createLinearGradient(rx*.6,-ry*.8,-rx*.7,ry*.85);
    g.addColorStop(0,rgba(mix(bc,WHITE,.38),1)); g.addColorStop(1,rgba(mix(bc,BLACK,.14),1));
    x.fillStyle=g; x.fill(path);
    return;
  }
  const g=x.createLinearGradient(rx*.7,-ry*.85,-rx*.8,ry*.9);
  g.addColorStop(0,top); g.addColorStop(1,bottom);
  x.fillStyle=g; x.fill(path);
  const wash=tint*(1-m)*gain*(o.wash===false?0:1);
  if(wash>.01){
    const tg=x.createLinearGradient(0,ry,0,-ry*.5);
    tg.addColorStop(0,rgba(col,.92*wash)); tg.addColorStop(1,rgba(col,0));
    x.fillStyle=tg; x.fill(path);
  }
  const sh=x.createRadialGradient(0,0,R*.15,0,0,R*1.25);
  sh.addColorStop(0,'rgba(0,0,0,0)'); sh.addColorStop(.6,'rgba(0,0,0,0)'); sh.addColorStop(1,'rgba(0,0,0,.2)');
  x.fillStyle=sh; x.fill(path);
  const hl=x.createRadialGradient(rx*.34,-ry*.46,0,rx*.34,-ry*.46,R*.42);
  hl.addColorStop(0,'rgba(255,255,255,.5)'); hl.addColorStop(1,'rgba(255,255,255,0)');
  x.fillStyle=hl; x.fill(path);
}

/** The colour pair for anything attached to the body: ears, rays, arms, trim. */
function trimOf(o,top,bottom){
  return o.bc ? [mix(o.bc,BLACK,.08), mix(o.bc,BLACK,.30)] : [hexRgb(top), hexRgb(bottom)];
}

/** Cheek blush, clipped to the body and travelling with the gaze as Luna's does. */
function cheeks(x,o,cy,floor,spread=.55){
  const {R,m,g}=o;
  const bl=Math.max(o.blush||0, floor, floor>0?o.tint*.5:0)*(1-m);
  if(bl<=.01) return;
  x.save(); x.clip(g.path);
  const yo=Math.sin(o.yaw||0)*g.rx*.8;
  x.fillStyle=`rgba(255,120,150,${.5*bl})`;
  for(const sd of[-1,1]){ x.beginPath(); x.ellipse(sd*g.rx*spread+yo,cy,R*.17,R*.1,0,0,TAU); x.fill() }
  x.restore();
}

/** Eyes clipped to the body, for every buddy whose face is the body itself. */
function bodyEyes(x,o,face){
  x.save(); x.clip(o.g.path); o.eyes(x,face); x.restore();
}

/**
 * A dark screen carrying LED eyes — Chip's visor and Pixel's CRT. Panel,
 * state glow, glass sheen, optional scanlines, blush bars, then the eyes.
 */
function drawScreen(x,o,v,led,opt){
  const {R,m,col,tint}=o;
  x.save(); x.clip(o.g.path);
  const vg=x.createLinearGradient(0,v.y,0,v.y+v.h);
  vg.addColorStop(0,opt.top); vg.addColorStop(1,opt.bottom);
  x.fillStyle=vg; rr(x,v.x,v.y,v.w,v.h,v.r); x.fill();
  x.save(); rr(x,v.x,v.y,v.w,v.h,v.r); x.clip();
  const gk=Math.max(tint,.2)*opt.glow;
  if(gk>.005){
    const c=opt.glowColor||col, sg=x.createRadialGradient(0,v.y+v.h*1.1,0,0,v.y+v.h*1.1,v.w*.75);
    sg.addColorStop(0,rgba(c,gk)); sg.addColorStop(1,rgba(c,0));
    x.fillStyle=sg; x.fillRect(v.x,v.y,v.w,v.h);
  }
  const sheen=x.createLinearGradient(v.x,v.y,v.x+v.w*.6,v.y+v.h);
  sheen.addColorStop(0,'rgba(255,255,255,.10)'); sheen.addColorStop(.5,'rgba(255,255,255,0)');
  x.fillStyle=sheen; x.fillRect(v.x,v.y,v.w,v.h);
  const bl=(o.blush||0)*(1-m);
  if(bl>.01){
    x.fillStyle=`rgba(255,120,150,${.85*bl})`;
    const yo=Math.sin(o.yaw||0)*v.hw*.25;
    for(const sd of[-1,1]){ rr(x, sd*v.hw*.66-R*.09+yo, v.cy+v.hh*.52, R*.18, R*.06, R*.03); x.fill() }
  }
  o.eyes(x,{cy:v.cy, tx:R*opt.travelX, ty:R*opt.travelY, ink:rgba(led,1), led, glow:opt.eyeGlow, square:opt.square});
  if(opt.over) opt.over(v);
  if(opt.scan>0 && R>9){
    const stepY=Math.max(2,R*opt.scan);
    x.fillStyle='rgba(0,0,0,.22)';
    for(let y=v.y; y<v.y+v.h; y+=stepY) x.fillRect(v.x,y,v.w,stepY*.45);
  }
  x.restore();
  x.strokeStyle='rgba(0,0,0,.35)'; x.lineWidth=Math.max(.75,R*.025);
  rr(x,v.x,v.y,v.w,v.h,v.r); x.stroke();
  x.restore();
}
/** A screen rect that settles lower and flatter as the head becomes the mailbox. */
function screenRect(R,P,m){
  const vw=R*lerp(P.vw,P.mvw,m), vh=R*lerp(P.vh,P.mvh,m), vy=R*lerp(P.vy,P.mvy,m);
  return {x:-vw, y:vy-vh, w:vw*2, h:vh*2, r:Math.min(R*P.vr,vw,vh), cy:vy, hw:vw, hh:vh};
}

/** The mailbox mouth, clipped inside the body. */
function drawSlot(x,path,slot){
  if(!slot) return;
  x.save(); x.clip(path);
  if(slot.rimA>.01){
    x.strokeStyle=`rgba(255,255,255,${slot.rimA})`; x.lineWidth=1; x.lineCap='round';
    x.beginPath(); x.moveTo(-slot.rimHW,slot.rimY); x.lineTo(slot.rimHW,slot.rimY); x.stroke();
  }
  if(slot.h>.8){
    const r=Math.min(slot.w/2,slot.h/2), g=x.createLinearGradient(0,slot.y,0,slot.y+slot.h);
    g.addColorStop(0,'#07080A'); g.addColorStop(1,'#10131A'); x.fillStyle=g;
    rr(x,slot.x,slot.y,slot.w,slot.h,r); x.fill();
    if(slot.h>4){
      x.strokeStyle=`rgba(255,255,255,${slot.lipA})`; x.lineWidth=1;
      x.beginPath(); x.moveTo(slot.x+r,slot.y+slot.h-.5); x.lineTo(slot.x+slot.w-r,slot.y+slot.h-.5); x.stroke();
    }
  }
  x.restore();
}

/** Painters keep a little eased state between frames (an ear going flat, a flower opening). */
function eased(mem,key,target,rate=.14){
  mem[key] = mem[key]==null ? target : lerp(mem[key],target,rate);
  return mem[key];
}
/** The wag a waving attachment makes: 0 at rest, oscillating while the wave runs. */
const wag = (o,amp) => o.wave ? Math.sin(13*o.wave.w)*amp*o.wave.k : 0;
const lift = o => o.wave ? o.wave.k : 0;

/* ---------------- the buddies ---------------- */
/*
  Each buddy is { P, shape(R, m, t, o), paint(x, o) }.

  shape returns the body polygon, already morphed, plus its resting half-extents.
  paint draws in body-local coordinates — the caller has translated, rotated and
  scaled — and calls o.eyes(x, face) where the eyes go. The three renderers each
  supply their own o.eyes, which is why one painter serves all of them.
*/
const EYES = {eyeW:.25, eyeH:.28, eyeSp:.35, eyeP:0};
const disc = function(R,m){ const P=this.P; return geo(morphPts(superellipse(R*P.hw,R*P.hh,P.deg),m,R), R*P.hw, R*P.hh) };

const CHARS = {

  luna: {
    name:'Luna', kind:'Moon', blurb:'The shipped buddy, now with real maria and craters on a turning sphere. No phase shadow.', fit:.96, hands:true,
    P:{hw:1.0, hh:.98, deg:2.0, cy:0, ...EYES, eyeP:-.06, blush:.2,
       seas:.6, seaSize:1.6, craters:.85, rays:.45, grain:.35, spin:1, tinted:.45,
       top:'#FBFAF6', bottom:'#C3C1BC', mare:'#6F7480', ink:'#241C16'},
    /*
      Everything on the surface lives at a longitude/latitude (degrees) on the
      near side, where it really is, and is projected onto the disc each frame:
      it turns with the gaze and flattens towards the limb, so the moon reads as
      a ball. Sizes are fractions of R.
      Maria are overlapping soft blobs — each sea is two or three, which is
      what gives them ragged edges.
    */
    maria:[
      // Oceanus Procellarum: the big western sea, most of the left side.
      {lon:-76,lat:28,r:.15,a:.4},{lon:-66,lat:14,r:.2,a:.45},{lon:-56,lat:0,r:.2,a:.45},{lon:-60,lat:-12,r:.14,a:.4},
      {lon:-46,lat:20,r:.18,a:.45},{lon:-40,lat:4,r:.15,a:.4},{lon:-52,lat:38,r:.12,a:.35},
      // Imbrium, and Frigoris as a thin band across the top
      {lon:-16,lat:35,r:.2,a:.55},{lon:-27,lat:30,r:.15,a:.45},{lon:-4,lat:41,r:.13,a:.45},{lon:-30,lat:46,r:.1,a:.35},
      {lon:-30,lat:57,r:.08,a:.35},{lon:-12,lat:59,r:.08,a:.35},{lon:8,lat:58,r:.08,a:.32},{lon:28,lat:57,r:.07,a:.3},
      // Insularum, Cognitum, Vaporum: the small seas joining west to east
      {lon:-24,lat:8,r:.11,a:.35},{lon:-23,lat:-10,r:.08,a:.35},{lon:4,lat:13,r:.07,a:.4},
      // Serenitatis into Tranquillitatis into Fecunditatis, and Crisium on its own
      {lon:18,lat:28,r:.14,a:.6},{lon:11,lat:21,r:.09,a:.45},
      {lon:28,lat:10,r:.14,a:.55},{lon:22,lat:3,r:.11,a:.45},{lon:39,lat:5,r:.1,a:.45},
      {lon:50,lat:-5,r:.1,a:.45},{lon:55,lat:-15,r:.07,a:.4},
      {lon:59,lat:17,r:.1,a:.7},
      // Nectaris, Nubium, Humorum
      {lon:35,lat:-15,r:.07,a:.5},{lon:-15,lat:-20,r:.12,a:.4},{lon:-5,lat:-25,r:.08,a:.35},{lon:-38,lat:-24,r:.08,a:.5},
    ],
    craterList:[
      {lon:-11,lat:-43,r:.075,d:.9, bright:1, rays:1},   // Tycho
      {lon:-20,lat:10, r:.06, d:.8, bright:.6, rays:.45}, // Copernicus
      {lon:-38,lat:8,  r:.035,d:.6, bright:.7},          // Kepler
      {lon:-47,lat:24, r:.03, d:.4, bright:1},           // Aristarchus
      {lon:-9, lat:52, r:.05, d:.9, floor:.35},          // Plato, dark floored
      {lon:26, lat:-36,r:.07, d:.7},
      {lon:46, lat:-40,r:.05, d:.7},
      {lon:6,  lat:-60,r:.06, d:.6},
      {lon:-30,lat:-55,r:.045,d:.6},
      {lon:60, lat:-22,r:.04, d:.6},
      {lon:3,  lat:-8, r:.03, d:.5},
    ],
    params:[
      ['Body', [['hw','half width',.85,1.15,.01], ['hh','half height',.85,1.15,.01], ['deg','roundness',1.8,3,.05]]],
      ['Surface', [['seas','maria',0,1,.01], ['seaSize','sea size',.8,2.4,.01], ['craters','craters',0,1.5,.01], ['rays','Tycho rays',0,1,.01], ['grain','grain',0,1,.01]]],
      ['Look', [['spin','turns with gaze',0,1.5,.01], ['tinted','surface on task colour',0,1,.01], ['blush','blush',0,.5,.01]]],
    ],
    colors:[['top','lit top'],['bottom','lit bottom'],['mare','maria'],['ink','eyes']],
    emotes:{
      spin:  {label:'spin', eye:'happy', d:1900, run(b){ b.anim('tilt',[[.08,450,E.inOut],[0,900,E.inOut]]) }},
      shine: {label:'shine', eye:'star', d:1800, run(b){ b.emitRing('spark',8,{r:1.25,speed:.3,life:1}) }},
    },
    shape:disc,
    /** Projects a surface point onto the disc: screen x/y, its facing (z, 0 at the limb) and the radial angle. */
    project(lon,lat,o){
      const P=this.P, {rx,ry}=o.g;
      const yaw=(o.yaw||0)*P.spin, pitch=(o.pitch||0)*P.spin;
      const la=lat*Math.PI/180, lo=lon*Math.PI/180+yaw+(o.spinX||0);
      let px=Math.cos(la)*Math.sin(lo), py=Math.sin(la), pz=Math.cos(la)*Math.cos(lo);
      const cp=Math.cos(pitch), sp=Math.sin(pitch);
      const py2=py*cp+pz*sp, pz2=pz*cp-py*sp;
      return {x:px*rx, y:-py2*ry, z:pz2, ang:Math.atan2(-py2*ry, px*rx)};
    },
    /** A surface disc of radius r, foreshortened by its facing. */
    spot(x,q,r){ x.beginPath(); x.ellipse(q.x,q.y,Math.max(r*q.z,.01),r,q.ang,0,TAU) },
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g;
      // spin: the surface turns once under a face that stays put.
      const sp=emo(o,'spin'); o.spinX=sp?E.inOut(clamp(sp.p/.85,0,1))*TAU:0;
      corona(x,o);
      fillBody(x,o,P.top,P.bottom,1);
      const fade=clamp(1-m*2,0,1)*(o.bc?P.tinted:1);
      if(fade>.01){
        x.save(); x.clip(path);
        const mare=o.bc?mix(o.bc,BLACK,.45):hexRgb(P.mare);
        // Maria: soft blobs drawn into one layer, where overlaps merge into a
        // flat sea, then laid on the moon once (Swift: a transparency layer).
        // Faded towards the limb so the edge stays bright.
        if(P.seas>0){
          const c=x.canvas, L=this.layer&&this.layer.width===c.width&&this.layer.height===c.height
            ? this.layer : (this.layer=new OffscreenCanvas(c.width,c.height));
          const lx=L.getContext('2d');
          lx.setTransform(1,0,0,1,0,0); lx.clearRect(0,0,L.width,L.height);
          lx.setTransform(x.getTransform());
          for(const b of this.maria){
            const q=this.project(b.lon,b.lat,o); if(q.z<=0) continue;
            const r=b.r*R*P.seaSize, a=Math.min(1,b.a*1.6)*smooth(0,.4,q.z);
            lx.save(); lx.translate(q.x,q.y); lx.rotate(q.ang); lx.scale(Math.max(q.z,.05),1);
            const mg=lx.createRadialGradient(0,0,0,0,0,r);
            mg.addColorStop(0,rgba(mare,a)); mg.addColorStop(.5,rgba(mare,a)); mg.addColorStop(1,rgba(mare,0));
            lx.fillStyle=mg; lx.beginPath(); lx.arc(0,0,r,0,TAU); lx.fill();
            lx.restore();
          }
          x.save(); x.setTransform(1,0,0,1,0,0); x.globalAlpha*=P.seas*.6*fade; x.drawImage(L,0,0); x.restore();
        }
        // Regolith grain — only where there are pixels enough to carry it.
        if(P.grain>0 && R>=40 && !o.bc){
          let seed=7;
          const rnd=()=>{ seed=(seed*16807)%2147483647; return seed/2147483647 };
          for(let i=0;i<160;i++){
            const lon=rnd()*180-90, lat=Math.asin(rnd()*2-1)*180/Math.PI, dark=rnd()<.35, s=.005+rnd()*.009;
            const q=this.project(lon,lat,o); if(q.z<=.05) continue;
            x.fillStyle=dark?`rgba(70,72,80,${.12*P.grain*fade*q.z})`:`rgba(255,255,255,${.35*P.grain*fade*q.z})`;
            this.spot(x,q,s*R); x.fill();
          }
        }
        // Tycho's (and Copernicus') ray systems: faint bright streaks.
        if(P.rays>0 && R>=24 && !o.bc) for(const c of this.craterList){
          if(!c.rays) continue;
          let seed=Math.round((c.lon+200)*7+c.lat*3);
          const rnd=()=>{ seed=(seed*16807)%2147483647; return seed/2147483647 };
          x.lineCap='round';
          for(let i=0;i<10;i++){
            const dir=rnd()*TAU, len=(.2+rnd()*.55)*c.rays;
            const steps=8; let prev=null;
            for(let k=0;k<=steps;k++){
              const d=len*k/steps*57.3;
              const q=this.project(c.lon+Math.cos(dir)*d/Math.max(.3,Math.cos(c.lat*Math.PI/180)),c.lat+Math.sin(dir)*d,o);
              if(prev && q.z>0 && prev.z>0){
                x.strokeStyle=`rgba(255,255,255,${.2*P.rays*fade*(1-k/steps)*q.z})`;
                x.lineWidth=Math.max(.8,R*.045*(1-k/steps*.5));
                x.beginPath(); x.moveTo(prev.x,prev.y); x.lineTo(q.x,q.y); x.stroke();
              }
              prev=q;
            }
          }
        }
        // Craters: lit from the upper right, like the body. The far wall
        // catches the light, the near one is in shadow, the rim glints.
        if(P.craters>0) for(const c of this.craterList){
          const q=this.project(c.lon,c.lat,o); if(q.z<=.08) continue;
          const r=c.r*R*Math.min(P.craters,1.15);
          if(r*Math.max(q.z,.3)<(c.r<.05?1.6:.8)) continue;
          const k=P.craters*fade*c.d*smooth(.08,.4,q.z);
          x.save(); x.translate(q.x,q.y); x.rotate(q.ang); x.scale(q.z,1); x.rotate(-q.ang);
          const lx=.55, ly=-.83;
          if(c.floor){ x.fillStyle=rgba(mare,c.floor*k); x.beginPath(); x.arc(0,0,r*.85,0,TAU); x.fill() }
          if(c.bright){
            const bg=x.createRadialGradient(0,0,0,0,0,r*1.8);
            bg.addColorStop(0,`rgba(255,255,255,${.55*c.bright*k})`); bg.addColorStop(1,'rgba(255,255,255,0)');
            x.fillStyle=bg; x.beginPath(); x.arc(0,0,r*1.8,0,TAU); x.fill();
          }
          const sg=x.createRadialGradient(lx*r*.45,ly*r*.45,r*.1,0,0,r);
          sg.addColorStop(0,`rgba(78,74,72,${.55*k})`); sg.addColorStop(.7,`rgba(96,92,90,${.25*k})`); sg.addColorStop(1,'rgba(96,92,90,0)');
          x.fillStyle=sg; x.beginPath(); x.arc(0,0,r,0,TAU); x.fill();
          x.strokeStyle=`rgba(255,255,255,${.7*k})`; x.lineWidth=Math.max(.6,r*.16);
          x.beginPath(); x.arc(0,0,r*.92,Math.atan2(-ly,-lx)-1.2,Math.atan2(-ly,-lx)+1.2); x.stroke();
          x.restore();
        }
        x.restore();
      }
      // shine: the whole disc lights up from inside, then settles.
      const sh=emo(o,'shine');
      if(sh){
        const k=env(sh.p,.2,.55)*(1-m);
        x.save(); x.clip(path);
        const lg=x.createRadialGradient(0,0,0,0,0,R*1.1);
        lg.addColorStop(0,`rgba(255,255,250,${.85*k})`); lg.addColorStop(1,`rgba(255,255,250,${.35*k})`);
        x.fillStyle=lg; x.fill(path); x.restore();
      }
      cheeks(x,o,ry*.2,P.blush);
      bodyEyes(x,o,{cy:ry*.14*m, tx:rx, ty:ry, ink:P.ink});
    },
  },

  buddy: {
    name:'Chip', kind:'Robot', blurb:'Has its own study, with every dimension adjustable.', fit:.86,
    P:{hw:1.00, hh:.86, deg:4.6, cy:.10, ...EYES,
       vw:.80, vh:.42, vy:-.02, vr:.26, mvw:.74, mvh:.28, mvy:.26, travelX:.85, travelY:.56,
       stalkH:.20, stalkW:.07, bulbR:.11, boltP:.12, boltH:.36, boltY:.04, boltR:.05,
       ledMix:.30, tintGain:.35, visorGlow:.35, eyeGlow:.28,
       top:'#F4F6FA', bottom:'#AEB6C4', trimTop:'#D3D8E2', trimBottom:'#8A93A5', visorTop:'#0A0D13', visorBottom:'#171C28'},
    params:[], colors:[],
    emotes:{
      beep:    {label:'beep', eye:'wide', d:1400, run(b){ b.emitAt('txt',2,{x:.15,y:-1.15,vx:.25,vy:-.3,life:1,ch:'beep',spread:.4}) }},
      reboot:  {label:'reboot', eye:null, d:2400},
      annoyed: {run(b){ b.emitAt('zap',2,{x:0,y:-1.15,vx:0,vy:-.25,life:.6,spread:.5}) }},
    },
    shape:disc,
    paint(x,o){
      const P=this.P, {R,m,g,t}=o, {rx,ry}=g, hs=hardware(R,m);
      let led=mix(o.col,WHITE,P.ledMix);
      // reboot: the screen goes dark, a line draws across, the eyes come back.
      const rb=emo(o,'reboot');
      if(rb){
        const eyes0=o.eyes;
        o={...o, eyes:(ctx,face)=>{
          const p=rb.p;
          if(p<.35) return;
          if(p<.55){ ctx.fillStyle=face.ink; const w=R*1.2*smooth(.35,.5,p); ctx.fillRect(-w/2,face.cy-R*.015,w,Math.max(1,R*.03)); return }
          eyes0(ctx,face);
        }};
      }
      corona(x,o);
      if(hs>.01){
        const trim=trimOf(o,P.trimTop,P.trimBottom);
        x.save(); x.globalAlpha*=clamp(hs*1.6,0,1);
        const by0=R*(P.boltY-P.boltH/2), bh=R*P.boltH, bw=R*P.boltP*hs+R*.04;
        const bg=x.createLinearGradient(0,by0,0,by0+bh);
        bg.addColorStop(0,rgba(trim[0],1)); bg.addColorStop(1,rgba(trim[1],1));
        for(const sd of[-1,1]){ x.fillStyle=bg; rr(x, sd>0?rx-R*.04:-rx+R*.04-bw, by0, bw, bh, R*P.boltR); x.fill() }
        const len=R*P.stalkH*hs, bulb=R*P.bulbR*hs, w=Math.max(R*P.stalkW,1), by=-len-bulb;
        const active=clamp(o.tint/.7,0,1);
        let k=lerp(.85,.55+.45*(.5+.5*Math.sin(t*3.2)),active)*(o.state==='sleeping'?.5:1);
        // the antenna answers emotes: blinks on beep, goes pink for love, dark on reboot
        let bulbLed=led;
        if(emo(o,'beep')) k=(t*12)%1<.5?1:.2;
        if(emo(o,'love')){ bulbLed=hexRgb('#FF6B9A'); k=.7+.3*Math.sin(t*9) }
        if(rb) k=rb.p<.35?.1:rb.p<.6?((t*10)%1<.5?1:.2):k;
        x.save(); x.translate(0,-ry); x.rotate((o.yaw||0)*.3+wag(o,.42));
        x.fillStyle=rgba(trim[1],1); rr(x,-w/2,-len,w,len+R*.08,w/2); x.fill();
        const halo=x.createRadialGradient(0,by,0,0,by,bulb*2.6);
        halo.addColorStop(0,rgba(bulbLed,.5*k)); halo.addColorStop(1,rgba(bulbLed,0));
        x.fillStyle=halo; x.beginPath(); x.arc(0,by,bulb*2.6,0,TAU); x.fill();
        const bf=x.createRadialGradient(-bulb*.3,by-bulb*.3,0,0,by,bulb);
        bf.addColorStop(0,rgba(mix(bulbLed,WHITE,.55*k),1)); bf.addColorStop(1,rgba(mix(bulbLed,BLACK,.45*(1-k)),1));
        x.fillStyle=bf; x.beginPath(); x.arc(0,by,bulb,0,TAU); x.fill();
        x.restore(); x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.tintGain);
      drawScreen(x,o,screenRect(R,P,m),led,{top:P.visorTop,bottom:P.visorBottom,glow:P.visorGlow,eyeGlow:P.eyeGlow,travelX:P.travelX,travelY:P.travelY});
    },
  },

  ghost: {
    name:'Wisp', kind:'Ghost', blurb:'A dome over a rippling hem. It floats, and its hem never stops moving.', fit:1.0,
    P:{hw:.96, hh:1.0, degTop:2.3, degBottom:5, hem:.17, scallops:3, flutter:2.2, float:.045, cy:.02,
       eyeW:.24, eyeH:.32, eyeSp:.33, eyeP:.04, alpha:.95, gain:.85, blush:.18,
       top:'#FFFFFF', bottom:'#D3DBF0', ink:'#1B2033'},
    params:[
      ['Body', [['hw','half width',.7,1.2,.01], ['hh','half height',.7,1.2,.01], ['degTop','dome degree',2,4,.05], ['degBottom','skirt degree',2.5,8,.1]]],
      ['Hem', [['hem','depth',0,.35,.01], ['scallops','scallops',2,5,1], ['flutter','flutter speed',0,6,.1], ['float','float',0,.12,.005]]],
      ['Look', [['alpha','opacity',.7,1,.01], ['gain','state wash',0,1,.01], ['blush','blush',0,.5,.01], ['eyeH','eye height',.2,.45,.01]]],
    ],
    colors:[['top','body top'],['bottom','body bottom'],['ink','eyes']],
    emotes:{
      boo:    {label:'boo!', eye:'wide', d:1500, run(b){
                b.anim('sy',[[1.22,200,E.back],[1.22,700,E.lin],[1,400,E.inOut]]); b.anim('sx',[[.9,200,E.back],[.9,700,E.lin],[1,400,E.inOut]]);
                b.anim('oy',[[-.18,200,E.out],[-.18,700,E.lin],[0,400,E.inOut]]);
                b.emitAt('txt',1,{x:.7,y:-.95,vx:.1,vy:-.2,life:1.2,ch:'boo!',sz:.2}) }},
      vanish: {label:'vanish', eye:'closed', d:2200},
    },
    bob(t){ return Math.sin(t*1.7)*this.P.float },
    shape(R,m,t){
      const P=this.P, hw=R*P.hw, hh=R*P.hh, pts=[];
      for(let i=0;i<=SEGS;i++){
        const a=i/SEGS*TAU, ca=Math.cos(a), sa=Math.sin(a), e=2/(sa>0?P.degBottom:P.degTop);
        const px=hw*Math.sign(ca)*Math.pow(Math.abs(ca),e);
        let py=hh*Math.sign(sa)*Math.pow(Math.abs(sa),e);
        // The hem: scallops cut upward into the skirt, travelling sideways.
        if(sa>0) py-=R*P.hem*(.5-.5*Math.cos(px/hw*Math.PI*P.scallops+t*P.flutter))*smooth(.45,.95,sa);
        pts.push([px,py]);
      }
      return geo(morphPts(pts,m,R),hw,hh);
    },
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry}=g, hs=hardware(R,m);
      // vanish: fades almost to nothing and back
      const vn=emo(o,'vanish'); if(vn) x.globalAlpha*=1-.92*env(vn.p,.3,.7);
      const both=emo(o,'boo','surprised'), upB=both?env(both.p,.12,.7):0;
      corona(x,o);
      if(hs>.01){
        const tr=trimOf(o,P.top,P.bottom), arm=rgba(mix(tr[0],tr[1],.6),1);
        for(const sd of[-1,1]){
          const up=Math.max(sd>0?lift(o):0,upB);
          x.save(); x.translate(sd*(rx+R*.02+R*.06*up), ry*.12-R*.34*up);
          x.rotate(sd*.5+(sd>0?wag(o,.5):0)); x.scale(hs,hs);
          x.fillStyle=arm; x.beginPath(); x.ellipse(0,0,R*.20,R*.13,0,0,TAU); x.fill();
          x.restore();
        }
      }
      x.save(); if(!o.bc) x.globalAlpha*=P.alpha;
      fillBody(x,o,P.top,P.bottom,P.gain);
      x.restore();
      cheeks(x,o,ry*.16,P.blush);
      bodyEyes(x,o,{cy:-ry*.10+ry*.2*m, tx:rx*.92, ty:ry*.8, ink:P.ink});
    },
  },

  cat: {
    name:'Miso', kind:'Cat', blurb:'Ears that flick to wave, and go flat when something is wrong.', fit:.86,
    P:{hw:1.04, hh:.86, deg:2.8, cy:.12, ...EYES, eyeH:.30,
       earH:.48, earW:.27, earX:.60, gain:.45, blush:.15,
       top:'#FFD3A0', bottom:'#F29C4E', inner:'#FFB3C1', ink:'#2A1B12'},
    params:[
      ['Head', [['hw','half width',.8,1.2,.01], ['hh','half height',.7,1.05,.01], ['deg','degree',2,5,.05], ['cy','centre y',0,.25,.01]]],
      ['Ears', [['earH','height',.2,.7,.01], ['earW','half width',.15,.4,.01], ['earX','spread',.35,.8,.01]]],
      ['Look', [['gain','state wash',0,1,.01], ['blush','blush',0,.5,.01], ['eyeH','eye height',.2,.45,.01]]],
    ],
    colors:[['top','fur top'],['bottom','fur bottom'],['inner','inner ear'],['ink','eyes']],
    emotes:{
      purr: {label:'purr', eye:'closed', d:2200, run(b,d){
              const k=[]; for(let i=0;i<40;i++) k.push([i%2?.012:-.012,40,E.lin]); k.push([0,60,E.out]); b.anim('ox',k);
              b.anim('blush',[[.7,300,E.out],[.7,d-800,E.lin],[0,400,E.inOut]]);
              b.emitAt('txt',2,{x:.6,y:-.55,vx:.25,vy:-.2,life:1.1,ch:'prr',spread:.3}) }},
      hiss: {label:'hiss', eye:'line', d:1500, run(b){
              b.anim('sx',[[1.14,120,E.out],[1.14,800,E.lin],[1,400,E.inOut]]); b.anim('sy',[[.9,120,E.out],[.9,800,E.lin],[1,400,E.inOut]]);
              b.anim('ox',[[.03,40,E.lin],[-.03,40,E.lin],[.02,40,E.lin],[0,60,E.out]]);
              b.emitAt('txt',1,{x:.7,y:-.7,vx:.3,vy:-.1,life:.9,ch:'hss'}) }},
    },
    shape:disc,
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g, hs=hardware(R,m);
      const tr=trimOf(o,P.top,P.bottom), fur=rgba(mix(tr[0],tr[1],.55),1);
      const flat=eased(o.mem,'flat',LOW[o.state]||emo(o,'annoyed','sad','hiss')?1:0,.25);
      const perk=emo(o,'surprised','confused'), earK=1+.28*(perk?env(perk.p,.1,.7):0);
      corona(x,o);
      // Ears carry the silhouette, so they survive at every size and only fold into the mailbox.
      for(const sd of[-1,1]){
        x.save(); x.translate(sd*rx*P.earX,-ry*.74);
        x.rotate(sd*flat*.75+(sd>0?wag(o,.35):0)+(o.yaw||0)*.12); x.scale(1-m,(1-m)*earK);
        tri(x,-R*P.earW,R*.2, R*P.earW,R*.2, sd*R*.10,-R*P.earH, R*.07, fur);
        tri(x,-R*P.earW*.5,R*.16, R*P.earW*.5,R*.16, sd*R*.08,-R*P.earH*.58, R*.03, o.bc?rgba(mix(o.bc,[255,150,170],.5),1):P.inner);
        x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.gain);
      const yo=Math.sin(o.yaw||0)*rx*.5, fy=-ry*.02+ry*.14*m;
      // tabby stripes on the forehead
      x.save(); x.clip(path); x.globalAlpha*=(1-m);
      x.fillStyle=o.bc?'rgba(0,0,0,.09)':'rgba(170,84,20,.34)';
      for(const k of[-1,0,1]){ const h=R*(k?.22:.30); rr(x,k*R*.17+yo-R*.04,-ry-R*.05,R*.08,h+R*.05,R*.04); x.fill() }
      x.restore();
      cheeks(x,o,ry*.24,P.blush,.6);
      bodyEyes(x,o,{cy:fy, tx:rx, ty:ry, ink:P.ink});
      // nose, mouth and whiskers ride with the gaze
      const nx=Math.sin(o.yaw||0)*rx*.62, ny=fy+R*.21-Math.sin(o.pitch||0)*ry*.3, a=(1-m);
      if(a>.02){
        x.save(); x.globalAlpha*=a; x.clip(path);
        tri(x,nx-R*.055,ny-R*.03, nx+R*.055,ny-R*.03, nx,ny+R*.04, R*.025, '#F07A8C');
        if(R>12){
          x.strokeStyle=P.ink; x.globalAlpha*=.7; x.lineWidth=R*.035; x.lineCap='round';
          x.beginPath(); x.arc(nx-R*.07,ny+R*.07,R*.07,0,Math.PI*.9); x.stroke();
          x.beginPath(); x.arc(nx+R*.07,ny+R*.07,R*.07,Math.PI*.1,Math.PI); x.stroke();
        }
        x.restore();
      }
      if(hs>.01){
        x.save(); x.globalAlpha*=hs*.34; x.strokeStyle=P.ink; x.lineWidth=Math.max(.6,R*.022); x.lineCap='round';
        for(const sd of[-1,1]) for(const k of[-1,1]){
          x.beginPath(); x.moveTo(nx+sd*rx*.58,ny+k*R*.05); x.lineTo(nx+sd*(rx*.58+R*.46),ny+k*R*.15); x.stroke();
        }
        x.restore();
      }
    },
  },

  kai: {
    name:'Kai', kind:'Guy', blurb:'A guy in a big wig and round glasses. The wig slips when something goes wrong.', fit:.84,
    P:{hw:.92, hh:.98, deg:2.4, cy:.14, ...EYES, eyeW:.19, eyeH:.23, eyeSp:.37, eyeP:.04, blush:.16, gain:.4,
       wigW:1.16, wigH:1.08, wigY:.22, curl:.6, curls:13, fringe:.30, side:.22, slip:.22,
       lens:.21, frame:.04, smile:.5,
       top:'#F3CDA6', bottom:'#D29C74', hair:'#2A1C15', frameColor:'#17171B', ink:'#1E1410'},
    params:[
      ['Head', [['hw','half width',.8,1.1,.01], ['hh','half height',.85,1.15,.01], ['deg','degree',2,4,.05], ['cy','centre y',0,.3,.01]]],
      ['Wig', [['wigW','width',.95,1.4,.01], ['wigH','height',.85,1.35,.01], ['curl','curl',0,1,.01], ['curls','curls',6,22,1],
               ['fringe','fringe',.1,.55,.01], ['side','side length',-.1,.5,.01], ['slip','slips by',0,.5,.01]]],
      ['Face', [['lens','lens size',.14,.3,.005], ['frame','frame',.015,.08,.005], ['smile','smile',0,1,.01], ['eyeH','eye height',.15,.35,.01], ['blush','blush',0,.5,.01]]],
    ],
    colors:[['top','skin light'],['bottom','skin shade'],['hair','wig'],['frameColor','glasses'],['ink','eyes']],
    emotes:{
      glasses: {label:'fix glasses', eye:'pill', d:1500, run(b){ b.anim('pitch',[[.12,250,E.out],[0,500,E.inOut]]) }},
      wigflip: {label:'wig flip', eye:'dot', d:2100, run(b){ b.anim('es',[[1.25,200,E.out],[1.25,1100,E.lin],[1,300,E.out]]); b.emitAt('bang',1,{x:.75,y:-.6,vx:.05,vy:-.2,life:.9}) }},
    },
    shape:disc,
    /** The wig's outline: a lobed ellipse above the head, curls along its rim. */
    wigPath(R,ry,t,o){
      const P=this.P, cx=0, cy=-ry*P.wigY, ax=R*P.wigW, ay=R*P.wigH*.82, n=Math.round(P.curls);
      const sway=wag(o,.5)+Math.sin(t*1.3)*.04;
      const p=new Path2D();
      for(let i=0;i<=SEGS;i++){
        const a=i/SEGS*TAU;
        const lobe=1+P.curl*.075*Math.cos(n*a+sway*3);
        p[i?'lineTo':'moveTo'](cx+Math.cos(a)*ax*lobe, cy+Math.sin(a)*ay*lobe);
      }
      p.closePath();
      return p;
    },
    /** Where each lens sits: the same projection as the eyes, so the glasses turn with the gaze. */
    lensAt(sd,o,face){
      const P=this.P, yaw=sd*P.eyeSp+(o.yaw||0), pitch=P.eyeP+(o.pitch||0), cp=Math.cos(pitch);
      return {x:Math.sin(yaw)*cp*face.tx, y:face.cy-Math.sin(pitch)*face.ty, f:Math.max(.2,Math.cos(yaw)), seen:Math.cos(yaw)*cp>.04};
    },
    paint(x,o){
      const P=this.P, {R,m,g,t}=o, {rx,ry,path}=g, hs=hardware(R,m);
      const skin=trimOf(o,P.top,P.bottom), hair=hexRgb(P.hair), keep=1-m;
      const fy=ry*.06+ry*.08*m;
      // The wig slips sideways and tilts when something goes wrong, or on a slap.
      const askew=eased(o.mem,'askew',LOW[o.state]||o.state==='dizzy'?1:0,.08)*P.slip;
      const drift=-Math.sin(o.yaw||0)*R*.06;
      corona(x,o);
      const wig=this.wigPath(R,ry,t,o);
      const wigFill=()=>{
        const wg=x.createLinearGradient(0,-ry*1.2,0,ry*.4);
        wg.addColorStop(0,rgba(mix(hair,WHITE,.16),1)); wg.addColorStop(1,rgba(mix(hair,BLACK,.25),1));
        return wg;
      };
      // wig flip: the wig jumps off, spins, and lands back with a bounce.
      const wf=emo(o,'wigflip');
      const lift_=wf?(wf.p<.3?E.out(wf.p/.3):wf.p<.62?1:1-E.back(clamp((wf.p-.62)/.3,0,1))):0;
      const spin_=wf?E.inOut(clamp((wf.p-.1)/.55,0,1))*TAU:0;
      const placeWig=()=>{ x.translate(drift+askew*R*.35,-askew*R*.06-lift_*R*.75); x.rotate(askew*.55+Math.sin(spin_)*.5); x.scale(keep,keep) };
      // Back of the wig, behind the head, down to the side length. A scene can
      // take the wig off (mem.wigOff) and fly it around as a prop.
      if(keep>.01 && !o.mem.wigOff){
        x.save(); placeWig();
        x.beginPath(); x.rect(-R*3,-R*3,R*6,R*3+ry*P.side); x.clip();
        x.fillStyle=wigFill(); x.fill(wig);
        x.restore();
      }
      // Ears, at eye height.
      if(hs>.01) for(const sd of[-1,1]){
        x.save(); x.globalAlpha*=clamp(hs*1.6,0,1);
        x.fillStyle=rgba(mix(skin[0],skin[1],.6),1);
        x.beginPath(); x.ellipse(sd*rx*.97+drift*.3,fy+R*.04,R*.12,R*.16,0,0,TAU); x.fill();
        x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.gain);
      cheeks(x,o,fy+ry*.26,P.blush,.58);
      const face={cy:fy, tx:rx*.92, ty:ry, ink:P.ink};
      bodyEyes(x,o,face);
      // Nose and smile ride with the gaze.
      if(keep>.02 && R>8){
        const nx=Math.sin(o.yaw||0)*rx*.6, ny=fy+R*.2-Math.sin(o.pitch||0)*ry*.3;
        x.save(); x.clip(path); x.globalAlpha*=keep;
        x.strokeStyle=rgba(mix(skin[1],BLACK,.25),.8); x.lineWidth=Math.max(.6,R*.03); x.lineCap='round';
        x.beginPath(); x.arc(nx,ny,R*.045,Math.PI*.15,Math.PI*.85); x.stroke();
        const kind=mouthFor(o);
        if(kind==='smile'){
          const w=R*.13, bend=R*.09*P.smile;
          x.strokeStyle=P.ink; x.lineWidth=Math.max(.7,R*.035);
          x.beginPath(); x.moveTo(nx-w,ny+R*.15); x.quadraticCurveTo(nx,ny+R*.15+bend*2,nx+w,ny+R*.15); x.stroke();
        } else drawMouth(x,nx,ny+R*.15,R*.13,R,kind,P.ink,o.em?o.em.p:0);
        x.restore();
      }
      // Round glasses over the eyes: lenses, bridge, arms to the ears.
      if(keep>.02 && R>6){
        const fc=hexRgb(P.frameColor), lr=R*P.lens, lw=Math.max(.7,R*P.frame);
        // fix glasses: pushed up the nose, then a glint runs across the lenses.
        const fg=emo(o,'glasses'), push=fg?-R*.1*env(fg.p,.2,.45):0, glint=fg?smooth(.45,.85,fg.p):-1;
        const L=this.lensAt(-1,o,face), Rt=this.lensAt(1,o,face);
        L.y+=push; Rt.y+=push;
        x.save(); x.globalAlpha*=keep; x.lineWidth=lw; x.strokeStyle=rgba(fc,1); x.lineCap='round';
        for(const [sd,q] of [[-1,L],[1,Rt]]){
          if(!q.seen) continue;
          x.save(); x.translate(q.x,q.y); x.scale(q.f,1);
          x.fillStyle='rgba(200,225,255,.14)'; x.beginPath(); x.arc(0,0,lr,0,TAU); x.fill();
          if(R>14){
            x.strokeStyle='rgba(255,255,255,.55)'; x.lineWidth=Math.max(.6,lw*.6);
            x.beginPath(); x.arc(0,0,lr*.68,-Math.PI*.42,-Math.PI*.12); x.stroke();
            x.strokeStyle=rgba(fc,1); x.lineWidth=lw;
          }
          x.beginPath(); x.arc(0,0,lr,0,TAU); x.stroke();
          if(glint>0 && glint<1){
            x.save(); x.beginPath(); x.arc(0,0,lr*.92,0,TAU); x.clip();
            const gx=lerp(-lr*1.6,lr*1.6,glint);
            x.strokeStyle='rgba(255,255,255,.85)'; x.lineWidth=lr*.35;
            x.beginPath(); x.moveTo(gx-lr,lr); x.lineTo(gx+lr,-lr); x.stroke(); x.restore();
          }
          x.restore();
          // the arm, from the lens's outer edge back towards the ear
          const ox=q.x+sd*lr*q.f, ex=sd*rx*.96;
          if(sd*(ex-ox)>0){ x.beginPath(); x.moveTo(ox,q.y-lr*.15); x.lineTo(ex,q.y-lr*.35); x.stroke() }
        }
        if(L.seen&&Rt.seen){
          const a=L.x+lr*L.f, b=Rt.x-lr*Rt.f, my=(L.y+Rt.y)/2;
          x.beginPath(); x.moveTo(a,L.y-lr*.15); x.quadraticCurveTo((a+b)/2,my-lr*.55,b,Rt.y-lr*.15); x.stroke();
        }
        x.restore();
      }
      // Front of the wig: everything above the fringe line, scalloped, with
      // sideburns that come down past the temples.
      if(keep>.01 && !o.mem.wigOff){
        x.save(); placeWig();
        const fl=new Path2D(), n=Math.round(P.curls*.7), top=-R*3;
        fl.moveTo(-R*3,top); fl.lineTo(R*3,top); fl.lineTo(R*3,ry*P.side);
        for(let i=0;i<=48;i++){
          const u=1-i/48*2, xx=u*rx*1.3, au=Math.abs(u);
          const base=-ry*P.fringe*(1-smooth(.62,.9,au))+(ry*P.side)*smooth(.78,1,au);
          const sc=P.curl*R*.085*Math.abs(Math.sin(u*n*Math.PI/2+.5));
          fl.lineTo(xx,base+sc);
        }
        fl.lineTo(-R*3,ry*P.side); fl.closePath();
        x.clip(fl);
        x.fillStyle=wigFill(); x.fill(wig);
        if(R>12){
          // sheen
          x.strokeStyle=`rgba(255,255,255,${.09*keep})`; x.lineWidth=R*.12; x.lineCap='round';
          x.beginPath(); x.ellipse(0,-ry*P.wigY,R*P.wigW*.62,R*P.wigH*.6,0,-Math.PI*.78,-Math.PI*.45); x.stroke();
        }
        x.restore();
      }
    },
  },

  orc: {
    name:'Bruk', kind:'Orc', blurb:'An orc in a horned helmet. The brow drops when something is wrong, the fists come up when a session finishes, and the helmet comes off for the greeting.', fit:.84,
    P:{hw:1.02, hh:.92, deg:2.6, cy:.14, ...EYES, eyeW:.22, eyeH:.24, eyeSp:.34, eyeP:.02, blush:.12, gain:.45,
       earX:.78, earL:.42, earW:.16, browY:.30, browH:.09, tuskH:.34, tuskW:.11, tuskX:.34, capY:.38, rim:.10, hornL:.45, hornW:.11,
       top:'#8FC06C', bottom:'#5E9E4A', iron:'#5B6470', ironDark:'#2E343D', horn:'#EADFC8', tusk:'#F4EEDD', brow:'#466F38', ink:'#1E1A14'},
    params:[
      ['Head', [['hw','half width',.8,1.2,.01], ['hh','half height',.7,1.05,.01], ['deg','degree',2,5,.05], ['cy','centre y',0,.25,.01]]],
      ['Face', [['browY','brow height',.15,.45,.01], ['browH','brow thickness',.08,.25,.01], ['tuskH','tusk length',.1,.4,.01], ['tuskX','tusk spread',.1,.35,.01], ['eyeH','eye height',.15,.35,.01], ['blush','blush',0,.5,.01]]],
      ['Helmet', [['capY','cap line',.2,.55,.01], ['rim','rim',.04,.18,.01], ['hornL','horn length',.2,.7,.01], ['hornW','horn thickness',.05,.2,.01]]],
      ['Ears', [['earX','spread',.5,1,.01], ['earL','length',.2,.6,.01], ['earW','half width',.08,.25,.01]]],
    ],
    colors:[['top','skin light'],['bottom','skin shade'],['iron','helmet'],['ironDark','helmet shade'],['horn','horns'],['tusk','tusks'],['brow','brow'],['ink','eyes']],
    emotes:{
      flex: {label:'flex', eye:'happy', d:1800, run(b){
              b.anim('sx',[[1.18,160,E.out],[1.18,1100,E.lin],[1,400,E.inOut]]); b.anim('sy',[[.9,160,E.out],[.9,1100,E.lin],[1,400,E.inOut]]);
              b.emitAt('txt',1,{x:.7,y:-.75,vx:.2,vy:-.2,life:.9,ch:'hrr!'}) }},
    },
    shape:disc,
    /** How much Bruk is flexing: the emote's own arc, or held while a session has finished (like Sprout's flower). */
    flexK(o){ const fx=emo(o,'flex'); return Math.max(fx?env(fx.p,.15,.75):0, eased(o.mem,'flexed',o.state==='finished'?1:0,.15)) },
    /** How far the helmet has slipped forward: the flex tips it. */
    helmetTip(o){ return this.flexK(o)*.18 },
    /** Each ear: out to the side and a little up; wags on a wave, droops with the scowl. */
    earTransforms(o,scowl){
      const P=this.P, {R,m,g}=o, {rx,ry}=g, out=[];
      for(const sd of[-1,1]){
        out.push([sd, {x:sd*rx*P.earX, y:-ry*.22, rot:sd*(-.35+scowl*.45)+(sd>0?wag(o,.3):0)+(o.yaw||0)*.1, k:1-m}]);
      }
      return out;
    },
    /** The cap and the two horns, placed on the head; `draw(part)` is called inside the helmet's transform. */
    helmet(x,o,draw){
      const P=this.P, {R,g}=o, {ry,path}=g;
      x.save(); x.translate(-Math.sin(o.yaw||0)*R*.06,0); x.rotate(this.helmetTip(o));
      // horns first: behind the cap's rim
      for(const sd of[-1,1]){
        const x0=sd*R*.60, y0=-ry*.50, x1=sd*R*.98, y1=-ry*(1.0+P.hornL*.8), cxp=sd*R*1.08, cyp=-ry*.92;
        draw('horn', ()=>{ x.beginPath(); x.moveTo(x0,y0+R*P.hornW); x.quadraticCurveTo(cxp,cyp+R*P.hornW*.5,x1,y1); x.quadraticCurveTo(cxp,cyp-R*P.hornW*.9,x0,y0-R*P.hornW); x.closePath() });
      }
      // the cap: the head's own outline above the cap line, and its rim band
      draw('cap', ()=>{ x.save(); x.clip(path); x.beginPath(); x.rect(-R*2,-ry*2,R*4,ry*2-ry*P.capY); x.clip() });
      draw('capEnd', ()=>x.restore());
      draw('rim', ()=>{ x.save(); x.clip(path); x.beginPath(); x.rect(-R*2,-ry*P.capY-R*P.rim,R*4,R*P.rim); x.clip() });
      draw('rimEnd', ()=>x.restore());
      x.restore();
    },
    silhouette(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g, scowl=o.mem.scowl||0;
      x.fill(path);
      for(const [sd,e] of this.earTransforms(o,scowl)){
        x.save(); x.translate(e.x,e.y); x.rotate(e.rot); x.scale(e.k,e.k);
        tri(x,-R*P.earW,R*.16, R*P.earW,R*.16, sd*R*P.earL,-R*.1, R*.05, '#000'); x.restore();
      }
      if(!o.mem.helmetOff && m<.99){
        this.helmet(x,o,(part,go)=>{ if(part==='horn'){ go(); x.fill() } else if(part==='cap'){ go(); x.fill(path) } else if(part==='capEnd'||part==='rimEnd') go(); else if(part==='rim'){ go() } });
      }
    },
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g, keep=1-m;
      const skin=trimOf(o,P.top,P.bottom), shade=rgba(mix(skin[1],BLACK,.18),1);
      const scowl=eased(o.mem,'scowl',LOW[o.state]||emo(o,'annoyed','sad')?1:0,.2);
      const flexK=this.flexK(o);
      corona(x,o);
      // ears, behind the body
      for(const [sd,e] of this.earTransforms(o,scowl)){
        x.save(); x.translate(e.x,e.y); x.rotate(e.rot); x.scale(e.k,e.k);
        tri(x,-R*P.earW,R*.16, R*P.earW,R*.16, sd*R*P.earL,-R*.1, R*.05, rgba(skin[1],1));
        tri(x,-R*P.earW*.45,R*.12, R*P.earW*.45,R*.12, sd*R*P.earL*.6,-R*.06, R*.03, o.bc?rgba(mix(o.bc,BLACK,.3),1):shade);
        x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.gain);
      const yo=Math.sin(o.yaw||0)*rx*.5, fy=-ry*.02+ry*.14*m;
      // the brow ridge: a dark band over the eyes that drops and knits with the scowl
      if(keep>.02){
        x.save(); x.clip(path); x.globalAlpha*=keep;
        x.fillStyle=o.bc?'rgba(0,0,0,.28)':P.brow;
        const by=-ry*P.browY+fy+scowl*R*.08;
        for(const sd of[-1,1]){
          x.save(); x.translate(yo*.6+sd*R*.24,by); x.rotate(sd*scowl*.22);
          rr(x,-R*.23,-R*P.browH/2,R*.46,R*P.browH,R*P.browH*.45); x.fill(); x.restore();
        }
        x.restore();
      }
      bodyEyes(x,o,{cy:fy, tx:rx, ty:ry, ink:P.ink});
      // two tusks, up from the lower lip
      if(keep>.02){
        x.save(); x.globalAlpha*=keep;
        const ty=ry*.86-Math.sin(o.pitch||0)*ry*.2;
        for(const sd of[-1,1]){
          const tx=sd*R*P.tuskX+yo*.7;
          tri(x,tx-R*P.tuskW,ty, tx+R*P.tuskW,ty, tx+sd*R*.02,ty-R*P.tuskH, R*.03, o.bc?rgba(mix(o.bc,WHITE,.7),1):P.tusk);
        }
        x.restore();
      }
      cheeks(x,o,ry*.24,P.blush,.6);
      // fists, up beside the head while flexing
      if(flexK>.01){
        for(const sd of[-1,1]){
          x.save(); x.translate(sd*rx*1.05, ry*.4-flexK*ry*.75); x.rotate(sd*.25); x.globalAlpha*=Math.min(1,flexK*2);
          rr(x,-R*.13,-R*.13,R*.26,R*.26,R*.07); x.fillStyle=rgba(skin[1],1); x.fill();
          x.strokeStyle=shade; x.lineWidth=R*.03; x.lineCap='round';
          x.beginPath(); for(const k of[-1,0,1]){ x.moveTo(k*R*.07,-R*.11); x.lineTo(k*R*.07,-R*.04) } x.stroke();
          x.restore();
        }
      }
      // the helmet: horns, cap, rim; off while the greeting drops it in
      if(!o.mem.helmetOff && keep>.02){
        const iron=hexRgb(P.iron), dark=hexRgb(P.ironDark), hornC=hexRgb(P.horn);
        x.save(); x.globalAlpha*=keep;
        this.helmet(x,o,(part,go)=>{
          if(part==='horn'){ go(); const hg=x.createLinearGradient(0,-ry*1.3,0,-ry*.5); hg.addColorStop(0,rgba(hornC,1)); hg.addColorStop(1,rgba(mix(hornC,BLACK,.3),1)); x.fillStyle=hg; x.fill() }
          else if(part==='cap'){ go(); const cg=x.createLinearGradient(0,-ry,0,-ry*P.capY); cg.addColorStop(0,rgba(mix(iron,WHITE,.18),1)); cg.addColorStop(1,rgba(iron,1)); x.fillStyle=cg; x.fill(path) }
          else if(part==='rim'){ go(); x.fillStyle=rgba(dark,1); x.fill(path) }
          else go();
        });
        x.restore();
      }
    },
  },

  clip: {
    name:'Memo', kind:'Paperclip', blurb:'A coated paperclip with big eyes and bigger eyebrows. It bends its wire to say things.', fit:.9,
    P:{hw:.52, hh:.98, deg:4, cy:.04, eyeW:.12, eyeH:.16, eyeSp:.30, eyeP:.38, sclera:.21, wire:.125, sx:1.45, sy:1.02,
       top:'#FF9A7A', bottom:'#E4553A', white:'#FFFFFF', ink:'#1E1B2E', brow:'#3A2A26'},
    params:[
      ['Wire', [['wire','thickness',.07,.18,.005], ['sx','width',1,1.7,.01], ['sy','height',.8,1.1,.01]]],
      ['Eyes', [['sclera','eye size',.14,.26,.005], ['eyeSp','eye spacing',.22,.4,.01], ['eyeP','eye height',.2,.55,.01], ['eyeW','pupil width',.08,.18,.005], ['eyeH','pupil height',.1,.22,.005]]],
    ],
    colors:[['top','wire light'],['bottom','wire shade'],['white','eye whites'],['ink','pupils'],['brow','eyebrows']],
    emotes:{
      tap:     {label:'tap the screen', eye:'wide', d:1300, run(b){
                 b.anim('tilt',[[.2,90,E.out],[0,110,E.out],[.2,90,E.out],[0,160,E.back]]);
                 b.emitAt('txt',2,{x:.6,y:-.55,vx:.25,vy:-.2,life:.9,ch:'tap',spread:.3}) }},
      reshape: {label:'bend into a ?', eye:'dot', d:2200},
    },
    shape:disc,
    /** The wire's centre line in units of R: the gem clip, a question mark, a heart — same point count, so one bends into another. */
    lines(){
      if(this._lines) return this._lines;
      const N=180, sample=(segs,shiftY=0)=>{
        const pts=[];   // dense polyline first, then resampled evenly by length
        for(const sg of segs){
          if(sg[0]==='L'){ const [,x0,y0,x1,y1]=sg; for(let i=0;i<=20;i++) pts.push([lerp(x0,x1,i/20),lerp(y0,y1,i/20)+shiftY]) }
          else { const [,cx,cy,r,a0,a1]=sg; for(let i=0;i<=40;i++){ const a=lerp(a0,a1,i/40); pts.push([cx+Math.cos(a)*r, cy+Math.sin(a)*r+shiftY]) } }
        }
        const len=[0]; for(let i=1;i<pts.length;i++) len.push(len[i-1]+Math.hypot(pts[i][0]-pts[i-1][0],pts[i][1]-pts[i-1][1]));
        const out=[], L=len[len.length-1]; let j=0;
        for(let i=0;i<N;i++){ const d=i/(N-1)*L; while(j<len.length-2 && len[j+1]<d) j++; const k=(d-len[j])/Math.max(1e-6,len[j+1]-len[j]); out.push([lerp(pts[j][0],pts[j+1][0],k),lerp(pts[j][1],pts[j+1][1],k)]) }
        return out;
      };
      const clip=sample([['L',-.12,-.25,-.12,.45],['A',.025,.45,.145,Math.PI,0],['L',.17,.45,.17,-.62],['A',-.07,-.62,.24,0,-Math.PI],
                         ['L',-.31,-.62,-.31,.72],['A',0,.72,.31,Math.PI,0],['L',.31,.72,.31,-.4]],-.085);
      const q=sample([['A',0,-.42,.34,Math.PI,Math.PI*2.25],['L',.24,-.18,.02,.12],['L',.02,.12,.02,.5],['A',.02,.62,.11,-Math.PI/2,Math.PI*1.5]],-.05);
      const heart=sample([['L',0,-.3,0,-.3]].concat(Array.from({length:60},(_,i)=>{
        const t0=i/60*TAU, t1=(i+1)/60*TAU, f=t=>[.032*16*Math.pow(Math.sin(t),3), -.032*(13*Math.cos(t)-5*Math.cos(2*t)-2*Math.cos(3*t)-Math.cos(4*t))];
        const a=f(t0), b=f(t1); return ['L',a[0],a[1],b[0],b[1]];
      })),.05);
      const line=sample([['L',0,-.95,0,.95]],-.02);   // a straight wire, before it bends into a clip
      return this._lines={clip,q,heart,line};
    },
    /** The wire's points this frame, in pixels: the clip, bent towards a shape for an emote, bending as it waves. */
    wirePts(o){
      const P=this.P, {R,t,mem}=o, L=this.lines();
      let want=null;
      if(emo(o,'love')) want='heart'; else if(emo(o,'reshape')) want='q'; else if(mem.pose) want=mem.pose;
      if(want) mem.poseName=want;
      const k=eased(mem,'poseK',want?1:0,.1), to=L[mem.poseName||'q'];
      const wv=wag(o,.7)+Math.sin(t*1.3)*.03;
      return L.clip.map(([x,y],i)=>{
        let px=lerp(x,to[i][0],k), py=lerp(y,to[i][1],k);
        if(py<0) px+=wv*(-py)*.6;   // the top bends; the foot stays put
        return [px*R*P.sx, py*R*P.sy];
      });
    },
    strokeWire(x,pts,w){ x.lineWidth=w; x.lineCap='round'; x.lineJoin='round'; x.beginPath(); pts.forEach(([px,py],i)=>i?x.lineTo(px,py):x.moveTo(px,py)); x.stroke() },
    eyesAt(o,face){
      const P=this.P, out=[];
      for(const sd of[-1,1]){
        const yaw=sd*P.eyeSp+(o.yaw||0), pitch=P.eyeP+(o.pitch||0), cp=Math.cos(pitch);
        if(Math.cos(yaw)*cp<=.04) continue;
        out.push({sd, x:Math.sin(yaw)*cp*face.tx, y:face.cy-Math.sin(pitch)*face.ty, f:Math.max(.18,Math.cos(yaw))});
      }
      return out;
    },
    /** Eyebrows carry most of Memo's expression: up, furrowed, sad, quizzical, happy. */
    browPose(o){
      if(emo(o,'surprised','reshape','tap')) return [.11,-.05,.11,-.05];
      if(emo(o,'annoyed') || o.state==='error') return [-.03,.45,-.03,.45];
      if(emo(o,'sad') || o.state==='ratelimit') return [.03,-.42,.03,-.42];
      if(emo(o,'confused') || o.state==='question' || o.state==='thinking') return [.13,-.15,-.02,.22];
      if(emo(o,'happy','laugh','love','proud','dance','wink')) return [.06,-.12,.06,-.12];
      return [0,.06,0,.06];
    },
    silhouette(x,o){
      const P=this.P, pts=this.wirePts(o), R=o.R;
      x.fillStyle='#000'; x.strokeStyle='#000';
      x.beginPath(); pts.forEach(([px,py],i)=>i?x.lineTo(px,py):x.moveTo(px,py)); x.closePath(); x.fill();
      this.strokeWire(x,pts,R*P.wire);
      for(const e of this.eyesAt(o,{cy:0,tx:R*.7,ty:R*.9})){ x.beginPath(); x.ellipse(e.x,e.y,R*P.sclera*e.f,R*P.sclera*1.15,0,0,TAU); x.fill() }
    },
    paint(x,o){
      const P=this.P, {R,m,g,mem}=o, pts=this.wirePts(o), keep=1-smooth(.15,.55,m);
      const top=o.bc?mix(o.bc,WHITE,.3):hexRgb(P.top), bot=o.bc?mix(o.bc,BLACK,.18):hexRgb(P.bottom);
      corona(x,o);
      // the mailbox: the wire gives way to a filled body
      if(m>.01){ x.save(); x.globalAlpha*=smooth(.25,.65,m); fillBody(x,o,rgba(top,1),rgba(bot,1),0); x.restore() }
      if(keep>.01){
        x.save(); x.globalAlpha*=keep;
        const w=R*P.wire;
        x.strokeStyle=rgba(mix(bot,BLACK,.35),1); this.strokeWire(x,pts,w+Math.max(1,R*.025));   // edge
        const gr=x.createLinearGradient(-R,-R,R,R); gr.addColorStop(0,rgba(top,1)); gr.addColorStop(1,rgba(bot,1));
        x.strokeStyle=gr; this.strokeWire(x,pts,w);
        x.translate(-w*.18,-w*.18); x.strokeStyle='rgba(255,255,255,.45)'; this.strokeWire(x,pts,w*.28);   // the coating's shine
        x.restore();
      }
      // big eyes in front of the wire, eyebrows above them
      const face={cy:lerp(0,g.ry*.14,m), tx:R*.7, ty:R*.9, ink:P.ink};
      const E2=this.eyesAt(o,face), sr=R*P.sclera;
      for(const e of E2){
        x.save(); x.translate(e.x,e.y); x.scale(e.f,1);
        const sg=x.createLinearGradient(0,-sr,0,sr); sg.addColorStop(0,P.white); sg.addColorStop(1,rgba(mix(hexRgb(P.white),hexRgb('#C9CEDA'),.6),1));
        x.fillStyle=sg; x.beginPath(); x.ellipse(0,0,sr,sr*1.15,0,0,TAU); x.fill();
        x.strokeStyle=rgba(hexRgb(P.ink),.85); x.lineWidth=Math.max(.8,R*.025); x.stroke();
        x.restore();
      }
      if((o.blush||0)>.05) for(const e of E2){ x.fillStyle=`rgba(255,120,150,${.5*o.blush})`; x.beginPath(); x.ellipse(e.x,e.y+sr*1.35,sr*.55,sr*.22,0,0,TAU); x.fill() }
      o.eyes(x,face);
      if(keep>.02 && R>7){
        const pose=this.browPose(o);
        for(const e of E2){
          const i=e.sd<0?0:2, lift=eased(mem,'bl'+i,pose[i],.18), tilt=eased(mem,'bt'+i,pose[i+1],.18);
          x.save(); x.globalAlpha*=keep; x.translate(e.x,e.y-sr*1.35-lift*R); x.rotate(-e.sd*tilt); x.scale(e.f,1);
          x.strokeStyle=P.brow; x.lineWidth=R*.09; x.lineCap='round';
          x.beginPath(); x.moveTo(-sr*.95,sr*.12); x.quadraticCurveTo(0,-sr*.36,sr*.95,sr*.12); x.stroke();
          x.restore();
        }
      }
    },
  },

  sol: {
    name:'Sol', kind:'Sun', blurb:'Luna’s counterpart. The rays turn faster while a session is working.', fit:1.0,
    P:{hw:.80, hh:.80, deg:2.0, cy:0, eyeW:.22, eyeH:.25, eyeSp:.36, eyeP:.02,
       rays:10, rayIn:.72, rayLong:1.32, rayShort:1.15, rayW:.15, spin:.25, gain:.5, blush:.25,
       top:'#FFF1B8', bottom:'#FFBE3B', rayTop:'#FFD45E', rayBottom:'#FFA51F', ink:'#4A2A08'},
    params:[
      ['Disc', [['hw','half width',.6,1,.01], ['hh','half height',.6,1,.01], ['deg','degree',1.8,3,.05]]],
      ['Rays', [['rays','count',6,16,1], ['rayLong','long reach',1,1.45,.01], ['rayShort','short reach',.9,1.4,.01], ['rayW','half width',.06,.25,.01], ['spin','idle spin',0,1,.01]]],
      ['Look', [['gain','state wash',0,1,.01], ['blush','blush',0,.5,.01]]],
    ],
    colors:[['top','disc top'],['bottom','disc bottom'],['rayTop','ray light'],['rayBottom','ray dark'],['ink','eyes']],
    emotes:{
      shine:  {label:'shine', eye:'star', d:1800, run(b){ b.emitRing('spark',10,{r:1.4,speed:.35,life:1}) }},
      sunset: {label:'sunset', eye:'closed', d:2800, run(b){ b.anim('oy',[[.55,900,E.inOut],[.55,700,E.lin],[0,900,E.back]]) }},
    },
    shape:disc,
    paint(x,o){
      const P=this.P, {R,m,g,t}=o, {rx,ry,path}=g, mem=o.mem;
      // The rays turn at a speed set by the state, so the angle is integrated.
      const dt=mem.t==null?0:clamp(t-mem.t,0,.1); mem.t=t;
      const joy=emo(o,'happy','laugh','proud','shine','dance','love'), set=emo(o,'sunset'), mad=emo(o,'annoyed');
      mem.rot=(mem.rot||0)+dt*(P.spin+1.1*clamp(o.tint/.7,0,1)+(joy?5*env(joy.p):0));
      const dusk=set?env(set.p,.3,.7):0;
      const tr=trimOf(o,P.rayTop,P.rayBottom), ray=rgba(mix(mix(tr[0],tr[1],.5),hexRgb('#FF6A3D'),dusk*.7),1);
      const n=Math.max(3,P.rays|0);
      const ext=wag(o,.07)+lift(o)*.06+(emo(o,'shine')?.3*env(o.em.p):0)-.35*dusk+(mad?.08*Math.sin(t*40)*env(mad.p):0);
      corona(x,o);
      for(let i=0;i<n;i++){
        const reach=(i%2?P.rayShort:P.rayLong)+ext, r0=R*P.rayIn, r1=lerp(r0,R*reach,1-m);
        x.save(); x.rotate(mem.rot+i/n*TAU);
        tri(x,-R*P.rayW,r0, R*P.rayW,r0, 0,r1, R*.05, ray);
        x.restore();
      }
      const warm=hexRgb('#FF7A3D');
      fillBody(x,o,dusk?rgba(mix(hexRgb(P.top),warm,dusk*.6),1):P.top,dusk?rgba(mix(hexRgb(P.bottom),warm,dusk*.8),1):P.bottom,P.gain);
      cheeks(x,o,ry*.26,P.blush,.58);
      bodyEyes(x,o,{cy:-ry*.04+ry*.18*m, tx:rx, ty:ry, ink:P.ink});
      if(R>9 && m<.6){
        x.save(); x.clip(path); x.globalAlpha*=(1-m/.6)*.85;
        const mx=Math.sin(o.yaw||0)*rx*.6;
        drawMouth(x,mx,ry*.3,R*.12,R,mouthFor(o),P.ink,o.em?o.em.p:0);
        x.restore();
      }
    },
  },

  owl: {
    name:'Hoot', kind:'Owl', blurb:'Big eyes in pale discs. A wing lifts to wave.', fit:.98,
    P:{hw:.98, hh:.98, deg:2.6, cy:.08, eyeW:.27, eyeH:.32, eyeSp:.40, eyeP:.10,
       tuftH:.36, tuftX:.52, disc:.43, gain:.4,
       top:'#C99A6B', bottom:'#7E5636', discColor:'#F6E8CF', beak:'#F2A33A', ink:'#2A1A10'},
    params:[
      ['Body', [['hw','half width',.8,1.15,.01], ['hh','half height',.8,1.15,.01], ['deg','degree',2,4,.05], ['cy','centre y',0,.2,.01]]],
      ['Face', [['disc','disc radius',.3,.55,.01], ['eyeW','eye width',.18,.36,.01], ['eyeH','eye height',.2,.45,.01], ['eyeSp','eye spacing',.3,.5,.01]]],
      ['Tufts', [['tuftH','height',.15,.55,.01], ['tuftX','spread',.3,.7,.01], ['gain','state wash',0,1,.01]]],
    ],
    colors:[['top','feathers top'],['bottom','feathers bottom'],['discColor','face discs'],['beak','beak'],['ink','eyes']],
    emotes:{
      headturn: {label:'head turn', eye:'wide', d:2400, run(b){
                  b.anim('yaw',[[Math.PI,750,E.inOut],[Math.PI,450,E.lin],[TAU,750,E.inOut]],()=>{ b.s.yaw=0; b.tg.yaw=0 }) }},
      ruffle:   {label:'ruffle', eye:'closed', d:1400, run(b){
                  const k=[]; for(let i=0;i<8;i++) k.push([i%2?1.02:1.12,70,E.inOut]); k.push([1,200,E.out]); b.anim('sx',k);
                  b.emitAt('feather',4,{x:0,y:-.3,vx:0,vy:-.25,life:1.4,spread:1.2,grav:.25}); b.wave() }},
    },
    shape:disc,
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g, hs=hardware(R,m);
      const tr=trimOf(o,P.top,P.bottom), dark=rgba(mix(tr[0],tr[1],.85),1);
      const perk=emo(o,'surprised','confused'), tuftK=1+.4*(perk?env(perk.p,.1,.7):0);
      corona(x,o);
      for(const sd of[-1,1]){
        x.save(); x.translate(sd*rx*P.tuftX,-ry*.84); x.rotate((o.yaw||0)*.1); x.scale(1-m,(1-m)*tuftK);
        tri(x,-R*.20,R*.14, R*.20,R*.14, sd*R*.15,-R*P.tuftH, R*.06, dark);
        x.restore();
      }
      if(hs>.01) for(const sd of[-1,1]){
        const up=sd>0?lift(o):0;
        x.save(); x.translate(sd*rx*.9,-ry*.02);
        x.rotate(-sd*(.20+up*.95)+(sd>0?-wag(o,.32):0)); x.scale(hs,hs);
        x.fillStyle=dark; x.beginPath(); x.ellipse(0,R*.36,R*.19,R*.40,0,0,TAU); x.fill();
        x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.gain);
      const pale=o.bc?mix(o.bc,WHITE,.72):hexRgb(P.discColor);
      const fy=-ry*.10+ry*.16*m, tx=rx*.95, ty=ry*.6, a=1-m;
      const ey=fy-Math.sin(P.eyeP+(o.pitch||0))*ty;
      x.save(); x.clip(path);
      // belly — on the front, so it goes round the back with the head turn
      x.globalAlpha=.5*a*clamp(Math.cos(o.yaw||0)*2,0,1); x.fillStyle=rgba(pale,1);
      x.beginPath(); x.ellipse(0,ry*.62,R*.50,R*.40,0,0,TAU); x.fill();
      // The facial discs sit on the head's surface: they travel with the gaze as the eyes do.
      x.globalAlpha=a;
      // Facing away (the head turn) the discs go round the back and out of sight.
      for(const sd of[-1,1]){ const a=sd*P.eyeSp+(o.yaw||0); if(Math.cos(a)<-.15) continue;
        x.save(); x.translate(Math.sin(a)*tx,ey); x.scale(Math.max(.2,Math.cos(a)),1); x.beginPath(); x.arc(0,0,R*P.disc,0,TAU); x.fill(); x.restore() }
      x.globalAlpha=1;
      x.restore();
      bodyEyes(x,o,{cy:fy, tx, ty, ink:P.ink});
      if(a>.02 && Math.cos(o.yaw||0)>0){
        const bx=Math.sin(o.yaw||0)*tx, by=ey+R*.26;
        x.save(); x.clip(path); x.globalAlpha*=a;
        tri(x,bx-R*.07,by-R*.06, bx+R*.07,by-R*.06, bx,by+R*.10, R*.03, P.beak);
        x.restore();
      }
    },
  },

  flame: {
    name:'Ember', kind:'Flame', blurb:'The whole body takes the state colour. The tip never holds still.', fit:.95,
    P:{rb:.90, tip:.50, sigma:.42, sway:.16, flicker:.035, cy:.16, eyeW:.23, eyeH:.27, eyeSp:.34, eyeP:0,
       gain:1, core:.56, outer:'#FF7A2E', inner:'#FFE9A8', ink:'#3A1206'},
    params:[
      ['Shape', [['rb','base radius',.7,1.05,.01], ['tip','tip height',.2,.8,.01], ['sigma','tip width',.25,.7,.01], ['cy','centre y',0,.3,.01]]],
      ['Motion', [['sway','sway',0,.4,.01], ['flicker','flicker',0,.08,.005]]],
      ['Look', [['gain','state colour',0,1,.01], ['core','inner flame',.3,.8,.01]]],
    ],
    colors:[['outer','flame'],['inner','core'],['ink','eyes']],
    emotes:{
      flare:   {label:'flare up', eye:'wide', d:1500, run(b){ b.emitAt('ember',9,{x:0,y:-1.1,vx:0,vy:-.6,life:1,spread:.9}) }},
      sputter: {label:'sputter', eye:'tired', d:2200, run(b){
                 for(const k of['sx','sy']) b.anim(k,[[.7,300,E.inOut],[.74,300,E.inOut],[.68,300,E.inOut],[.72,400,E.lin],[1,500,E.back]]);
                 b.emitAt('smoke',3,{x:0,y:-.9,vx:0,vy:-.35,life:1.4,spread:.4}) }},
      annoyed: {run(b){ b.emitAt('ember',5,{x:0,y:-1,vx:0,vy:-.5,life:.8,spread:.6}) }},
      love:    {run(b){ b.emitAt('ember',3,{x:0,y:-1,vx:0,vy:-.4,life:.9,spread:.5}) }},
    },
    shape(R,m,t,o){
      const P=this.P, pts=[];
      const big=emo(o,'flare','annoyed','proud');
      const flare=(o&&o.wave?.35*o.wave.k*Math.abs(Math.sin(6*o.wave.w)):0)+(big?.9*env(big.p,.15,.75)*(1+.15*Math.sin(t*30)):0);
      const a0=-Math.PI/2+Math.sin(t*2.1)*P.sway+((o&&o.yaw)||0)*.2;
      for(let i=0;i<=SEGS;i++){
        const a=i/SEGS*TAU, d=a-a0, u=Math.abs(Math.atan2(Math.sin(d),Math.cos(d)));
        const tip=P.tip*(1+flare)*Math.exp(-Math.pow(u/P.sigma,2));
        const lick=P.flicker*Math.sin(3*a+t*7.3)*(1-smooth(.3,1.8,u));
        const r=R*P.rb*(1+tip+lick);
        pts.push([Math.cos(a)*r, Math.sin(a)*r]);
      }
      return geo(morphPts(pts,m,R),R*P.rb,R*P.rb);
    },
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g;
      corona(x,o);
      // No separate wash: the flame itself is the state colour. It switches
      // over early in the tint ramp rather than blending all the way, because
      // orange mixed halfway with blue or green is mud.
      const outer=o.bc || mix(hexRgb(P.outer),o.col,smooth(0,.3,o.tint)*P.gain*(1-m));
      const hot=o.bc ? mix(o.bc,WHITE,.6) : mix(outer,hexRgb(P.inner),.78);
      const bg=x.createRadialGradient(0,ry*.38,0,0,ry*.2,R*1.55);
      bg.addColorStop(0,rgba(hot,1)); bg.addColorStop(.55,rgba(outer,1)); bg.addColorStop(1,rgba(mix(outer,BLACK,.22),1));
      x.fillStyle=bg; x.fill(path);
      // inner flame: the same outline again, smaller and lower
      x.save(); x.clip(path); x.globalAlpha*=.6*(1-m);
      x.translate(0,ry*.36); x.scale(P.core,P.core);
      x.fillStyle=rgba(mix(hot,WHITE,.35),1); x.fill(path);
      x.restore();
      cheeks(x,o,ry*.44,0,.5);
      bodyEyes(x,o,{cy:ry*.18+ry*.06*m, tx:rx*.92, ty:ry*.7, ink:P.ink});
    },
  },

  cactus: {
    name:'Sprout', kind:'Cactus', blurb:'Flowers when a task finishes. Its arms droop when things go wrong.', fit:1.05,
    P:{hw:.66, hh:.90, deg:3.2, cy:-.14, eyeW:.22, eyeH:.26, eyeSp:.34, eyeP:0,
       armW:.26, armOut:.26, armLen:.42, potW:.80, potH:.44, gain:.35, blush:.18,
       top:'#9BE08F', bottom:'#3F9C59', potTop:'#DE8A62', potBottom:'#A9552F', flower:'#FF8FB1', ink:'#12301C'},
    params:[
      ['Body', [['hw','half width',.5,.9,.01], ['hh','half height',.7,1.05,.01], ['deg','degree',2.2,5,.05], ['cy','centre y',-.3,.1,.01]]],
      ['Arms', [['armW','thickness',.15,.4,.01], ['armOut','reach',.15,.4,.01], ['armLen','length',.2,.6,.01]]],
      ['Pot', [['potW','half width',.6,1,.01], ['potH','height',.25,.6,.01], ['gain','state wash',0,1,.01]]],
    ],
    colors:[['top','cactus top'],['bottom','cactus bottom'],['potTop','pot top'],['potBottom','pot bottom'],['flower','flower'],['ink','eyes']],
    emotes:{
      bloom: {label:'bloom', eye:'happy', d:2200, run(b){ b.emitAt('petal',6,{x:0,y:-1.15,vx:0,vy:-.15,life:1.7,spread:1.2,grav:.2}) }},
      grow:  {label:'grow', eye:'wide', d:1900, run(b){
               b.anim('sy',[[1.24,400,E.back],[1.24,800,E.lin],[1,500,E.inOut]]); b.anim('sx',[[.92,400,E.back],[.92,800,E.lin],[1,500,E.inOut]]);
               b.anim('oy',[[-.14,400,E.out],[-.14,800,E.lin],[0,500,E.inOut]]) }},
    },
    shape:disc,
    paint(x,o){
      const P=this.P, {R,m,g}=o, {rx,ry,path}=g, a=1-m;
      const tr=trimOf(o,P.top,P.bottom), limb=rgba(mix(tr[0],tr[1],.6),1);
      const droop=eased(o.mem,'droop',LOW[o.state]||emo(o,'sad','yawn')?1:0,.1);
      const bloom=eased(o.mem,'bloom',(o.state==='finished'||(o.blush||0)>.3||emo(o,'bloom','love','proud','grow'))?1:0,.12)*(emo(o,'bloom')?1+.35*env(o.em.p):1);
      corona(x,o);
      if(a>.02){
        x.save(); x.strokeStyle=limb; x.lineWidth=R*P.armW*a; x.lineCap='round'; x.lineJoin='round';
        // left arm low, right arm high — and the right one waves
        for(const [sd,y0,len] of [[-1,R*.14,R*P.armLen*.82],[1,-R*.10,R*P.armLen]]){
          const th=droop*2.5+(sd>0?wag(o,.5):0);
          const ex=sd*(rx+R*P.armOut*a);
          x.beginPath(); x.moveTo(sd*rx*.5,y0); x.lineTo(ex,y0); x.lineTo(ex+Math.sin(th)*sd*len*a,y0-Math.cos(th)*len*a); x.stroke();
        }
        x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.gain);
      x.save(); x.clip(path); x.globalAlpha*=a;
      x.strokeStyle=o.bc?'rgba(0,0,0,.08)':'rgba(10,70,30,.20)'; x.lineWidth=Math.max(.6,R*.03);
      const yo=Math.sin(o.yaw||0)*rx*.4;
      for(const k of[-1,1]){ x.beginPath(); x.ellipse(yo,0,rx*.42,ry*1.05,0,k>0?-Math.PI*.42:Math.PI*.58,k>0?Math.PI*.42:Math.PI*1.42); x.stroke() }
      x.restore();
      cheeks(x,o,ry*.06,P.blush,.6);
      bodyEyes(x,o,{cy:-ry*.14+ry*.3*m, tx:rx*.86, ty:ry*.5, ink:P.ink});
      if(bloom>.02 && a>.02){
        x.save(); x.translate(0,-ry-R*.01); x.scale(bloom*a,bloom*a);
        x.fillStyle=P.flower;
        for(let i=0;i<5;i++){ const an=i/5*TAU-Math.PI/2; x.beginPath(); x.arc(Math.cos(an)*R*.12,Math.sin(an)*R*.12,R*.10,0,TAU); x.fill() }
        x.fillStyle='#FFD75E'; x.beginPath(); x.arc(0,0,R*.075,0,TAU); x.fill();
        x.restore();
      }
      if(a>.02){
        // The pot stands in front, hiding the foot of the cactus.
        const tw=R*P.potW, bw=tw*.74, y0=ry*.58, y1=ry+R*P.potH;
        const pg=x.createLinearGradient(tw,y0,-tw,y1);
        pg.addColorStop(0,P.potTop); pg.addColorStop(1,P.potBottom);
        x.save(); x.globalAlpha*=a; x.translate(0,m*R*.3);
        x.fillStyle=pg; x.strokeStyle=pg; x.lineWidth=R*.08; x.lineJoin='round';
        x.beginPath(); x.moveTo(-tw+R*.06,y0+R*.10); x.lineTo(tw-R*.06,y0+R*.10); x.lineTo(bw,y1-R*.04); x.lineTo(-bw,y1-R*.04); x.closePath(); x.fill(); x.stroke();
        rr(x,-tw*1.08,y0,tw*2.16,R*.17,R*.07); x.fill();
        x.fillStyle='rgba(255,255,255,.16)'; rr(x,-tw*1.08,y0,tw*2.16,R*.06,R*.03); x.fill();
        x.restore();
      }
    },
  },

  terminal: {
    name:'Pixel', kind:'Terminal', blurb:'A Chip variant: a small CRT with a prompt, and squared-off phosphor eyes.', fit:.92,
    P:{hw:1.06, hh:.88, deg:6.5, cy:-.08, eyeW:.24, eyeH:.28, eyeSp:.34, eyeP:0,
       vw:.86, vh:.60, vy:-.05, vr:.14, mvw:.74, mvh:.28, mvy:.26, travelX:.80, travelY:.62,
       scan:.085, ledMix:.12, tintGain:.15, glow:.5,
       top:'#EFE8D8', bottom:'#BFB59E', screenTop:'#06110B', screenBottom:'#0D2217', phosphor:'#7CFFB2'},
    params:[
      ['Case', [['hw','half width',.85,1.2,.01], ['hh','half height',.7,1.05,.01], ['deg','degree',3,10,.1], ['cy','centre y',-.25,.1,.01]]],
      ['Screen', [['vw','half width',.6,1,.01], ['vh','half height',.35,.75,.01], ['vy','centre y',-.25,.2,.01], ['vr','corner',.04,.3,.01], ['scan','scanline pitch',0,.2,.005]]],
      ['Light', [['glow','screen glow',0,1,.01], ['ledMix','phosphor whiteness',0,.6,.01], ['tintGain','case wash',0,1,.01]]],
    ],
    colors:[['top','case top'],['bottom','case bottom'],['screenTop','screen top'],['screenBottom','screen bottom'],['phosphor','idle phosphor']],
    emotes:{
      type:  {label:'type', eye:'pill', d:2200},
      crash: {label:'crash', eye:null, d:2600, run(b){ b.anim('ox',[[.04,50,E.lin],[-.04,50,E.lin],[.02,50,E.lin],[0,60,E.out]]) }},
    },
    shape:disc,
    paint(x,o){
      const P=this.P, {R,m,g,t}=o, {rx,ry}=g, hs=hardware(R,m);
      // Idle is the terminal's own phosphor green; any working state takes over the colour.
      const led=mix(mix(hexRgb(P.phosphor),o.col,clamp(o.tint/.3,0,1)),WHITE,P.ledMix);
      corona(x,o);
      if(hs>.01){
        const tr=trimOf(o,P.top,P.bottom);
        x.save(); x.globalAlpha*=clamp(hs*1.6,0,1);
        x.fillStyle=rgba(tr[1],1); x.fillRect(-R*.18,ry-R*.06,R*.36,R*.20);
        x.fillStyle=rgba(mix(tr[0],tr[1],.6),1); rr(x,-R*.50,ry+R*.10,R*1.0,R*.12,R*.05); x.fill();
        x.restore();
      }
      fillBody(x,o,P.top,P.bottom,P.tintGain);
      // crash: a blue screen and a sad face, then back to the prompt.
      const cr=emo(o,'crash'), blue=cr&&cr.p<.8;
      if(blue){ o={...o, eyes:(ctx,face)=>{ ctx.fillStyle='#FFFFFF'; ctx.font=`700 ${R*.42}px -apple-system,system-ui,sans-serif`; ctx.textAlign='center'; ctx.textBaseline='middle'; ctx.fillText(':(',0,face.cy) }} }
      const ty=emo(o,'type');
      const ink=rgba(led,1);
      drawScreen(x,o,screenRect(R,P,m),blue?WHITE:led,{top:blue?'#1D4ED8':P.screenTop,bottom:blue?'#1E3A8A':P.screenBottom,glow:blue?0:P.glow,glowColor:led,eyeGlow:.3,
        travelX:P.travelX,travelY:P.travelY,scan:P.scan,square:true,
        over:v=>{
          if(R<12 || m>.3) return;
          const x0=v.x+R*.13, y0=v.y+v.h-R*.15, busy=o.tint>.3;
          x.save(); x.globalAlpha*=(1-m/.3)*.9; x.strokeStyle=ink; x.fillStyle=ink; x.lineWidth=R*.04; x.lineCap='square';
          if(blue) { x.restore(); return }
          x.beginPath(); x.moveTo(x0,y0-R*.06); x.lineTo(x0+R*.07,y0); x.lineTo(x0,y0+R*.06); x.stroke();
          // type: buddies appear one by one after the prompt
          const typed=ty?Math.min(8,Math.floor(ty.p*11)):0;
          for(let i=0;i<typed;i++) x.fillRect(x0+R*.14+i*R*.11,y0-R*.05,R*.08,R*.1);
          const cx0=x0+R*.14+typed*R*.11;
          if(!busy || ty || (t*2)%1<.5) x.fillRect(cx0,busy||ty?y0-R*.06:y0+R*.03,R*.09,busy||ty?R*.12:R*.03);
          x.restore();
        }});
      if(R>9 && m<.3){
        x.save(); x.globalAlpha*=(1-m/.3);
        x.fillStyle=ink; x.beginPath(); x.arc(rx*.80,ry*.80,Math.max(.7,R*.035),0,TAU); x.fill();
        x.restore();
      }
    },
  },
};
const ORDER = ['luna','buddy','ghost','cat','sol','owl','flame','cactus','terminal','kai','clip','orc'];

/* ---------------- page settings ----------------
   What the page decides for every bot. A page assigns plain values, or
   redefines these as getters over its own controls. */
const VIEW = {
  selected: 'luna',          // the buddy a bot with no fixed `who` shows
  cue: 'ringpip',            // state cue: glow | ring | pip | ringpip | none
  wash: false,               // tint the body with the state colour
  morph: 0, mouth: 0,        // the mailbox morph and its mouth (main bots only)
  chewing: false, fileOver: false,
  badge: false, bounds: false,
  swatch: null,              // the colour 'pick' bots wear; null is their own palette
  taskColour: () => hexRgb(SWATCHES[0].color),
};

/* ---------------- engine bot ---------------- */
class Bot {
  /**
   * who:    a key of CHARS, or null to show whichever buddy is selected
   * brand:  'own' | 'task' | 'pick' (the Colour buttons decide)
   * main:   true for the two large canvases — they take the mailbox sliders
   * follow: false for the strips, which stay on their own state or eye
   * notch:  true to draw the top of the screen in the bounds overlay
   */
  constructor(canvas, {who=null, brand='own', main=false, follow=true, state='idle', eye=null, zoom=1, notch=false, cue=null} = {}) {
    this.fixedCue = cue;
    this.c = canvas; this.x = canvas.getContext('2d');
    this.fixedWho = who; this.brand = brand; this.main = main; this.follow = follow; this.fixedEye = eye; this.notch = notch;
    this.s = {yaw:0,pitch:0,roll:0,tilt:0,open:1,sx:1,sy:1,oy:0,ox:0,tint:0,blush:0,es:1};
    this.tg = {...this.s};
    this.tw = []; this.lock = {}; this.mem = {};
    this.col = hexRgb('#E6E9EE'); this.colT = [...this.col];
    this.state = 'idle'; this.cfg = STATES.idle;
    this.eyeOv = null; this.ovUntil = 0;
    this.parts = []; this.look = {x:0,y:0};
    this.waveStart = 0; this.waveUntil = 0;
    this.nextBlink = NOW() + 1500 + Math.random()*2000;
    const dpr = Math.min(2, devicePixelRatio||1);
    this.px = canvas.width;
    canvas.width = this.px*dpr; canvas.height = this.px*dpr;
    canvas.style.width = canvas.style.height = this.px*zoom+'px';
    if (zoom !== 1) canvas.classList.add('zoom');
    this.x.scale(dpr,dpr);
    this.setState(state);
  }
  get who(){ return this.fixedWho || VIEW.selected }
  /** A cleared scratch canvas the size of this bot's canvas, kept between frames (identity transform). */
  layer(i){
    this.layers ||= [];
    let c=this.layers[i];
    if(!c || c.width!==this.c.width || c.height!==this.c.height) c=this.layers[i]=new OffscreenCanvas(this.c.width,this.c.height);
    const cx=c.getContext('2d');
    cx.setTransform(1,0,0,1,0,0); cx.globalCompositeOperation='source-over'; cx.globalAlpha=1; cx.clearRect(0,0,c.width,c.height);
    return cx;
  }
  /** Runs property `p` through `keys` ([target, ms, ease]…), holding it until the last lands; then `after`. */
  anim(p, keys, after){
    this.tw = this.tw.filter(tween => tween.p !== p);
    this.tw.push({p, keys, i: 0, from: this.s[p], t0: NOW(), after});
    this.lock[p] = 1;
  }
  setState(n){
    if(!STATES[n]) return;
    this.state=n; const c=this.cfg=STATES[n];
    this.colT=hexRgb(c.col); this.tg.tint=c.tint; this.tg.tilt=c.tilt||0;
    if(n==='finished') this.emit('spark',3);
    else if(n==='error') this.anim('ox',[[.06,70,E.out],[-.05,110,E.inOut],[.025,110,E.inOut],[0,140,E.out]]);
    else if(n==='approval') this.anim('oy',[[-.14,200,E.out],[0,380,E.back]]);
    else if(n==='ratelimit') this.emit('sweat',1);
    else this.blink();
  }
  /** Shuts and opens the eyes, unless something already holds them. */
  blink(){ if(!this.lock.open) this.anim('open', [[0.06, 110, E.inOut], [1, 190, E.out]]); }
  /** The shared emote and this buddy's take on it (or its signature emote). */
  emoteDef(n){
    const own=(CHARS[this.who].emotes||{})[n], gen=EMOTES[n];
    if(!own && !gen) return null;
    return {own, gen, eye: own && 'eye' in own ? own.eye : gen && gen.eye, d:(own&&own.d)||(gen&&gen.d)||1800};
  }
  emote(n){
    const def=this.emoteDef(n); if(!def) return;
    const d=def.d, now=NOW();
    this.eyeOv=def.eye||null; this.ovUntil=now+d;
    this.em={k:n,t0:now,d};
    if(def.gen && !(def.own&&def.own.replace)) def.gen.run(this,d);
    if(def.own && def.own.run) def.own.run(this,d);
  }
  /** Any emote or motion by name. */
  play(n){ if(n==='wave') this.wave(); else if(n==='roll') this.rollEyes(); else if(n==='slap') this.slap(); else this.emote(n) }
  hop(n,h,ms=140){ const k=[]; for(let i=0;i<n;i++) k.push([-h,ms,E.out],[0,ms,E.in]); this.anim('oy',k) }
  wave(){ this.waveStart=NOW(); this.waveUntil=NOW()+1600 }
  rollEyes(){ this.anim('roll',[[TAU,700,E.inOut]],()=>{ this.s.roll=0; this.tg.roll=0 }) }
  slap(){
    this.anim('sx',[[1.12,90,E.out],[1,300,E.back]]); this.anim('sy',[[.84,90,E.out],[1,300,E.back]]);
    this.anim('ox',[[.1,50,E.out],[-.08,70,E.inOut],[0,120,E.out]]);
  }
  /** Particles from a given point (body units), fanned by `spread`. */
  emitAt(type,n,{x=0,y=-.7,vx=0,vy=-.4,life=1.2,spread=.2,grav=0,ch=null,sz=.17}={}){
    for(let i=0;i<n;i++) this.parts.push({type, ch, grav,
      x:x+(Math.random()-.5)*spread, y:y+(Math.random()-.5)*spread*.5,
      vx:vx+(Math.random()-.5)*spread*.6, vy:vy*(.8+Math.random()*.4),
      age:-i*.1, life:life*(.85+Math.random()*.3), rot:Math.random()*6, sz:sz*(.85+Math.random()*.3)});
  }
  /** Particles in a ring, flying outwards. */
  emitRing(type,n,{r=1,speed=.4,life=.9}={}){
    for(let i=0;i<n;i++){ const a=i/n*TAU; this.parts.push({type, x:Math.cos(a)*r*.75, y:Math.sin(a)*r*.75, vx:Math.cos(a)*speed, vy:Math.sin(a)*speed, age:0, life, rot:a, sz:.16, grav:0}) }
  }
  emit(type,n){
    for(let i=0;i<n;i++) this.parts.push({
      type, x:(Math.random()-.5)*.9+(type==='z'?.55:0), y:-.7-Math.random()*.2,
      vx:(Math.random()-.5)*.28+(type==='z'?.14:0), vy:-(.34+Math.random()*.24),
      age:-i*.18, life:1.6+Math.random()*.6, rot:Math.random()*6, sz:.15+Math.random()*.08,
    });
  }

  update(dt,t){
    const now=NOW(), s=this.s, tg=this.tg;
    for(let i=this.tw.length-1;i>=0;i--){
      const tw=this.tw[i], k=tw.keys[tw.i];
      if(!k){ this.tw.splice(i,1); delete this.lock[tw.p]; tw.after&&tw.after(); continue }
      const [target,dur,ease]=k, p=clamp((now-tw.t0)/dur,0,1);
      s[tw.p]=lerp(tw.from,target,(ease||E.out)(p));
      if(p>=1){ tw.i++; tw.from=target; tw.t0=now; if(tw.i>=tw.keys.length){ this.tw.splice(i,1); delete this.lock[tw.p]; tg[tw.p]=target; tw.after&&tw.after() } }
    }
    this.col = mix(this.col, this.colT, 1-Math.pow(.004,dt));

    if(this.cfg.look){ tg.yaw=this.cfg.look[0]*.5; tg.pitch=this.cfg.look[1]*.3 }
    else if(this.cfg.scan){ tg.yaw=Math.sin(t*1.9)*.5; tg.pitch=0 }
    else { tg.yaw=this.look.x*.5; tg.pitch=this.look.y*.32 }

    if(this.cfg.breathe){ tg.sy=1+Math.sin(t*1.4)*.03; tg.sx=1-Math.sin(t*1.4)*.017 }
    else { tg.sx=1; tg.sy=1 }

    if(this.cfg.bounce) tg.oy=-Math.abs(Math.sin(t*3.6))*.06;
    else if(!this.lock.oy) tg.oy=Math.sin(t*1.1)*.012;

    for(const k in tg) if(!this.lock[k]) s[k]=lerp(s[k],tg[k],1-Math.pow(.002,dt));

    if(now>this.ovUntil) this.eyeOv=null;
    if(this.em && now>this.em.t0+this.em.d) this.em=null;
    if(this.loopEmote && now>this.nextLoop){
      this.play(this.loopEmote);
      this.nextLoop=now+(MOTIONS[this.loopEmote]||(this.emoteDef(this.loopEmote)||{}).d||1800)+1100;
    }
    if(now>this.nextBlink){ this.blink(); this.nextBlink=now+3000+Math.random()*3500 }
    if(this.cfg.zz && Math.random()<dt*1.2) this.emit('z',1);
    for(const p of this.parts) p.age+=dt;
    this.parts=this.parts.filter(p=>p.age<p.life);
  }

  draw(t){
    const x=this.x, W=this.px, s=this.s, C=CHARS[this.who], P=C.P;
    x.clearRect(0,0,W,W);
    const R=W*.3;
    const m = this.main ? VIEW.morph : 0;
    const bc = this.brand==='task' ? VIEW.taskColour() : this.brand==='pick' ? VIEW.swatch : null;

    const now=NOW();
    let wave=null;
    if(now<this.waveUntil){
      const w=(now-this.waveStart)/1000;
      wave={w, k:Math.min(1,w/.18)*Math.min(1,(this.waveUntil-now)/200)};
    }

    const em=this.em ? {k:this.em.k, p:clamp((now-this.em.t0)/this.em.d,0,1), age:(now-this.em.t0)/1000} : null;
    const g=C.shape(R,m,t,{yaw:s.yaw,wave,em});
    const offY=R*((P.cy||0)+(C.bob?C.bob(t):0))*(1-m);
    const cx=W/2+s.ox*R, cy=W/2+s.oy*R+offY;

    let shape = this.fixedEye || this.eyeOv || this.cfg.eye;
    if(m>.5){ if(VIEW.chewing) shape='happy'; else if(VIEW.fileOver) shape='cup' }

    // mailbox mouth, exactly where the engine puts it
    const mouth = this.main ? VIEW.mouth : 0;
    let slot=null;
    if(m>.05){
      const boxTop=-R*(.88+.06*m), hW=R*1.8*m;
      slot={x:-hW/2, y:boxTop+R*.08*m, w:hW, h:mouth*R*m, rimY:boxTop+1, rimHW:R*.9*m, rimA:.55*m, lipA:.28*m};
    }

    // The engine's eyes: projected on a pseudo-sphere from yaw, pitch and roll.
    const eyes = (ctx, face) => {
      for(const sd of[-1,1]){
        const yaw=sd*P.eyeSp+s.yaw;
        let pitch=P.eyeP+s.pitch+s.roll;
        pitch=((pitch+Math.PI)%TAU+TAU)%TAU-Math.PI;
        const cp=Math.cos(pitch);
        if(Math.cos(yaw)*cp<=.04) continue;
        const ex=Math.sin(yaw)*cp*face.tx, ey=face.cy-Math.sin(pitch)*face.ty;
        // Seen edge-on an eye narrows; a mailbox's flat face, less so.
        const fx = lerp(Math.max(0.18, Math.cos(yaw)), 1, 0.7*m), fy = lerp(Math.max(0.18, cp), 1, 0.7*m);
        const w=R*P.eyeW*s.es, h=R*P.eyeH*s.es;
        ctx.save(); ctx.translate(ex,ey); ctx.scale(fx,fy);
        if(face.led) ledGlow(ctx,w,h,face.led,face.glow);
        eyeShape(ctx,shape,w,h,s.open,sd,face.ink,t,face.square);
        ctx.restore();
      }
    };

    const cue=this.fixedCue||VIEW.cue;
    const ringOn=(cue==='ring'||cue==='ringpip') && this.cfg.ring && m<.5;
    const dpr=this.c.width/W;
    // With a ring, the buddy is painted into a layer first: the ring is built from its silhouette.
    const pc=ringOn ? this.layer(0) : x;
    if(ringOn) pc.setTransform(dpr,0,0,dpr,0,0);
    const o={R,m,t,g,col:this.col,cfg:this.cfg,tint:s.tint,bc,yaw:s.yaw,pitch:s.pitch,blush:s.blush,
               state:this.state,wave,mem:this.mem,eyes,cue,wash:VIEW.wash,em};
    pc.save(); pc.translate(cx,cy); pc.rotate(s.tilt); pc.scale(s.sx,s.sy);
    C.paint(pc,o);
    drawSlot(pc,g.path,slot);
    pc.restore();
    if(ringOn){
      // A buddy with holes in it (Memo's wire) hands over a solid silhouette for the ring.
      let src=this.layers[0];
      if(C.silhouette){
        const sc=this.layer(3); sc.setTransform(dpr,0,0,dpr,0,0);
        sc.save(); sc.translate(cx,cy); sc.rotate(s.tilt); sc.scale(s.sx,s.sy); C.silhouette(sc,o); sc.restore();
        src=this.layers[3];
      }
      drawRing(x,this,o,cx,cy,dpr,src);
      x.save(); x.setTransform(1,0,0,1,0,0); x.drawImage(this.layers[0],0,0); x.restore();
    }
    if(cue==='pip'||cue==='ringpip'){
      x.save(); x.translate(cx,cy); x.rotate(s.tilt); x.scale(s.sx,s.sy); statePip(x,o); x.restore();
    }

    // ---- badge, at the engine's legacy anchor
    if(VIEW.badge && this.main && m<.25){
      const br=R*.22;
      x.save(); x.translate(W/2+s.ox*R-R*.72*s.sx, W/2+s.oy*R+R*.06-R*.72*s.sy);
      x.fillStyle='#000'; x.beginPath(); x.arc(0,0,br+R*.05,0,TAU); x.fill();
      x.fillStyle='#3BA0F5'; x.beginPath(); x.arc(0,0,br,0,TAU); x.fill();
      x.fillStyle='#0B1B3A';
      for(const i of[-1,0,1]){ x.beginPath(); x.arc(i*br*.5,0,br*.17,0,TAU); x.fill() }
      x.restore();
    }

    // ---- particles
    const pcx=W/2+s.ox*R, pcy=W/2+s.oy*R;
    for(const p of this.parts){
      if(p.age<0) continue;
      const k=p.age/p.life, a=k<.2?k/.2:1-(k-.2)/.8;
      const px=pcx+(p.x+p.vx*p.age)*R*1.3, py=pcy+(p.y+p.vy*p.age+.5*(p.grav||0)*p.age*p.age)*R*1.3, sz=R*p.sz*(1+k*.4);
      x.save();
      x.translate(px, py);
      x.globalAlpha = Math.min(1, Math.max(0, a));
      if(p.type==='heart'){ x.rotate(0.3*Math.sin(6*p.age)); heart(x, sz); x.fillStyle='#FF4D6D'; x.fill(); }
      else if(p.type==='star'){ x.fillStyle='#F7B32B'; x.rotate(p.rot+p.age*2); starPath(x,sz,sz*.45); x.fill() }
      else if(p.type==='spark'){ x.fillStyle='#fff'; x.rotate(p.rot); starPath(x,sz*.8,sz*.18); x.fill() }
      else if(p.type==='sweat' || p.type==='tear'){ waterDrop(x, sz); x.fillStyle='#7CC7FF'; x.fill(); }
      else if(p.type==='bang'||p.type==='q'){
        // a round badge that pops in: the symbol in ink on the badge's colour, ringed in the island's black
        const pop=k<.12 ? E.back(k/.12) : 1, r=sz*1.05*pop, col=p.type==='bang'?'#FFC83D':'#9DB2FF';
        x.rotate(Math.sin(p.age*3)*.12);
        x.fillStyle='#0B0D12'; x.beginPath(); x.arc(0,0,r+Math.max(1,sz*.18),0,TAU); x.fill();
        const bg=x.createLinearGradient(0,-r,0,r); bg.addColorStop(0,rgba(mix(hexRgb(col),WHITE,.35),1)); bg.addColorStop(1,col);
        x.fillStyle=bg; x.beginPath(); x.arc(0,0,r,0,TAU); x.fill();
        x.fillStyle='#14100A'; x.font=`900 ${r*1.35}px -apple-system,system-ui,sans-serif`; x.textAlign='center'; x.textBaseline='middle';
        x.fillText(p.type==='bang'?'!':'?',0,r*.06) }
      else if(p.type==='txt'){
        // a little speech tag: white pill, dark text, a tail towards the buddy
        const pop=k<.12 ? E.back(k/.12) : 1, fs=sz*1.05;
        x.scale(pop,pop);
        x.font=`700 ${fs}px -apple-system,system-ui,sans-serif`; x.textAlign='center'; x.textBaseline='middle';
        const w=x.measureText(p.ch).width+fs*1.1, h=fs*1.55;
        x.fillStyle='#FFFFFF'; rr(x,-w/2,-h/2,w,h,h/2); x.fill();
        x.beginPath(); x.moveTo(-w*.22,h/2-1); x.lineTo(-w*.32,h/2+fs*.5); x.lineTo(-w*.05,h/2-1); x.fill();
        x.fillStyle='#16181E'; x.fillText(p.ch,0,fs*.04) }
      else if(p.type==='note'){
        x.rotate(Math.sin(p.age*5)*.25); x.font=`800 ${sz*2.2}px -apple-system,system-ui,sans-serif`; x.textAlign='center'; x.textBaseline='middle';
        x.lineWidth=Math.max(1,sz*.25); x.strokeStyle='#0B0D12'; x.strokeText('♪',0,0); x.fillStyle='#C4B5FD'; x.fillText('♪',0,0) }
      else if(p.type==='vein'){ x.strokeStyle='#FF4D5E'; x.lineWidth=Math.max(1,sz*.32); x.lineCap='round'; const s2=sz*(1+.15*Math.sin(p.age*14));
        for(let i=0;i<4;i++){ x.save(); x.rotate(i*Math.PI/2+Math.PI/4); x.beginPath(); x.arc(s2*.95,s2*.95,s2*.6,Math.PI*1.05,Math.PI*1.45); x.stroke(); x.restore() } }
      else if(p.type==='smoke'){ x.fillStyle=`rgba(205,210,220,${.5*(1-k)})`; x.beginPath(); x.arc(0,0,sz*(1+k*1.5),0,TAU); x.fill() }
      else if(p.type==='petal'){ x.fillStyle='#FF8FB1'; x.rotate(p.rot+p.age*3); x.beginPath(); x.ellipse(0,0,sz*.7,sz*.35,0,0,TAU); x.fill() }
      else if(p.type==='ember'){ x.fillStyle='#FFB347'; x.beginPath(); x.arc(0,0,sz*.35*(1-k*.6),0,TAU); x.fill() }
      else if(p.type==='feather'){ x.fillStyle='#A47A52'; x.rotate(Math.sin(p.age*4)*.8+p.rot); x.beginPath(); x.ellipse(0,0,sz*.8,sz*.28,0,0,TAU); x.fill() }
      else if(p.type==='zap'){ x.strokeStyle='#FFE45E'; x.lineWidth=Math.max(1,sz*.25); x.lineJoin='round'; x.rotate(p.rot*.3);
        x.beginPath(); x.moveTo(-sz*.2,-sz); x.lineTo(sz*.25,-sz*.1); x.lineTo(-sz*.25,sz*.1); x.lineTo(sz*.2,sz); x.stroke() }
      else if(p.type==='z'){ x.font = `700 ${1.9*sz}px -apple-system,system-ui,sans-serif`; x.fillStyle='rgb(210,220,235)'; x.fillText('z', 0, 0); }
      x.restore();
    }

    // ---- bounds
    if(VIEW.bounds){
      x.strokeStyle='rgba(255,0,255,.7)'; x.lineWidth=.5; x.strokeRect(.25,.25,W-.5,W-.5);
      if(this.notch){ x.strokeStyle='rgba(0,255,255,.9)'; x.beginPath(); x.moveTo(0,W/2-16); x.lineTo(W,W/2-16); x.stroke() }
    }
  }
}

