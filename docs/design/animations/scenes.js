/*
  scenes.js — buddies out of the notch. Loaded after buddies.js by
  buddy-scenes.html.

  A scene is a generator: it yields once per frame and receives the frame's dt,
  so a scene reads as a script ("go there, wait, wink, go home") while the
  director advances it one frame at a time. Scenes are written against a stage,
  not against the desktop: the same script plays out on the desktop (windows,
  Dock, displays, the real pointer) or inside the open island (its floor, its
  walls, a firefly for a pointer) when going out is not allowed.

  Decisions this study encodes:
  - Stages: desktop trips out of the notch, any display; the island for idle
    life and as the fallback stage.
  - It knows window frames, the Dock and the pointer — never window content.
  - Triggers: random while idle, events (with a message), on demand.
  - You can click it (it reacts), drag and toss it, or shoo it home.
  - Never out during a focus session, a pending approval or screen sharing
    (held, events are queued); a full-screen app or typing moves the scene
    into the island.
  - About 64 pt on the desktop; 5–12 s per scene.
*/

const rnd = (a,b) => a+Math.random()*(b-a);
const pick = arr => arr[Math.floor(Math.random()*arr.length)];

/* ---------------- the world: two displays, windows, a Dock ---------------- */
const MENU_H = 24;
const DISPLAYS = [
  {id:'A', name:'MacBook Pro', x:0,    y:0, w:1440, h:900, wall:['#232766','#6E4A9E','#E08A7A']},
  {id:'B', name:'Studio Display', x:1440, y:0, w:1280, h:720, wall:['#0F3442','#1D6866','#8FCBA0']},
];
const NOTCH = {x:720, w:200, h:32};
const DOCK = {x:420, y:828, w:600, h:58};
const WINDOWS = [
  {id:1, title:'Terminal — luna', x:110,  y:150, w:560, h:360, accent:'#1F2430', dark:true},
  {id:2, title:'Xcode',           x:760,  y:330, w:540, h:380, accent:'#3B82F6'},
  {id:3, title:'Safari',          x:1600, y:110, w:640, h:430, accent:'#14B8A6'},
  {id:4, title:'Notes',           x:2290, y:300, w:360, h:300, accent:'#F59E0B'},
];
/** The real pointer, in world points. */
const CURSOR = {x:720, y:400, in:false};

const displayAt = (x,y) => DISPLAYS.find(d => x>=d.x && x<d.x+d.w && y>=d.y && y<d.y+d.h) || null;
const displayOfWin = w => displayAt(w.x+w.w/2, w.y+10) || DISPLAYS[0];

function subtract(segs,a,b){
  const r=[];
  for(const [p,q] of segs){ if(b<=p||a>=q) r.push([p,q]); else { if(a>p) r.push([p,a]); if(b<q) r.push([b,q]) } }
  return r;
}
/** Window tops a buddy can stand on: the parts no window in front covers. */
function ledges(minLen){
  const out=[];
  WINDOWS.forEach((w,i)=>{
    if(w.y < MENU_H+30) return;
    let segs=[[w.x+10,w.x+w.w-10]];
    for(const o of WINDOWS.slice(i+1)) if(w.y>o.y-4 && w.y<o.y+o.h) segs=subtract(segs,o.x,o.x+o.w);
    for(const [a,b] of segs) if(b-a>=minLen) out.push({x0:a,x1:b,y:w.y,win:w});
  });
  return out;
}
/** Everything a falling buddy can land on, highest first at a given x. */
function surfaces(){
  const s=ledges(20);
  s.push({x0:DOCK.x, x1:DOCK.x+DOCK.w, y:DOCK.y});
  for(const d of DISPLAYS) s.push({x0:d.x, x1:d.x+d.w, y:d.y+d.h-6});
  return s;
}

/* ---------------- the island (on display A) ---------------- */
const ISLAND = {
  k:0, want:false, idle:false, bump:0,
  compact:{w:300, h:32}, open:{w:600, h:196},
  rect(){
    const k=E.inOut(this.k), w=lerp(this.compact.w,this.open.w,k)+this.bump*26, h=lerp(this.compact.h,this.open.h,k)+this.bump*6;
    return {x:NOTCH.x-w/2, y:0, w, h, r:lerp(12,30,k)};
  },
  path(){
    const {x,y,w,h,r}=this.rect(), p=new Path2D();
    p.moveTo(x,y); p.lineTo(x+w,y); p.lineTo(x+w,y+h-r); p.arcTo(x+w,y+h,x+w-r,y+h,r);
    p.lineTo(x+r,y+h); p.arcTo(x,y+h,x,y+h-r,r); p.closePath();
    return p;
  },
  update(dt){ this.k=clamp(this.k+(this.want?1:-1)*dt/.35,0,1); this.bump=Math.max(0,this.bump-dt*3) },
};
/** Where the buddy sits when it is home: the left ear of the compact island. */
const HOME = {x:NOTCH.x-118, y:16, size:20};

/* ---------------- stages ---------------- */
const SCENE_VIEW = {size:64};

class DesktopStage {
  constructor(){ this.kind='desktop' }
  get S(){ return SCENE_VIEW.size }
  notchExit(){ return {x:NOTCH.x, y:NOTCH.h+this.S*.8} }
  ledge(){ const L=ledges(this.S*1.3); return L.length ? pick(L) : this.floor() }
  longestLedge(){ const L=ledges(this.S*2); return L.length ? L.reduce((a,b)=>b.x1-b.x0>a.x1-a.x0?b:a) : this.floor() }
  floor(d){ d=d||DISPLAYS[0]; return {x0:d.x+40, x1:d.x+d.w-40, y:d.y+d.h-6} }
  dock(){ return {x0:DOCK.x+30, x1:DOCK.x+DOCK.w-30, y:DOCK.y} }
  /** A window with room on both sides to pass behind it. */
  cover(){
    const ok=WINDOWS.filter(w=>{ const d=displayOfWin(w); return w.x-this.S*1.3>d.x && w.x+w.w+this.S*1.3<d.x+d.w && w.h>this.S*1.6 });
    return ok.length ? pick(ok) : null;
  }
  ground(x,y){
    let best=Infinity;
    for(const s of surfaces()) if(x>=s.x0 && x<=s.x1 && s.y>=y-1 && s.y<best) best=s.y;
    const d=displayAt(x,Math.min(y,700))||DISPLAYS[0];
    return Math.min(best, d.y+d.h-6);
  }
  cursor(){ return CURSOR.in ? {x:CURSOR.x, y:CURSOR.y} : {x:NOTCH.x, y:380} }
  displayAt(x,y){ return displayAt(x,y) || DISPLAYS[0] }
  other(d){ return DISPLAYS.find(o=>o!==d) || d }
  bounds(x,y){ const d=this.displayAt(x,y); return {x:d.x, y:d.y+MENU_H, w:d.w, h:d.h-MENU_H} }
  point(d,mx=.2,my=.25){ return {x:rnd(d.x+d.w*mx, d.x+d.w*(1-mx)), y:rnd(d.y+d.h*my, d.y+d.h*(1-my))} }
  clampIn(p){ const d=displayAt(p.x,p.y)||DISPLAYS[0]; return {x:clamp(p.x,d.x+this.S*.6,d.x+d.w-this.S*.6), y:clamp(p.y,d.y+MENU_H+this.S*.6,d.y+d.h-this.S*.6)} }
}

class IslandStage {
  constructor(){ this.kind='island'; this.S=46 }
  get box(){ const o=ISLAND.open; return {x0:NOTCH.x-o.w/2, x1:NOTCH.x+o.w/2, y0:44, y1:o.h-14} }
  notchExit(){ const b=this.box; return {x:NOTCH.x, y:b.y1-this.S*.6} }
  ledge(){ const b=this.box; return {x0:b.x0+this.S, x1:b.x1-this.S, y:b.y1} }
  longestLedge(){ return this.ledge() }
  floor(){ return this.ledge() }
  dock(){ return this.ledge() }
  cover(){ return null }
  ground(){ return this.box.y1 }
  cursor(){
    const b=this.box;
    if(CURSOR.in && CURSOR.x>b.x0 && CURSOR.x<b.x1 && CURSOR.y<b.y1) return {x:CURSOR.x, y:CURSOR.y};
    const t=NOW()/1000;   // a firefly stands in for the pointer
    return {x:NOTCH.x+Math.sin(t*.9)*220, y:(b.y0+b.y1)/2+Math.sin(t*1.7)*30};
  }
  displayAt(){ return {x:this.box.x0, y:0, w:this.box.x1-this.box.x0, h:this.box.y1} }
  other(d){ return d }
  bounds(){ const b=this.box; return {x:b.x0, y:b.y0, w:b.x1-b.x0, h:b.y1-b.y0} }
  point(){ const b=this.box; return {x:rnd(b.x0+this.S,b.x1-this.S), y:rnd(b.y0+this.S*.5,b.y1-this.S*.6)} }
  clampIn(p){ const b=this.box; return {x:clamp(p.x,b.x0+this.S*.5,b.x1-this.S*.5), y:clamp(p.y,b.y0,b.y1-this.S*.5)} }
}

/* ---------------- the actor: one buddy moving around a stage ---------------- */
/** How each buddy gets around. */
const MOVE = {luna:'float', buddy:'hover', ghost:'float', cat:'hop', sol:'float', owl:'fly', flame:'float', cactus:'hop', terminal:'hop', kai:'hop', clip:'hop', orc:'hop'};
/** From the buddy's centre to its lowest point (pot, stand, rays), in sizes. */
const FOOT = {luna:.49, buddy:.48, ghost:.51, cat:.49, sol:.6, owl:.53, flame:.53, cactus:.6, terminal:.52, kai:.56, clip:.53, orc:.52};
const BOT_PX = 150;

class Actor {
  constructor(key){
    this.key=key; this.style=MOVE[key];
    const c=document.createElement('canvas'); c.width=c.height=BOT_PX;
    this.bot=new Bot(c,{who:key, follow:false});
    this.x=HOME.x; this.y=HOME.y; this.size=HOME.size; this.rot=0; this.alpha=1;
    this.stage=null; this.out=false; this.behind=null;
    this.held=null; this.bubble=null; this.look=null; this.thrust=0;
    this.vx=0; this.vy=0; this.grabbed=false; this.displaced=false;
  }
  foot(){ return FOOT[this.key]*this.size }
  /** The centre height that stands on `y` — at the stage's full size, since scenes pick their spots before the buddy has grown out of the notch. */
  stand(y){ return y-FOOT[this.key]*(this.stage ? this.stage.S : this.size) }
  emote(k){ this.bot.emote(k) }
  setState(k){ this.bot.setState(k) }
  say(text,s=3){ this.bubble={text, until:NOW()+s*1000} }
  lookAt(p){ this.look=p }
  hold(name,opt={}){ this.held=name ? {name, t:0, ...opt} : null }
  update(dt,t){
    // speed from the last frame, so an idle gaze can lead the way
    const vx=dt>0 && this.px!=null ? (this.x-this.px)/dt : 0; this.px=this.x;
    this.speedX=lerp(this.speedX||0,vx,1-Math.pow(.001,dt));
    const L=typeof this.look==='function' ? this.look() : this.look;
    this.bot.look = L ? {x:Math.tanh((L.x-this.x)/220), y:-Math.tanh((L.y-this.y)/180)}
                  : this.out && Math.abs(this.speedX)>30 ? {x:Math.tanh(this.speedX/260)*.9, y:0} : {x:0,y:0};
    this.bot.update(dt,t);
    if(this.held) this.held.t+=dt;
    if(this.bubble && NOW()>this.bubble.until) this.bubble=null;
  }
  snapHome(){
    Object.assign(this,{x:HOME.x,y:HOME.y,size:HOME.size,rot:0,alpha:1,out:false,stage:null,behind:null,held:null,bubble:null,card:null,look:null,thrust:0,px:null,speedX:0});
  }

  /* ---- generators: each yields once per frame and receives dt ---- */
  *wait(s){ for(let t=0;t<s;) t+=yield }
  *go(x,y,o={}){
    const st=this.stage;
    if(st && st.kind==='desktop'){
      const d0=displayAt(this.x,this.y)||DISPLAYS[0], d1=displayAt(x,y)||d0;
      if(d0!==d1){   // cross between displays where both are tall enough
        const bx=d0.x<d1.x ? d0.x+d0.w : d0.x, dir=Math.sign(d1.x-d0.x);
        const by=Math.min(this.y, y, Math.min(d0.y+d0.h, d1.y+d1.h)-this.size*1.2);
        yield* this.move(bx-dir*4, by, o); yield* this.move(bx+dir*4, by, o);
      }
    }
    yield* this.move(x,y,o);
  }
  *move(x,y,o){ if(this.style==='hop' && !o.glide) yield* this.hop(x,y,o); else yield* this.glide(x,y,o) }
  speed(o){
    const base=o.speed || {float:250, hover:300, fly:380, hop:0}[this.style] || 250;
    return base*(this.stage && this.stage.kind==='island' ? .55 : 1);
  }
  *glide(x,y,o={}){
    const x0=this.x, y0=this.y, d=Math.hypot(x-x0,y-y0); if(d<1) return;
    const T=Math.max(.25,d/this.speed(o)), arc=this.style==='fly' && !o.glide ? Math.min(90,d*.25) : 0;
    let flap=0;
    for(let t=0;t<T;){
      const dt=yield; t+=dt;
      if(this.displaced){ this.displaced=false; yield* this.move(x,y,o); return }
      const k=(o.ease||E.inOut)(Math.min(1,t/T));
      this.x=lerp(x0,x,k); this.y=lerp(y0,y,k)-arc*Math.sin(k*Math.PI);
      this.rot=o.noTilt?0:(x-x0)/d*.16*Math.sin(k*Math.PI);
      if(this.style==='fly' && (flap-=dt)<=0){ this.bot.wave(); flap=.45 }
      this.thrust=this.style==='hover' ? Math.sin(k*Math.PI) : 0;
    }
    this.rot=0; this.thrust=0;
  }
  *hop(x,y,o={}){
    const step=this.stage && this.stage.kind==='island' ? 60 : 115;
    for(;;){
      const dx=x-this.x, dy=y-this.y, d=Math.hypot(dx,dy); if(d<2) break;
      const k=Math.min(1,step/d), tx=this.x+dx*k, ty=this.y+dy*k, x0=this.x, y0=this.y;
      const h=Math.max(22,(y0-ty)+26)*(this.stage && this.stage.kind==='island' ? .6 : 1), T=.3+Math.min(.3,Math.abs(y0-ty)/600);
      this.bot.anim('sy',[[.86,60,E.out],[1.08,90,E.out],[1,120,E.out]]);
      for(let t=0;t<T;){
        t+=yield;
        if(this.displaced){ this.displaced=false; yield* this.hop(x,y,o); return }
        const u=Math.min(1,t/T);
        this.x=lerp(x0,tx,u); this.y=lerp(y0,ty,u)-h*4*u*(1-u); this.rot=Math.sign(tx-x0)*.1*Math.sin(u*Math.PI);
      }
      this.rot=0; this.land(.6);
      yield* this.wait(.05);
    }
  }
  land(k=1){
    this.bot.anim('sy',[[1-.14*k,70,E.out],[1,180,E.back]]); this.bot.anim('sx',[[1+.12*k,70,E.out],[1,180,E.back]]);
    if(k>=.6 && this.out){ const fy=this.y+this.foot(); for(const sd of[-1,1]) addProp(dust(this.x+sd*this.size*.28,fy,sd)) }
  }
  /** A jump straight up and back down onto the same spot. */
  *bounce(h){
    const y0=this.y, T=.36+h*.12;
    this.bot.anim('sy',[[.82,70,E.out],[1.1,90,E.out],[1,120,E.out]]);
    for(let t=0;t<T;){ t+=yield; const u=Math.min(1,t/T); this.y=y0-this.size*h*4*u*(1-u) }
    this.y=y0; this.land(1);
    yield* this.wait(.08);
  }
  /** Falls with gravity onto whatever is below, bouncing once if it lands hard. */
  *fall(){
    const st=this.stage; let vy=this.vy||0, vx=this.vx||0;
    for(;;){
      const dt=yield, prevFoot=this.y+this.foot();
      vy+=1900*dt; this.x+=vx*dt; this.y+=vy*dt; vx*=Math.pow(.3,dt);
      const c=st.clampIn({x:this.x,y:this.y}); this.x=c.x;
      const g=st.ground(this.x, prevFoot-1);
      if(this.y+this.foot()>=g){
        this.y=g-this.foot();
        if(vy>650){ vy=-vy*.32; this.land(1) } else { this.land(.8); break }
      }
    }
    this.vx=this.vy=0;
  }
  /** A tossed floater drifts and settles where it is. */
  *drift(){
    for(let t=0;t<.9;){
      const dt=yield; t+=dt;
      this.x+=this.vx*dt; this.y+=this.vy*dt; this.vx*=Math.pow(.05,dt); this.vy*=Math.pow(.05,dt);
      const c=this.stage.clampIn({x:this.x,y:this.y}); this.x=c.x; this.y=c.y;
    }
    this.vx=this.vy=0;
  }
  /** Out of the notch: the island bumps, the buddy drops out and grows to full size. */
  *exit(st){
    this.stage=st; this.out=true; ISLAND.bump=1;
    if(st.kind==='island'){ ISLAND.want=true; yield* this.wait(.35) }
    const p=st.notchExit(), x0=this.x, y0=this.y, s0=this.size, T=.55;
    for(let t=0;t<T;){ t+=yield; const k=E.out(Math.min(1,t/T)); this.x=lerp(x0,p.x,k); this.y=lerp(y0,p.y,k); this.size=lerp(s0,st.S,k) }
    if(this.style==='hop'){ yield* this.fall() }
  }
  /** Back home: under the notch, then shrinks into the island's ear. */
  *home(st,fast=false){
    this.behind=null;
    const p=st.notchExit();
    yield* this.go(p.x,p.y,{speed:fast?800:undefined, glide:fast});
    const x0=this.x, y0=this.y, s0=this.size, T=fast?.25:.4;
    for(let t=0;t<T;){ t+=yield; const k=E.inOut(Math.min(1,t/T)); this.x=lerp(x0,HOME.x,k); this.y=lerp(y0,HOME.y,k); this.size=lerp(s0,HOME.size,k) }
    this.snapHome(); ISLAND.bump=1;
    if(st.kind==='island' && !ISLAND.idle) ISLAND.want=false;
  }
}

/* ---------------- world props: things a scene leaves on the stage ---------------- */
const PROPS = [];
const addProp = p => (PROPS.push(p), p);

/** Little four-point stars that twinkle in and out over an area. */
function twinkles(B,n,life){
  const stars=Array.from({length:n},()=>({x:rnd(B.x,B.x+B.w), y:rnd(B.y,B.y+B.h), d:rnd(0,life*.6), s:rnd(3,6)}));
  let t=0;
  return {update(dt){ t+=dt; if(t>life) this.dead=true }, draw(x){
    for(const s of stars){ const k=clamp((t-s.d)/.5,0,1)*(1-smooth(life-.6,life,t)); if(k<=0) continue;
      x.save(); x.translate(s.x,s.y); x.rotate(t*.6); x.fillStyle=`rgba(255,247,214,${.9*k*(.6+.4*Math.sin(t*5+s.x))})`; starPath(x,s.s,s.s*.3); x.fill(); x.restore() }
  }};
}
function shootingStar(x0,y0,x1,y1,T){
  let t=0;
  return {update(dt){ t+=dt; if(t>T+.4) this.dead=true }, draw(x){
    const k=clamp(t/T,0,1), hx=lerp(x0,x1,k), hy=lerp(y0,y1,k), tx=lerp(x0,x1,Math.max(0,k-.25)), ty=lerp(y0,y1,Math.max(0,k-.25));
    const g=x.createLinearGradient(tx,ty,hx,hy); g.addColorStop(0,'rgba(255,255,255,0)'); g.addColorStop(1,'rgba(255,255,255,.95)');
    x.strokeStyle=g; x.lineWidth=3; x.lineCap='round'; x.beginPath(); x.moveTo(tx,ty); x.lineTo(hx,hy); x.stroke();
  }};
}
function sparkle(x0,y0,col='#FFFFFF'){
  let t=0; const r=rnd(4,8);
  return {update(dt){ t+=dt; if(t>.7) this.dead=true }, draw(x){
    const k=1-t/.7; x.save(); x.translate(x0,y0-t*14); x.rotate(t*3); x.fillStyle=col; x.globalAlpha=k; starPath(x,r*k+1,r*.3); x.fill(); x.restore();
  }};
}
function puff(x0,y0,col='rgba(220,224,232,'){
  let t=0; const r=rnd(5,9), vx=rnd(-20,20);
  return {update(dt){ t+=dt; if(t>.8) this.dead=true }, draw(x){
    x.fillStyle=col+(.55*(1-t/.8))+')'; x.beginPath(); x.arc(x0+vx*t,y0-t*20,r*(1+t*1.4),0,TAU); x.fill();
  }};
}
/** A small puff kicked up sideways where a buddy lands. */
function dust(x0,y0,dir){
  let t=0; const r=rnd(3,5);
  return {update(dt){ t+=dt; if(t>.45) this.dead=true }, draw(x){
    const k=t/.45; x.fillStyle=`rgba(235,238,245,${.5*(1-k)})`;
    x.beginPath(); x.arc(x0+dir*E.out(k)*18,y0-2-k*6,r*(1+k*1.2),0,TAU); x.fill();
  }};
}
/**
 * The soft shadow under a buddy, on whatever it would land on: full and
 * dark when it stands there, smaller and fainter the higher it is.
 */
function contactShadow(x,a){
  if(!a.out || a.behind || !a.stage || a.alpha<.2) return;
  const feet=a.y+a.foot(), g=a.stage.ground(a.x,feet-2), h=Math.max(0,g-feet);
  if(h>320) return;
  const k=1-Math.min(1,h/240), w=a.size*.4*(.55+.45*k), al=.34*k*a.alpha;
  x.save(); x.translate(a.x,g); x.scale(1,.22);
  const gr=x.createRadialGradient(0,0,0,0,0,w); gr.addColorStop(0,`rgba(8,10,20,${al})`); gr.addColorStop(.6,`rgba(8,10,20,${al*.55})`); gr.addColorStop(1,'rgba(8,10,20,0)');
  x.fillStyle=gr; x.beginPath(); x.arc(0,0,w,0,TAU); x.fill();
  x.restore();
}

function emberSpark(x0,y0){
  let t=0; const vx=rnd(-40,40), vy=rnd(-160,-80);
  return {update(dt){ t+=dt; if(t>.9) this.dead=true }, draw(x){
    x.fillStyle=`rgba(255,${150+60*Math.random()|0},60,${1-t/.9})`; x.beginPath(); x.arc(x0+vx*t,y0+vy*t+120*t*t,2.6*(1-t/.9)+.6,0,TAU); x.fill();
  }};
}
function scanLine(B,T,col){
  let t=0; const c=hexRgb(col);
  return {update(dt){ t+=dt; if(t>T) this.dead=true }, draw(x){
    const y=B.y+B.h*E.inOut(clamp(t/T,0,1)), g=x.createLinearGradient(0,y-60,0,y);
    g.addColorStop(0,rgba(c,0)); g.addColorStop(1,rgba(c,.22));
    x.fillStyle=g; x.fillRect(B.x,y-60,B.w,60);
    x.fillStyle=rgba(c,.9); x.fillRect(B.x,y-1.5,B.w,3);
  }};
}
/** Something on a ledge that can be pushed off, and falls with gravity onto the next surface. */
function pencil(x0,y0,st){
  const p={x:x0,y:y0-4,vx:0,vy:0,rot:0,vr:0,falling:false,t:0,
    push(v){ this.vx=v; this.vy=-120; this.vr=v>0?9:-9; this.falling=true },
    update(dt){
      this.t+=dt;
      if(!this.falling) return;
      this.vy+=1900*dt; const prev=this.y; this.x+=this.vx*dt; this.y+=this.vy*dt; this.rot+=this.vr*dt; this.vx*=Math.pow(.5,dt);
      const g=st.ground(this.x,prev+3);
      if(this.y+4>=g){ this.y=g-4; if(this.vy>500){ this.vy*=-.3; this.vr*=.4 } else { this.falling=false; this.rot=Math.round(this.rot/Math.PI)*Math.PI } }
    },
    draw(x){
      x.save(); x.translate(this.x,this.y); x.rotate(this.rot);
      x.fillStyle='#F6C344'; x.fillRect(-18,-3,30,6); x.fillStyle='#F2A3A3'; x.fillRect(-22,-3,4,6);
      x.fillStyle='#E9D2A8'; x.beginPath(); x.moveTo(12,-3); x.lineTo(19,0); x.lineTo(12,3); x.fill();
      x.fillStyle='#333'; x.beginPath(); x.moveTo(17,-1); x.lineTo(19,0); x.lineTo(17,1); x.fill();
      x.restore();
    }};
  return p;
}
/** A yarn ball that rolls along a surface, slows down, and falls off the end. */
function yarn(x0,y0,v,st){
  const r=9, p={x:x0,y:y0-r,vx:v,vy:0,rot:0,rest:false,
    update(dt){
      if(this.rest) return;
      this.vy+=1900*dt; const prev=this.y; this.x+=this.vx*dt; this.y+=this.vy*dt; this.rot+=this.vx*dt/r; this.vx*=Math.pow(.55,dt);
      const g=st.ground(this.x,prev+r-1);
      if(this.y+r>=g){ this.y=g-r; this.vy=this.vy>400?-this.vy*.3:0 }
      const c=st.clampIn({x:this.x,y:this.y}); if(c.x!==this.x){ this.x=c.x; this.vx*=-.5 }
      if(Math.abs(this.vx)<8 && this.vy===0) this.rest=true;
    },
    draw(x){
      x.save(); x.translate(this.x,this.y); x.rotate(this.rot);
      x.fillStyle='#F28AB2'; x.beginPath(); x.arc(0,0,r,0,TAU); x.fill();
      x.strokeStyle='rgba(150,40,90,.55)'; x.lineWidth=1.2;
      for(const a of[-.6,0,.6]){ x.beginPath(); x.ellipse(0,0,r*.95,r*.45,a,0,TAU); x.stroke() }
      x.restore();
    }};
  return p;
}
/** A small rain cloud that follows the actor around. */
function cloud(a){
  let t=0, leaving=0;
  const drops=Array.from({length:10},()=>({x:rnd(-22,22), o:rnd(0,1)}));
  return {leave(){ leaving=.001 }, update(dt){ t+=dt; if(leaving){ leaving+=dt; if(leaving>.8) this.dead=true } }, draw(x){
    const k=1-clamp(leaving/.8,0,1), cx=a.x, cy=a.y-a.size*1.15-leaving*80;
    x.save(); x.globalAlpha=k;
    x.fillStyle='rgba(120,190,255,.85)';
    if(!leaving) for(const d of drops){ const u=(t*1.6+d.o)%1; x.fillRect(cx+d.x, cy+10+u*a.size*.6, 1.6, 6) }
    x.fillStyle='#E9EEF6';
    for(const [dx,dy,r] of [[-16,2,12],[0,-6,16],[17,2,12],[0,6,12]]){ x.beginPath(); x.arc(cx+dx,cy+dy,r,0,TAU); x.fill() }
    x.restore();
  }};
}
function sunspot(x0,y0){
  let t=0, out=0;
  return {fade(){ out=.001 }, update(dt){ t+=dt; if(out){ out+=dt; if(out>.6) this.dead=true } }, draw(x){
    const k=clamp(t/.6,0,1)*(1-clamp(out/.6,0,1));
    x.save(); x.globalAlpha=k*.55; x.fillStyle='#FFE58A';
    x.beginPath(); x.moveTo(x0-70,-10); x.lineTo(x0+30,-10); x.lineTo(x0+50,y0); x.lineTo(x0-50,y0); x.closePath(); x.globalAlpha=k*.18; x.fill();
    x.globalAlpha=k*.6; x.beginPath(); x.ellipse(x0,y0,52,6,0,0,TAU); x.fill(); x.restore();
  }};
}
/** A tiny terminal window that types its lines one buddy at a time. */
function miniTerm(x0,y0,lines){
  let t=0, closing=0;
  return {close(){ closing=.001 }, update(dt){ t+=dt; if(closing){ closing+=dt; if(closing>.3) this.dead=true } }, draw(x){
    const k=Math.min(1,t/.2)*(1-clamp(closing/.3,0,1)), w=190, h=96;
    x.save(); x.translate(x0,y0); x.scale(k,k);
    x.fillStyle='rgba(0,0,0,.25)'; rr(x,-w/2+3,-h/2+5,w,h,8); x.fill();
    x.fillStyle='#0E1116'; rr(x,-w/2,-h/2,w,h,8); x.fill();
    x.fillStyle='#262B33'; rr(x,-w/2,-h/2,w,16,8); x.fill(); x.fillRect(-w/2,-h/2+8,w,8);
    for(const [i,c] of ['#FF5F57','#FEBC2E','#28C840'].entries()){ x.fillStyle=c; x.beginPath(); x.arc(-w/2+10+i*11,-h/2+8,3,0,TAU); x.fill() }
    x.font='600 10px ui-monospace, SFMono-Regular, Menlo, monospace'; x.fillStyle='#7CFFB2';
    let n=Math.floor(t*22);
    lines.forEach((l,i)=>{ const s=l.slice(0,Math.max(0,n)); n-=l.length+4; x.fillText(s,-w/2+10,-h/2+32+i*15) });
    x.restore();
  }};
}
/** Wind streaks across a stage area. */
function wind(B,T){
  const streaks=Array.from({length:14},()=>({y:rnd(B.y+40,B.y+B.h-20), o:rnd(0,1), l:rnd(40,110)}));
  let t=0;
  return {update(dt){ t+=dt; if(t>T) this.dead=true }, draw(x){
    const k=1-smooth(T-.5,T,t); x.strokeStyle=`rgba(255,255,255,${.35*k})`; x.lineWidth=2; x.lineCap='round';
    for(const s of streaks){ const u=((t*.9+s.o)%1); const sx=B.x+u*(B.w+200)-100; x.beginPath(); x.moveTo(sx,s.y); x.quadraticCurveTo(sx+s.l*.5,s.y-6,sx+s.l,s.y); x.stroke() }
  }};
}
/** Kai's wig, blown off his head: carried by the wind, then it falls and waits to be picked up. */
function wigProp(x0,y0,S,st){
  const p={x:x0,y:y0,vx:300,vy:-140,rot:0,landed:false,S,
    update(dt){
      if(this.landed) return;
      this.vy+=600*dt; this.vx*=Math.pow(.45,dt); const prev=this.y; this.x+=this.vx*dt; this.y+=this.vy*dt; this.rot=Math.sin(this.x*.03)*.5;
      const c=st.clampIn({x:this.x,y:this.y}); this.x=c.x;
      const g=st.ground(this.x,prev+S*.2);
      if(this.y+S*.18>=g){ this.y=g-S*.18; this.landed=true; this.rot=0 }
    },
    draw(x){
      x.save(); x.translate(this.x,this.y); x.rotate(this.rot);
      const ax=S*.58, ay=S*.36;
      const g=x.createLinearGradient(0,-ay,0,ay); g.addColorStop(0,'#44322A'); g.addColorStop(1,'#1F140F');
      x.fillStyle=g; x.beginPath();
      for(let i=0;i<=60;i++){ const a=Math.PI+i/60*Math.PI, l=1+.07*Math.cos(13*a); x.lineTo(Math.cos(a)*ax*l, Math.sin(a)*ay*l+ay*.3) }
      x.closePath(); x.fill();
      x.restore();
    }};
  return p;
}
function countStars(B,n,every){
  let t=0; const stars=[];
  return {stars, update(dt){ t+=dt; if(stars.length<n && t>every*(stars.length+1)) stars.push({x:rnd(B.x+40,B.x+B.w-40), y:rnd(B.y+4,B.y+B.h*.45), t}) }, draw(x){
    for(const s of stars){ const k=Math.min(1,(t-s.t)/.3); x.save(); x.translate(s.x,s.y); x.scale(k,k); x.fillStyle='#FFE7A3'; starPath(x,6,2.6); x.fill(); x.restore() }
  }};
}
/** Chip's defrag: a grid of blocks that sorts itself by colour. */
function blocks(x0,y0){
  const cols=['#50ABFB','#14C37C','#D69715','#EE74B3'], cells=Array.from({length:12},(_,i)=>cols[i%4]).sort(()=>Math.random()-.5);
  let t=0, next=.25;
  return {update(dt){ t+=dt; if(t>next){ next+=.22; for(let i=0;i<cells.length-1;i++){ if(cols.indexOf(cells[i])>cols.indexOf(cells[i+1])){ [cells[i],cells[i+1]]=[cells[i+1],cells[i]]; break } } } }, draw(x){
    x.fillStyle='rgba(255,255,255,.08)'; rr(x,x0-4,y0-4,4*14+6,3*14+6,5); x.fill();
    cells.forEach((c,i)=>{ x.fillStyle=c; rr(x,x0+(i%4)*14,y0+Math.floor(i/4)*14,11,11,2); x.fill() });
  }};
}
/** A small campfire on the floor: two crossed logs and three flame tongues that flicker on their own clock. */
function campfire(x0,y0,S){
  let t=0; const w=S*.5;
  return {x:x0, y:y0, update(dt){ t+=dt }, draw(x){
    x.save(); x.translate(x0,y0);
    x.fillStyle='#4A3421';
    for(const a of[-.35,.35]){ x.save(); x.rotate(a); rr(x,-w/2,-S*.08,w,S*.1,S*.04); x.fill(); x.restore() }
    const cols=['#FF7A2E','#FFB347','#FFE08A'];
    cols.forEach((c,i)=>{
      const h=S*(.36-i*.09)*(1+.18*Math.sin(t*9+i*2.1)), hw=S*(.16-i*.04);
      x.fillStyle=c; x.beginPath(); x.moveTo(-hw,-S*.06); x.quadraticCurveTo(-hw*.3,-h*.55,Math.sin(t*7+i)*hw*.3,-h); x.quadraticCurveTo(hw*.3,-h*.55,hw,-S*.06); x.closePath(); x.fill();
    });
    x.restore();
  }};
}
function toyMouse(B,y){
  const p={x:B.x+B.w*.7, y, vx:-90, t:0,
    update(dt){ this.t+=dt; this.x+=this.vx*dt; if(this.x<B.x+40||this.x>B.x+B.w-40) this.vx*=-1 },
    draw(x){
      x.save(); x.translate(this.x,this.y); x.scale(Math.sign(this.vx)||1,1);
      x.fillStyle='#9AA3B2'; x.beginPath(); x.ellipse(0,-6,11,7,0,0,TAU); x.fill();
      x.beginPath(); x.arc(-7,-12,3.5,0,TAU); x.fill();
      x.strokeStyle='#9AA3B2'; x.lineWidth=1.5; x.beginPath(); x.moveTo(11,-5); x.quadraticCurveTo(20,-12,24,-4); x.stroke();
      x.restore();
    }};
  return p;
}
function matrixRain(B){
  const cols=Array.from({length:22},(_,i)=>({x:B.x+12+i*(B.w-24)/21, o:rnd(0,1), s:rnd(.6,1.2)}));
  let t=0;
  return {back:true, update(dt){ t+=dt }, draw(x){
    x.font='600 10px ui-monospace, Menlo, monospace';
    for(const c of cols) for(let j=0;j<5;j++){
      const y=B.y+((t*c.s*80+c.o*B.h+j*13)%(B.h+30))-20;
      x.fillStyle=`rgba(124,255,178,${.12+.12*j})`; x.fillText(String.fromCharCode(0x30A0+((c.x*7+j*13+Math.floor(t*6))%90|0)),c.x,y);
    }
  }};
}
function toaster(x0,y0){
  const p={t:0, popped:false,
    update(dt){ this.t+=dt },
    draw(x){
      const pop=this.t>2.4 ? Math.min(1,(this.t-2.4)/.25) : 0;
      const ty=y0-22-pop*26+(pop>=1?Math.min(10,(this.t-2.65)*40):0);
      x.fillStyle=`rgb(${226-60*Math.min(1,this.t/2.4)|0},${180-70*Math.min(1,this.t/2.4)|0},120)`; rr(x,x0-12,ty-14,24,20,4); x.fill();
      x.fillStyle='#C9CED6'; rr(x,x0-22,y0-26,44,26,7); x.fill();
      x.fillStyle='#8A93A5'; x.fillRect(x0-14,y0-26,28,3);
    }};
  return p;
}

/* ---------------- icons ---------------- */
/** A small line icon, centred on (cx, cy), `s` wide. Used by the message card and the placard. */
function drawIcon(x,name,cx,cy,s,col){
  x.save(); x.translate(cx,cy); x.strokeStyle=col; x.fillStyle=col; x.lineWidth=Math.max(1.3,s*.11); x.lineCap='round'; x.lineJoin='round';
  const u=s/2;
  switch(name){
    case 'sun':
      x.beginPath(); x.arc(0,0,u*.42,0,TAU); x.fill();
      for(let i=0;i<8;i++){ const a=i/8*TAU; x.beginPath(); x.moveTo(Math.cos(a)*u*.65,Math.sin(a)*u*.65); x.lineTo(Math.cos(a)*u*.92,Math.sin(a)*u*.92); x.stroke() }
      break;
    case 'check':
      x.beginPath(); x.arc(0,0,u*.85,0,TAU); x.stroke();
      x.beginPath(); x.moveTo(-u*.38,0); x.lineTo(-u*.08,u*.3); x.lineTo(u*.42,-u*.3); x.stroke();
      break;
    case 'pr':
      for(const [px,py] of [[-u*.45,-u*.6],[-u*.45,u*.6],[u*.45,u*.6]]){ x.beginPath(); x.arc(px,py,u*.22,0,TAU); x.stroke() }
      x.beginPath(); x.moveTo(-u*.45,-u*.38); x.lineTo(-u*.45,u*.38); x.stroke();
      x.beginPath(); x.moveTo(u*.45,u*.38); x.lineTo(u*.45,-u*.2); x.quadraticCurveTo(u*.45,-u*.55,u*.05,-u*.55); x.stroke();
      x.beginPath(); x.moveTo(u*.22,-u*.75); x.lineTo(u*.02,-u*.55); x.lineTo(u*.22,-u*.35); x.stroke();
      break;
    case 'timer':
      x.beginPath(); x.arc(0,u*.1,u*.72,0,TAU); x.stroke();
      x.beginPath(); x.moveTo(0,u*.1); x.lineTo(0,-u*.28); x.stroke();
      x.beginPath(); x.moveTo(-u*.22,-u*.88); x.lineTo(u*.22,-u*.88); x.stroke();
      break;
  }
  x.restore();
}

/**
 * A small speech balloon that types a line, then pops before the line is
 * finished — Memo starting a tip and thinking better of it.
 */
function balloon(a,text,popAt){
  let t=0, popped=0;
  return {update(dt){ t+=dt; if(t>popAt && !popped) popped=.001; if(popped){ popped+=dt; if(popped>.35) this.dead=true } }, draw(x){
    const S=a.size, fs=Math.max(10,S*.19), k=Math.min(1,t/.25), pk=popped?1+E.out(Math.min(1,popped/.35))*.25:1, al=popped?1-Math.min(1,popped/.35):1;
    x.save(); x.globalAlpha*=al; x.font=`600 ${fs}px -apple-system, system-ui, sans-serif`;
    // two lines at most, like a comic balloon; the text types itself in
    const words=text.split(' '), lines=['']; for(const w of words){ const tl=lines[lines.length-1], tt=tl?tl+' '+w:w; if(x.measureText(tt).width>S*2.6 && tl) lines.push(w); else lines[lines.length-1]=tt }
    const w=Math.max(...lines.map(l=>x.measureText(l).width))+fs*1.6, h=lines.length*fs*1.3+fs*.9, bx=a.x+S*.35, by=a.y-S*.75-h;
    x.translate(bx,by+h); x.scale(k*pk,k*pk); x.translate(-bx,-(by+h));
    x.fillStyle='#FFFFFF'; rr(x,bx,by,w,h,Math.min(h/2,fs*1.2)); x.fill();
    x.beginPath(); x.moveTo(bx+fs*.7,by+h-1); x.lineTo(bx-fs*.2,by+h+fs*.9); x.lineTo(bx+fs*1.8,by+h-1); x.fill();
    let n=Math.floor(Math.max(0,t-.2)*24); x.fillStyle='#16181E'; x.textBaseline='top';
    lines.forEach((l,i)=>{ const part=l.slice(0,Math.max(0,n)); n-=l.length+1; const caret=n<0 && n>-l.length-2 && Math.floor(t*3)%2 ? '▍' : ''; x.fillText(part+(part.length<l.length?caret:''),bx+fs*.8,by+fs*.45+i*fs*1.3) });
    x.restore();
  }};
}
/** A sheet of lined paper that drifts down onto a surface and stands there, to be clipped. */
function paperSheet(x0,y0,S,st){
  const w=S*1.05, h=S*1.35;
  const p={x:x0, y:y0-S*3, rot:.4, t:0, landed:false, lift:0, gone:0, w, h,
    get top(){ return this.y-h },
    update(dt){
      this.t+=dt;
      if(!this.landed){ this.y=Math.min(y0,this.y+dt*S*2.2); this.x=x0+Math.sin(this.t*3)*S*.4*(1-Math.min(1,this.t/1.4)); this.rot=Math.sin(this.t*3.2)*.35*(1-Math.min(1,this.t/1.4)); if(this.y>=y0){ this.landed=true; this.rot=0; this.x=x0 } }
      if(this.gone){ this.gone+=dt; if(this.gone>.5) this.dead=true }
    },
    draw(x){
      x.save(); x.globalAlpha*=1-Math.min(1,this.gone/.5);
      x.translate(this.x,this.y-this.lift); x.rotate(this.rot);
      x.fillStyle='rgba(0,0,0,.18)'; rr(x,-w/2+3,-h+4,w,h,3); x.fill();
      x.fillStyle='#FFFEF8'; rr(x,-w/2,-h,w,h,3); x.fill();
      x.strokeStyle='rgba(96,165,250,.45)'; x.lineWidth=1; for(let i=1;i<9;i++){ x.beginPath(); x.moveTo(-w/2+4,-h+i*h/9); x.lineTo(w/2-4,-h+i*h/9); x.stroke() }
      x.strokeStyle='rgba(251,117,112,.5)'; x.beginPath(); x.moveTo(-w/2+S*.18,-h+3); x.lineTo(-w/2+S*.18,-3); x.stroke();
      x.restore();
    }};
  return p;
}

/* ---------------- held props, drawn with the actor ---------------- */
const lin=(x,x0,y0,x1,y1,stops)=>{ const g=x.createLinearGradient(x0,y0,x1,y1); stops.forEach(([o,c])=>g.addColorStop(o,c)); return g };
const HELD = {
  book(x,a,h){
    const S=a.size, cx=a.x, cy=a.y+S*.34, w=S*.4, ht=S*.28, flip=(h.t%1.8)<.3 ? (h.t%1.8)/.3 : 0;
    x.fillStyle=lin(x,0,cy-ht,0,cy+ht,[[0,'#B888FA'],[1,'#5B21B6']]); rr(x,cx-w-3,cy-ht/2-2,w*2+6,ht+5,4); x.fill();
    for(const sd of[-1,1]){   // two pages, each curling up a little at the spine
      x.fillStyle=lin(x,cx,0,cx+sd*w,0,[[0,'#E7E5E4'],[.15,'#FFFFFF'],[1,'#F5F5F4']]);
      x.beginPath(); x.moveTo(cx,cy-ht/2+2); x.quadraticCurveTo(cx+sd*w*.5,cy-ht/2-3,cx+sd*w,cy-ht/2); x.lineTo(cx+sd*w,cy+ht/2); x.quadraticCurveTo(cx+sd*w*.5,cy+ht/2-3,cx,cy+ht/2); x.fill();
      x.fillStyle='rgba(60,60,70,.28)'; for(let i=0;i<4;i++) x.fillRect(cx+(sd>0?S*.05:-w+S*.04),cy-ht/2+5+i*S*.055,w-S*.1,1.1);
    }
    if(flip){ const c=Math.cos(flip*Math.PI); x.fillStyle='#FAFAF9'; x.beginPath(); x.moveTo(cx,cy-ht/2+2); x.quadraticCurveTo(cx+w*c*.5,cy-ht/2-8*Math.sin(flip*Math.PI),cx+w*c,cy-ht/2-4*Math.sin(flip*Math.PI)); x.lineTo(cx+w*c,cy+ht/2); x.lineTo(cx,cy+ht/2); x.fill() }
  },
  juggle(x,a,h){
    const S=a.size;
    ['#FB7570','#50ABFB','#D69715'].forEach((c,i)=>{
      const u=((h.t*1.2+i/3)%1), side=Math.floor(h.t*1.2+i/3)%2?1:-1, r=S*.08;
      const bx=a.x+side*S*.45*Math.cos(u*Math.PI), by=a.y-S*.55-Math.sin(u*Math.PI)*S*.6;
      const g=x.createRadialGradient(bx-r*.35,by-r*.35,0,bx,by,r); g.addColorStop(0,rgba(mix(hexRgb(c),WHITE,.5),1)); g.addColorStop(1,c);
      x.fillStyle=g; x.beginPath(); x.arc(bx,by,r,0,TAU); x.fill();
    });
  },
  broom(x,a,h){
    const S=a.size, sw=Math.sin(h.t*7)*.35;
    x.save(); x.translate(a.x+S*.45,a.y-S*.1); x.rotate(.5+sw);
    x.fillStyle=lin(x,-2,0,2,0,[[0,'#B45309'],[1,'#78350F']]); rr(x,-2,-S*.22,4,S*.8,2); x.fill();
    x.fillStyle='#64748B'; x.fillRect(-S*.09,S*.52,S*.18,S*.05);
    x.fillStyle=lin(x,0,S*.56,0,S*.82,[[0,'#FDE68A'],[1,'#D97706']]);
    x.beginPath(); x.moveTo(-S*.1,S*.56); x.lineTo(S*.1,S*.56); x.lineTo(S*.17,S*.82); x.lineTo(-S*.17,S*.82); x.fill();
    x.strokeStyle='rgba(120,53,15,.35)'; x.lineWidth=1; for(let i=-2;i<=2;i++){ x.beginPath(); x.moveTo(i*S*.03,S*.6); x.lineTo(i*S*.055,S*.8); x.stroke() }
    x.restore();
  },
  telescope(x,a){
    const S=a.size;
    x.strokeStyle='#475569'; x.lineWidth=2; x.lineCap='round';
    x.beginPath(); x.moveTo(a.x+S*.55,a.y+S*.12); x.lineTo(a.x+S*.42,a.y+S*.5); x.moveTo(a.x+S*.55,a.y+S*.12); x.lineTo(a.x+S*.7,a.y+S*.5); x.moveTo(a.x+S*.55,a.y+S*.12); x.lineTo(a.x+S*.56,a.y+S*.52); x.stroke();
    x.save(); x.translate(a.x+S*.5,a.y+S*.1); x.rotate(-.7);
    x.fillStyle=lin(x,0,-S*.09,0,S*.09,[[0,'#FDE68A'],[.5,'#D4A72C'],[1,'#8A6A16']]); rr(x,-S*.05,-S*.07,S*.5,S*.14,S*.03); x.fill();
    x.fillStyle=lin(x,0,-S*.11,0,S*.11,[[0,'#E2E8F0'],[1,'#64748B']]); rr(x,S*.42,-S*.1,S*.16,S*.2,S*.04); x.fill();
    x.fillStyle='rgba(180,220,255,.9)'; x.beginPath(); x.ellipse(S*.58,0,S*.025,S*.08,0,0,TAU); x.fill();
    x.restore();
  },
  cloth(x,a,h){
    const S=a.size, w=Math.sin(h.t*14)*S*.05, cx=a.x+S*.42+w, cy=a.y+S*.38;
    x.fillStyle=lin(x,cx-S*.13,cy,cx+S*.13,cy,[[0,'#93C5FD'],[1,'#3B82F6']]);
    x.beginPath(); x.moveTo(cx-S*.13,cy-S*.08); x.quadraticCurveTo(cx,cy-S*.12,cx+S*.13,cy-S*.07); x.lineTo(cx+S*.12,cy+S*.08); x.quadraticCurveTo(cx,cy+S*.04,cx-S*.12,cy+S*.09); x.fill();
  },
  candle(x,a,h){
    const S=a.size, cx=a.x+S*.42, cy=a.y+S*.1;
    x.fillStyle=lin(x,cx-4,0,cx+4,0,[[0,'#FFFFFF'],[1,'#E2DED3']]); rr(x,cx-3.5,cy-S*.05,7,S*.3,2); x.fill();
    x.fillStyle=lin(x,0,cy+S*.24,0,cy+S*.3,[[0,'#D6A75E'],[1,'#8C5A1C']]); rr(x,cx-8,cy+S*.24,16,4,2); x.fill();
    x.strokeStyle='#3F3F46'; x.lineWidth=1; x.beginPath(); x.moveTo(cx,cy-S*.05); x.lineTo(cx,cy-S*.09); x.stroke();
    if(h.lit!==false){
      const f=1+.15*Math.sin(h.t*20), fy=cy-S*.14;
      const g=x.createRadialGradient(cx,fy+3,0,cx,fy,7*f); g.addColorStop(0,'#FFF7D6'); g.addColorStop(.5,'#FFC14D'); g.addColorStop(1,'rgba(255,120,40,0)');
      x.fillStyle=g; x.beginPath(); x.ellipse(cx,fy,4*f,7.5*f,Math.sin(h.t*7)*.1,0,TAU); x.fill();
    }
  },
  marshmallow(x,a,h){
    const S=a.size, k=clamp(h.toast||0,0,1), mx=a.x+S*.8, my=a.y-S*.28;
    x.strokeStyle=lin(x,a.x,0,mx,0,[[0,'#92400E'],[1,'#B45309']]); x.lineWidth=2; x.lineCap='round';
    x.beginPath(); x.moveTo(a.x+S*.2,a.y+S*.2); x.lineTo(mx-S*.04,my+S*.04); x.stroke();
    const top=[255-110*k,250-150*k,240-200*k], side=[235-130*k,226-160*k,212-190*k];
    x.fillStyle=lin(x,0,my-S*.09,0,my+S*.09,[[0,rgba(top,1)],[1,rgba(side,1)]]); rr(x,mx-S*.09,my-S*.08,S*.18,S*.16,S*.05); x.fill();
  },
  mug(x,a,h){
    const S=a.size, cx=a.x+S*.44, cy=a.y+S*.2, w=S*.24, ht=S*.26;
    x.strokeStyle='#E5E7EB'; x.lineWidth=S*.045; x.beginPath(); x.arc(cx+w*.55,cy+S*.01,S*.07,-1.25,1.25); x.stroke();
    x.fillStyle=lin(x,cx-w/2,0,cx+w/2,0,[[0,'#FFFFFF'],[.6,'#F3F4F6'],[1,'#C7CBD3']]); rr(x,cx-w/2,cy-ht/2,w,ht,S*.04); x.fill();
    x.fillStyle='#FB7570'; x.fillRect(cx-w/2,cy-ht*.05,w,S*.035);
    x.fillStyle='#5B2E12'; x.beginPath(); x.ellipse(cx,cy-ht/2+S*.012,w*.42,S*.025,0,0,TAU); x.fill();
    x.strokeStyle='rgba(255,255,255,.6)'; x.lineWidth=1.6;
    for(const o of[-.05,.05]){ x.beginPath(); for(let i=0;i<=10;i++){ const u=i/10; x.lineTo(cx+o*S+Math.sin(u*6+h.t*4+o*40)*3, cy-ht/2-2-u*S*.32) } x.globalAlpha=.8; x.stroke(); x.globalAlpha=1 }
  },
  phone(x,a,h){
    const S=a.size, cx=a.x+S*.36, cy=a.y+S*.26, w=S*.21, ht=S*.36;
    x.fillStyle='#1F2937'; rr(x,cx-w/2,cy-ht/2,w,ht,S*.05); x.fill();
    x.fillStyle=lin(x,0,cy-ht/2,0,cy+ht/2,[[0,'#60A5FA'],[1,'#B888FA']]); rr(x,cx-w/2+2,cy-ht/2+2,w-4,ht-4,S*.04); x.fill();
    x.fillStyle='rgba(255,255,255,.75)';
    for(let i=0;i<3;i++){ const y=cy-ht/2+5+((i*S*.1+h.t*S*.22)%(ht-10)); rr(x,cx-w/2+5,y,w-10,S*.05,2); x.fill() }
  },
  wateringCan(x,a,h){
    const S=a.size, cx=a.x+S*.55, cy=a.y-S*.25;
    x.save(); x.translate(cx,cy); x.rotate(-.5);
    x.fillStyle=lin(x,0,-S*.12,0,S*.1,[[0,'#4ADE80'],[1,'#15803D']]); rr(x,-S*.13,-S*.11,S*.26,S*.2,S*.05); x.fill();
    x.fillStyle='#16A34A'; x.beginPath(); x.moveTo(-S*.12,-S*.02); x.lineTo(-S*.34,-S*.08); x.lineTo(-S*.34,-S*.03); x.lineTo(-S*.12,S*.03); x.fill();
    x.strokeStyle='#15803D'; x.lineWidth=2; x.beginPath(); x.arc(0,-S*.12,S*.08,Math.PI,0); x.stroke();
    x.restore();
    for(let i=0;i<5;i++){ const u=(h.t*1.6+i/5)%1; x.fillStyle=`rgba(125,195,255,${.9*(1-u*.5)})`; x.beginPath(); x.ellipse(cx-S*.34-u*S*.06, cy-S*.02+u*S*.55, 1.3, 2.6,0,0,TAU); x.fill() }
  },
  sunglasses(x,a){
    const S=a.size, cy=a.y-S*.02;
    x.strokeStyle='#0B0D12'; x.lineWidth=2; x.beginPath(); x.moveTo(a.x-S*.07,cy-S*.03); x.quadraticCurveTo(a.x,cy-S*.07,a.x+S*.07,cy-S*.03); x.stroke();
    for(const sd of[-1,1]){
      x.fillStyle=lin(x,0,cy-S*.09,0,cy+S*.1,[[0,'#3B3F4A'],[1,'#0B0D12']]); rr(x,a.x+sd*S*.21-S*.14,cy-S*.09,S*.28,S*.18,S*.07); x.fill();
      x.fillStyle='rgba(255,255,255,.35)'; x.beginPath(); x.moveTo(a.x+sd*S*.21-S*.09,cy-S*.06); x.lineTo(a.x+sd*S*.21-S*.02,cy-S*.06); x.lineTo(a.x+sd*S*.21-S*.08,cy+S*.04); x.closePath(); x.fill();
    }
  },
  /** An event placard: the event's icon and its count, raised high on the way over, lowered on arrival. */
  placard(x,a,h){
    const S=a.size, ev=h.ev||{}, raise=h.raise==null?1:h.raise, cx=a.x+S*.62, cy=a.y-S*(.25+.42*raise)+Math.sin(h.t*6)*S*.02*raise;
    const w=S*.92, ht=S*.46, col=hexRgb(ev.accent||'#50ABFB');
    x.fillStyle=lin(x,cx-2,0,cx+2,0,[[0,'#B45309'],[1,'#78350F']]); rr(x,cx-2,cy+ht*.3,4,S*.8,2); x.fill();
    x.save(); x.translate(cx,cy); x.rotate(Math.sin(h.t*3)*.05*raise);
    x.fillStyle='#0B0D12'; rr(x,-w/2-2,-ht/2-2,w+4,ht+4,S*.12); x.fill();
    x.fillStyle=lin(x,0,-ht/2,0,ht/2,[[0,rgba(mix(col,WHITE,.25),1)],[1,rgba(col,1)]]); rr(x,-w/2,-ht/2,w,ht,S*.1); x.fill();
    x.fillStyle='rgba(255,255,255,.22)'; rr(x,-w/2+2,-ht/2+2,w-4,ht*.35,S*.08); x.fill();
    const ink=(.2126*col[0]+.7152*col[1]+.0722*col[2])/255>.6 ? '#14161C' : '#FFFFFF';
    drawIcon(x,ev.icon||'check',-w*.2,0,ht*.62,ink);
    x.fillStyle=ink; x.font=`800 ${ht*.6}px -apple-system, system-ui, sans-serif`; x.textAlign='center'; x.textBaseline='middle';
    x.fillText(ev.count!=null?String(ev.count):'!',w*.2,ht*.04);
    x.restore();
  },
  envelope(x,a,h){
    const S=a.size, raise=h.raise==null?1:h.raise, cx=a.x+S*.5, cy=a.y+S*.12-S*.35*raise, w=S*.42, ht=S*.28, col=(h.ev&&h.ev.accent)||'#14C37C';
    x.save(); x.translate(cx,cy); x.rotate(-.12+Math.sin(h.t*5)*.05*raise);
    x.fillStyle=lin(x,0,-ht/2,0,ht/2,[[0,'#FFFFFF'],[1,'#E5E7EB']]); rr(x,-w/2,-ht/2,w,ht,3); x.fill();
    x.strokeStyle='rgba(0,0,0,.18)'; x.lineWidth=1; x.beginPath(); x.moveTo(-w/2+2,-ht/2+2); x.lineTo(0,ht*.08); x.lineTo(w/2-2,-ht/2+2); x.stroke();
    x.fillStyle=col; x.beginPath(); x.arc(0,ht*.06,S*.05,0,TAU); x.fill();
    x.restore();
  },
  stopwatch(x,a,h){
    const S=a.size, raise=h.raise==null?1:h.raise, cx=a.x+S*.5, cy=a.y+S*.1-S*.35*raise, r=S*.16;
    x.fillStyle='#CBD5E1'; rr(x,cx-S*.04,cy-r-S*.07,S*.08,S*.06,2); x.fill();
    x.fillStyle=lin(x,0,cy-r,0,cy+r,[[0,'#F1F5F9'],[1,'#94A3B8']]); x.beginPath(); x.arc(cx,cy,r,0,TAU); x.fill();
    x.fillStyle='#FFFFFF'; x.beginPath(); x.arc(cx,cy,r*.78,0,TAU); x.fill();
    x.strokeStyle='#EE74B3'; x.lineWidth=2; x.lineCap='round'; const ang=-Math.PI/2+h.t*2.4;
    x.beginPath(); x.moveTo(cx,cy); x.lineTo(cx+Math.cos(ang)*r*.62,cy+Math.sin(ang)*r*.62); x.stroke();
  },
};
HELD.sign=HELD.placard;

/* ---------------- shared helpers for scripts ---------------- */
/** A random spot on a surface, as the centre a buddy standing there would have. */
const spotOn = (a,L,margin) => ({x:rnd(L.x0+margin, Math.max(L.x0+margin, L.x1-margin)), y:a.stand(L.y)});
/** Up from below the bottom edge of the stage area the actor is in. */
function* rise(a,st,{T=4,stars=true,emote='shine'}={}){
  const B=st.bounds(a.x,a.y);
  for(let t=0;t<.35;){ t+=yield; a.alpha=1-Math.min(1,t/.35) }
  a.x=rnd(B.x+B.w*.3,B.x+B.w*.7); a.y=B.y+B.h+a.size*.9; a.alpha=1;
  if(stars) addProp(twinkles({x:B.x,y:B.y,w:B.w,h:B.h*.55},16,T+2.5));
  const y0=a.y, y1=B.y+B.h*(st.kind==='island'?.55:.42);
  for(let t=0;t<T;){ t+=yield; a.y=lerp(y0,y1,E.out(Math.min(1,t/T))) }
  a.emote(emote);
}
/** Chases a moving target for a while: hops or glides a short step at a time. */
function* chase(a,st,target,dur,near){
  for(let t=0;t<dur;){
    const p=target(); if(!p) break;
    const d=Math.hypot(p.x-a.x,p.y-a.y); if(d<near) return true;
    const k=Math.min(1,(a.style==='hop'?110:120)/d), q={x:a.x+(p.x-a.x)*k, y:a.y+(p.y-a.y)*k};
    if(a.style==='hop') q.y=a.stand(st.ground(q.x, Math.min(p.y,q.y)-a.size));
    const t0=NOW(); yield* a.go(q.x,q.y,{speed:300}); t+=(NOW()-t0)/1000+.016;
  }
  return false;
}

/* ---------------- scenes every buddy plays, each in its own way ---------------- */
const SHARED = {
  peek: {label:'peek', *run(a,st){
    const L=st.ledge(), p=spotOn(a,L,a.size*.6);
    yield* a.exit(st); yield* a.go(p.x,p.y);
    a.behind=L.win||null;
    yield* a.glide(p.x, L.y+a.size*.8, {speed:220, noTilt:true});     // ducks behind
    yield* a.wait(.8); a.lookAt(()=>st.cursor());
    yield* a.glide(p.x, L.y-a.size*.08, {speed:90, noTilt:true});     // peeks over the edge
    a.emote('wink'); yield* a.wait(1.3);
    yield* a.glide(p.x, L.y+a.size*.8, {speed:500, noTilt:true});     // hides
    yield* a.wait(.5);
    yield* a.glide(p.x, p.y, {speed:420, noTilt:true}); a.behind=null; a.land(1);
    a.emote('laugh'); yield* a.wait(1.2); a.lookAt(null);
    yield* a.home(st);
  }},
  nap: {label:'nap', *run(a,st){
    const L=st.ledge(), p=spotOn(a,L,a.size*.6);
    yield* a.exit(st); yield* a.go(p.x,p.y);
    a.setState('sleeping'); yield* a.wait(4);
    a.setState('idle'); a.emote('surprised'); yield* a.wait(.9);
    a.emote('yawn'); yield* a.wait(2);
    yield* a.home(st);
  }},
  chase: {label:'chase the pointer', *run(a,st){
    yield* a.exit(st); a.lookAt(()=>st.cursor());
    const caught=yield* chase(a,st,()=>{ const c=st.cursor(); return a.style==='hop' ? {x:c.x, y:a.stand(st.ground(c.x,c.y))} : {x:c.x, y:c.y+a.size*.3} }, 6, a.size*.7);
    a.emote(caught?'happy':'yawn'); yield* a.wait(caught?1.3:2);
    a.lookAt(null); yield* a.home(st);
  }},
  dock: {label:'Dock trampoline', *run(a,st){
    const D=st.dock(), p=spotOn(a,D,a.size);
    yield* a.exit(st); yield* a.go(p.x,p.y);
    for(const h of[1,1.2,1.7]) yield* a.bounce(h);
    a.emote('laugh'); yield* a.wait(1.4);
    yield* a.home(st);
  }},
  visit: {label:'visit the other display', *run(a,st){
    yield* a.exit(st);
    const here=st.displayAt(a.x,a.y), there=st.other(here), p=st.point(there);
    yield* a.go(p.x, a.style==='hop' ? a.stand(st.ground(p.x,p.y)) : p.y);
    a.lookAt({x:a.x-300,y:a.y}); yield* a.wait(.8); a.lookAt({x:a.x+300,y:a.y}); yield* a.wait(.8); a.lookAt(null);
    a.bot.wave(); a.emote('happy'); yield* a.wait(1.5);
    yield* a.home(st);
  }},
};

/* ---------------- island idle life: caught doing something small ---------------- */
const IDLE = {
  read:   {label:'read', *run(a,st){ a.hold('book'); a.lookAt({x:a.x,y:a.y+200}); yield* a.wait(5.5); a.hold(null); a.lookAt(null); a.emote('happy'); yield* a.wait(1) }},
  juggle: {label:'juggle', *run(a,st){ a.hold('juggle'); a.lookAt({x:a.x,y:a.y-300}); yield* a.wait(4.5); a.hold(null); a.lookAt(null); a.emote('proud'); yield* a.wait(1.4) }},
  sweep:  {label:'sweep', *run(a,st){
    a.hold('broom'); const L=st.floor();
    for(const dx of[-70,70,-40]){ yield* a.go(clamp(a.x+dx,L.x0,L.x1), a.y, {glide:true, speed:70}); addProp(puff(a.x+a.size*.6,L.y-4)); addProp(puff(a.x+a.size*.5,L.y-6)) }
    a.hold(null); a.emote('proud'); yield* a.wait(1.2);
  }},
};

/* ---------------- each buddy's own scenes ---------------- */
const SIG = {
  luna: {
    desktop: {
      moonrise: {label:'moonrise', *run(a,st){ yield* a.exit(st); yield* rise(a,st,{T:4.2}); yield* a.wait(2); yield* a.home(st) }},
      stargaze: {label:'stargaze', *run(a,st){
        const L=st.ledge(), p=spotOn(a,L,a.size);
        yield* a.exit(st); yield* a.go(p.x,p.y);
        a.hold('telescope'); a.lookAt({x:a.x+400,y:a.y-400}); yield* a.wait(1.6);
        const B=st.bounds(a.x,a.y); addProp(shootingStar(B.x+B.w*.15,B.y+30,B.x+B.w*.75,B.y+B.h*.3,1.1));
        yield* a.wait(.6); a.emote('surprised'); yield* a.wait(1.1); a.emote('love'); yield* a.wait(1.8);
        a.hold(null); a.lookAt(null); yield* a.home(st);
      }},
    },
    island: {stars: {label:'count stars', *run(a,st){
      const c=addProp(countStars(st.bounds(),6,.7)); let seen=0;
      for(let t=0;t<5;){ t+=yield; if(c.stars.length>seen){ seen=c.stars.length; const s=c.stars[seen-1]; a.lookAt(s); a.bot.anim('pitch',[[-.2,120,E.out],[0,200,E.out]]) } }
      a.lookAt(null); a.emote('happy'); yield* a.wait(1.2); c.dead=true;
    }}},
  },
  buddy: {
    desktop: {
      polish: {label:'polish a window', *run(a,st){
        const L=st.longestLedge(), x0=L.x0+a.size*.6, x1=Math.min(L.x1-a.size*.6, x0+300);
        yield* a.exit(st); yield* a.go(x0, a.stand(L.y));
        a.hold('cloth'); a.lookAt({x:a.x+100,y:a.y+120});
        for(let t=0,s=0;t<2.6;){ const dt=yield; t+=dt; a.x=lerp(x0,x1,E.inOut(Math.min(1,t/2.6))); if((s-=dt)<=0){ addProp(sparkle(a.x-a.size*.3,L.y-3)); s=.1 } }
        a.hold(null); a.lookAt(null); a.emote('proud'); yield* a.wait(1.2); yield* a.home(st);
      }},
      scan: {label:'scan the screen', *run(a,st){
        yield* a.exit(st);
        const B=st.bounds(a.x,a.y); yield* a.go(B.x+B.w/2, B.y+Math.min(110,B.h*.3));
        a.lookAt({x:a.x,y:a.y+500}); addProp(scanLine(B,2.6,'#7CC4FF')); yield* a.wait(2.8);
        a.lookAt(null); a.emote('beep'); yield* a.wait(1.4); yield* a.home(st);
      }},
    },
    island: {defrag: {label:'defrag', *run(a,st){
      const b=addProp(blocks(a.x+a.size*.7, a.y-a.size*.4)); a.lookAt({x:a.x+200,y:a.y});
      yield* a.wait(3.6); a.lookAt(null); a.emote('beep'); yield* a.wait(1.2); b.dead=true;
    }}},
  },
  ghost: {
    desktop: {
      haunt: {label:'haunt a window', *run(a,st){
        yield* a.exit(st);
        const W=st.cover();
        if(W){
          const y=W.y+Math.min(W.h*.45,180);
          yield* a.go(W.x-a.size*.9,y); a.behind=W;
          yield* a.glide(W.x+W.w+a.size*.9,y,{speed:150}); a.behind=null;
        } else {
          const B=st.bounds(a.x,a.y), y=a.y;
          yield* a.glide(B.x-a.size,y,{speed:150}); a.x=B.x+B.w+a.size; yield* a.glide(B.x+B.w-a.size*1.2,y,{speed:150});
        }
        a.emote('laugh'); yield* a.wait(1.2); yield* a.home(st);
      }},
      boo: {label:'boo the pointer', *run(a,st){
        yield* a.exit(st);
        const c=st.cursor(); a.alpha=.35;
        yield* a.go(c.x-a.size*1.3, c.y, {speed:120});
        yield* a.wait(.4); a.alpha=1; a.lookAt(()=>st.cursor()); a.emote('boo'); yield* a.wait(1.6);
        a.emote('laugh'); yield* a.wait(1); a.lookAt(null); yield* a.home(st);
      }},
    },
    island: {candle: {label:'candle', *run(a,st){
      a.hold('candle'); yield* a.wait(3);
      a.held.lit=false; addProp(puff(a.x+a.size*.42,a.y-a.size*.1)); a.emote('vanish'); yield* a.wait(2.4); a.hold(null);
    }}},
  },
  cat: {
    desktop: {
      knock: {label:'knock it off', *run(a,st){
        const L=st.longestLedge(), px=L.x1-a.size*.45, pen=addProp(pencil(px,L.y,st));
        yield* a.exit(st); yield* a.go(px-a.size*1.1, a.stand(L.y));
        a.lookAt(pen); yield* a.wait(.9); a.lookAt(()=>st.cursor()); yield* a.wait(1);   // eye contact first
        a.lookAt(pen); yield* a.go(px-a.size*.6, a.stand(L.y),{glide:true,speed:120});
        pen.push(170); a.emote('happy'); yield* a.wait(1.6);
        a.emote('laugh'); yield* a.wait(1); a.lookAt(null); yield* a.home(st);
      }},
      yarn: {label:'yarn ball', *run(a,st){
        const L=st.longestLedge();
        yield* a.exit(st);
        const y=addProp(yarn(L.x0+a.size*.4, L.y, 260, st)); a.lookAt(y);
        yield* chase(a,st,()=>({x:y.x-a.size*.55, y:a.stand(st.ground(y.x,y.y-1))}),6,a.size*.35);
        a.emote('purr'); yield* a.wait(2.2); a.lookAt(null); yield* a.home(st);
      }},
    },
    island: {mouse: {label:'toy mouse', *run(a,st){
      const m=addProp(toyMouse(st.bounds(),st.floor().y)); a.lookAt(m);
      for(let i=0;i<2;i++){ yield* a.go(m.x-a.size*.5, a.y); yield* a.bounce(.8) }
      a.emote('purr'); yield* a.wait(2.2); a.lookAt(null); m.dead=true;
    }}},
  },
  sol: {
    desktop: {
      sunrise: {label:'sunrise', *run(a,st){ yield* a.exit(st); yield* rise(a,st,{T:2.4,stars:false,emote:'shine'}); yield* a.wait(1.8); a.emote('happy'); yield* a.wait(1); yield* a.home(st) }},
      roll: {label:'roll off a window', *run(a,st){
        const L=st.longestLedge();
        yield* a.exit(st); yield* a.go(L.x0+a.size*.6, a.stand(L.y));
        let v=0;
        while(a.x<L.x1+a.size*.1){ const dt=yield; v=Math.min(260,v+400*dt); a.x+=v*dt; a.rot+=v*dt/(a.size*.5) }
        a.vx=v; yield* a.fall(); a.rot=0;
        a.emote('confused'); yield* a.wait(1.6); yield* a.home(st);
      }},
    },
    island: {cool: {label:'sunglasses', *run(a,st){ a.hold('sunglasses'); a.emote('proud'); yield* a.wait(3.2); a.hold(null); yield* a.wait(.6) }}},
  },
  owl: {
    desktop: {
      perch: {label:'perch', *run(a,st){
        const L=st.ledge();
        yield* a.exit(st); yield* a.go(L.x1-a.size*.5, a.stand(L.y));
        a.emote('headturn'); yield* a.wait(2.6);
        a.bot.emitAt('txt',1,{x:.6,y:-.85,vx:.1,vy:-.2,life:1.3,ch:'hoo'}); yield* a.wait(1.2);
        yield* a.home(st);
      }},
      swoop: {label:'swoop at the pointer', *run(a,st){
        yield* a.exit(st);
        const c=st.cursor(), s=st.clampIn({x:c.x-260,y:c.y-200});
        yield* a.go(s.x,s.y); a.lookAt(()=>st.cursor()); yield* a.wait(.5);
        const e=st.clampIn({x:c.x+260,y:c.y-160}), T=1.1;
        for(let t=0,flap=0;t<T;){ const dt=yield; t+=dt; const u=Math.min(1,t/T);
          a.x=(1-u)*(1-u)*s.x+2*u*(1-u)*c.x+u*u*e.x; a.y=(1-u)*(1-u)*s.y+2*u*(1-u)*(c.y+a.size*.6)+u*u*e.y;
          if((flap-=dt)<=0){ a.bot.wave(); flap=.3 } }
        a.emote('laugh'); yield* a.wait(1.2); a.lookAt(null); yield* a.home(st);
      }},
    },
    island: {watch: {label:'night watch', *run(a,st){
      a.lookAt({x:a.x-300,y:a.y}); yield* a.wait(1); a.lookAt({x:a.x+300,y:a.y}); yield* a.wait(1); a.lookAt(null);
      a.emote('headturn'); yield* a.wait(2.6);
    }}},
  },
  flame: {
    desktop: {
      marshmallow: {label:'roast a marshmallow', *run(a,st){
        const L=st.ledge(), p=spotOn(a,L,a.size);
        yield* a.exit(st); yield* a.go(p.x,p.y);
        a.hold('marshmallow',{toast:0}); a.lookAt({x:a.x+200,y:a.y-120});
        for(let t=0;t<4;){ t+=yield; a.held.toast=t/4 }
        a.emote('happy'); yield* a.wait(.8); a.hold(null); a.lookAt(null); a.emote('love'); yield* a.wait(1.6);
        yield* a.home(st);
      }},
      sparks: {label:'light up the Dock', *run(a,st){
        const D=st.dock();
        yield* a.exit(st);
        for(let i=0;i<5;i++){ const x=lerp(D.x0,D.x1,i/4); yield* a.go(x, a.stand(D.y)-a.size*.25, {speed:320}); for(let k=0;k<6;k++) addProp(emberSpark(x+rnd(-8,8),D.y+18)); yield* a.wait(.2) }
        a.emote('proud'); yield* a.wait(1.2); yield* a.home(st);
      }},
    },
    island: {toast: {label:'toast', *run(a,st){
      const T=addProp(toaster(a.x+a.size*.9, st.floor().y)); a.lookAt({x:a.x+200,y:a.y});
      yield* a.wait(2.6); a.emote('surprised'); yield* a.wait(.8); a.emote('happy'); yield* a.wait(1.2); a.lookAt(null); T.dead=true;
    }}},
  },
  cactus: {
    desktop: {
      rain: {label:'rain cloud', *run(a,st){
        const L=st.ledge(), p=spotOn(a,L,a.size);
        yield* a.exit(st); yield* a.go(p.x,p.y);
        const c=addProp(cloud(a)); a.lookAt({x:a.x,y:a.y-300}); yield* a.wait(2.6);
        a.emote('bloom'); yield* a.wait(2.2); c.leave(); a.lookAt(null); yield* a.wait(.6);
        a.emote('happy'); yield* a.wait(.8); yield* a.home(st);
      }},
      sunbathe: {label:'sunbathe', *run(a,st){
        const L=st.ledge(), p=spotOn(a,L,a.size), s=addProp(sunspot(p.x,L.y));
        yield* a.exit(st); yield* a.go(p.x,p.y);
        yield* a.wait(.5); a.emote('grow'); yield* a.wait(2); a.emote('happy'); yield* a.wait(1.2);
        s.fade(); yield* a.home(st);
      }},
    },
    island: {water: {label:'watering can', *run(a,st){ a.hold('wateringCan'); yield* a.wait(2); a.emote('bloom'); yield* a.wait(2.2); a.hold(null) }}},
  },
  terminal: {
    desktop: {
      hack: {label:'hack', *run(a,st){
        yield* a.exit(st);
        const p=st.point(st.displayAt(a.x,a.y),.25,.4); yield* a.go(p.x, a.stand(st.ground(p.x,p.y)));
        const t=addProp(miniTerm(a.x+a.size*1.6, a.y-a.size*.9, ['$ make coffee','brewing…','done ✓']));
        a.emote('type'); a.lookAt({x:a.x+200,y:a.y-100}); yield* a.wait(3.2);
        a.emote('proud'); yield* a.wait(1); t.close(); a.lookAt(null); yield* a.wait(.3); yield* a.home(st);
      }},
      dvd: {label:'screensaver', *run(a,st){
        yield* a.exit(st);
        const B=st.bounds(a.x,a.y), cols=['#50ABFB','#EE74B3','#14C37C','#D69715','#B888FA'];
        let vx=240*(Math.random()<.5?-1:1), vy=170, ci=0;
        a.bot.brand='pick'; VIEW.swatch=hexRgb(cols[0]);
        const h=a.size*.55;
        for(let t=0;t<7;){
          const dt=yield; t+=dt; a.x+=vx*dt; a.y+=vy*dt; let hit=0;
          if(a.x<B.x+h){ a.x=B.x+h; vx=Math.abs(vx); hit++ } if(a.x>B.x+B.w-h){ a.x=B.x+B.w-h; vx=-Math.abs(vx); hit++ }
          if(a.y<B.y+h){ a.y=B.y+h; vy=Math.abs(vy); hit++ } if(a.y>B.y+B.h-h){ a.y=B.y+B.h-h; vy=-Math.abs(vy); hit++ }
          if(hit){ VIEW.swatch=hexRgb(cols[++ci%cols.length]) }
          if(hit>1){ a.emote('laugh'); addProp(twinkles({x:a.x-60,y:a.y-60,w:120,h:120},8,1.2)) }
        }
        a.bot.brand='own'; VIEW.swatch=null; yield* a.home(st);
      }},
    },
    island: {matrix: {label:'matrix', *run(a,st){ const m=addProp(matrixRain(st.bounds())); a.emote('type'); yield* a.wait(3.8); m.dead=true }}},
  },
  clip: {
    desktop: {
      tip: {label:'“It looks like you’re…”', *run(a,st){
        yield* a.exit(st);
        const c=st.cursor(), p=st.clampIn({x:c.x+a.size*1.6, y:c.y});
        yield* a.go(p.x, a.stand(st.ground(p.x,p.y)));
        a.lookAt(()=>st.cursor()); a.emote('tap'); yield* a.wait(1.1);
        addProp(balloon(a,'It looks like you’re writing code. Would you like',2.4));   // …and it stops itself
        yield* a.wait(2.6);
        a.emote('reshape'); a.bot.emitAt('txt',1,{x:.6,y:-.75,vx:.15,vy:-.2,life:1.4,ch:'never mind'}); yield* a.wait(1.8);
        a.emote('laugh'); yield* a.wait(1); a.lookAt(null); yield* a.home(st);
      }},
      paper: {label:'clip a sheet of paper', *run(a,st){
        const L=st.longestLedge(), x=clamp(lerp(L.x0,L.x1,.5),L.x0+a.size,L.x1-a.size);
        yield* a.exit(st);
        const sheet=addProp(paperSheet(x,L.y,a.size,st)); a.lookAt(sheet);
        yield* a.go(x-a.size*1.3, a.stand(L.y));
        for(let t=0;!sheet.landed && t<4;) t+=yield;
        a.emote('surprised'); yield* a.wait(.5);
        // up onto the top edge: half the clip over the page, as a clip sits
        yield* a.hop(x, sheet.top+a.size*.05);
        sheet.lift=a.size*.04; a.emote('proud'); yield* a.wait(1.8);
        a.bot.wave(); yield* a.wait(1); sheet.lift=0;
        yield* a.hop(x+a.size*1.3, a.stand(L.y)); sheet.gone=.001; a.lookAt(null);
        yield* a.wait(.5); yield* a.home(st);
      }},
    },
    island: {shapes: {label:'bend into shapes', *run(a,st){
      for(const [pose,emote] of [['heart','love'],['q','confused']]){ a.bot.mem.pose=pose; a.emote(emote); yield* a.wait(1.8); a.bot.mem.pose=null; yield* a.wait(.8) }
      a.emote('proud'); yield* a.wait(1);
    }}},
  },
  orc: {
    desktop: {
      march: {label:'march', *run(a,st){
        const L=st.longestLedge(), legs=4;
        yield* a.exit(st); yield* a.go(L.x0+a.size*.5, a.stand(L.y));
        for(let i=1;i<=legs;i++){
          yield* a.go(L.x0+(L.x1-L.x0)*i/legs-(i===legs?a.size*.5:0), a.stand(L.y), {speed:90});
          addProp(puff(a.x-a.size*.3, L.y-4));
        }
        a.emote('proud'); yield* a.wait(1.2); yield* a.home(st);
      }},
      campfire: {label:'campfire', *run(a,st){
        const F=st.floor(), fire=addProp(campfire(F.x0+a.size*1.2, F.y, a.size));
        yield* a.exit(st); yield* a.go(fire.x+a.size*.9, a.stand(F.y)); a.lookAt(fire);
        a.bot.anim('sy',[[.9,300,E.out]]); yield* a.wait(3); a.emote('happy'); yield* a.wait(1.2);
        a.bot.anim('sy',[[1,300,E.out]]); fire.dead=true; a.lookAt(null); yield* a.home(st);
      }},
    },
    island: {pushups: {label:'push-ups', *run(a,st){
      for(let i=0;i<4;i++){ a.bot.anim('sy',[[.72,250,E.inOut],[1,250,E.inOut]]); a.bot.anim('sx',[[1.14,250,E.inOut],[1,250,E.inOut]]); yield* a.wait(.5); yield* a.bounce(.1) }
      a.emote('flex'); yield* a.wait(1.8);
    }}},
  },
  kai: {
    desktop: {
      coffee: {label:'coffee break', *run(a,st){
        const L=st.ledge(), p=spotOn(a,L,a.size);
        yield* a.exit(st); a.hold('mug'); yield* a.go(p.x,p.y);
        for(let i=0;i<3;i++){ a.bot.anim('pitch',[[.25,250,E.out],[.25,350,E.lin],[0,300,E.inOut]]); yield* a.wait(1.1) }
        a.bot.emitAt('txt',1,{x:.6,y:-.75,vx:.1,vy:-.2,life:1.2,ch:'ahh'}); a.emote('happy'); yield* a.wait(1.2);
        a.hold(null); yield* a.home(st);
      }},
      wind: {label:'gust of wind', *run(a,st){
        const L=st.longestLedge();
        yield* a.exit(st); yield* a.go(L.x0+a.size*.8, a.stand(L.y));
        addProp(wind(st.bounds(a.x,a.y),3.8)); yield* a.wait(.6);
        a.bot.mem.wigOff=true; const w=addProp(wigProp(a.x,a.y-a.size*.35,a.size,st));
        a.emote('surprised'); a.lookAt(w); yield* a.wait(.9);
        yield* chase(a,st,()=>w.landed?{x:w.x,y:a.stand(st.ground(w.x,w.y-1))}:{x:w.x,y:a.stand(st.ground(w.x,a.y-a.size))},7,a.size*.4);
        w.dead=true; a.bot.mem.wigOff=false; a.lookAt(null);
        a.emote('glasses'); yield* a.wait(1.6); yield* a.home(st);
      }},
    },
    island: {phone: {label:'phone', *run(a,st){ a.hold('phone'); a.lookAt({x:a.x+100,y:a.y+200}); yield* a.wait(1.6); a.emote('laugh'); yield* a.wait(1.8); a.hold(null); a.lookAt(null) }}},
  },
};

/* ---------------- event scenes: they bring a message ---------------- */
/*
  The only scenes that carry a message. The buddy walks over to the
  pointer holding a prop (a placard, an envelope, a stopwatch), lowers it, and
  a message card opens beside it: the source, the message typing itself in,
  two answers, and a countdown that pauses while the pointer is on the card.
*/
const EVENTS = {
  morning:    {label:'Morning hello',  source:'Good morning', icon:'sun',   accent:'#D69715', emote:'yawn', then:'happy',
               text:'Morning! 3 reviews and 1 failing check are waiting from yesterday.', actions:['Show me','Later']},
  taskdone:   {label:'Long task done', source:'Claude Code',  icon:'check', accent:'#14C37C', emote:'proud', prop:'envelope',
               text:'Finished “Refactor the auth flow” in 14 min. All tests pass.', actions:['Open session','Dismiss']},
  github:     {label:'GitHub waiting', source:'GitHub',       icon:'pr',    accent:'#B888FA', emote:'surprised', prop:'placard', count:3,
               text:'3 pull requests are waiting for your review — the oldest since yesterday.', actions:['Review','Later']},
  focusbreak: {label:'Focus break',    source:'Focus',        icon:'timer', accent:'#EE74B3', emote:'dance', prop:'stopwatch',
               text:'25 minutes of focus, done. Stretch for 5?', actions:['Start break','Skip']},
};
/** How long a message stays when nobody answers (seconds). */
const CARD_LIFE = 7;
function* eventScene(a,st,ev){
  yield* a.exit(st);
  if(ev.prop) a.hold(ev.prop,{ev, raise:1});
  const c=st.cursor(), side=c.x>a.x?-1:1, p=st.clampIn({x:c.x+side*a.size*1.6, y:c.y});
  yield* a.go(p.x, a.style==='hop' ? a.stand(st.ground(p.x,p.y)) : p.y);
  a.lookAt(()=>st.cursor()); a.emote(ev.emote);
  // lowers the prop, then hands it over: it fades as the card opens in its place
  if(a.held) for(let t=0;t<.35;){ t+=yield; a.held.raise=1-E.inOut(Math.min(1,t/.35)) }
  if(a.held) for(let t=0;t<.25;){ t+=yield; a.held.alpha=1-Math.min(1,t/.25) }
  a.hold(null);
  a.card={ev, t:0, life:CARD_LIFE, hover:false, done:null, closing:0};
  for(let thenSaid=false; !a.card.done;){
    const dt=yield;
    if(!a.card.hover) a.card.t+=dt;
    if(ev.then && !thenSaid && a.card.t>1.6){ a.emote(ev.then); thenSaid=true }
    if(a.card.t>a.card.life) a.card.done='timeout';
  }
  const choice=a.card.done;
  for(;a.card.closing<.25;) a.card.closing+=yield;
  a.card=null; a.hold(null);
  a.emote(choice===ev.actions[0] ? 'happy' : choice==='timeout' ? 'yawn' : 'wink');
  if(choice===ev.actions[0]) a.bot.wave();
  yield* a.wait(1); a.lookAt(null);
  yield* a.home(st);
}

/** Every desktop scene a buddy can play: the shared ones, then its own. */
const desktopScenes = key => ({...SHARED, ...SIG[key].desktop});
const idleScenes = key => ({...IDLE, ...SIG[key].island});

/** Island idle life: in once, then one small thing after another until the island closes. */
function* idleLife(a,st){
  yield* a.exit(st);
  for(;;){
    const pool=Object.values(idleScenes(a.key)), sc=pick(pool), L=st.floor();
    yield* a.go(rnd(L.x0+40,L.x1-40), a.stand(L.y));
    yield* sc.run(a,st);
    yield* a.wait(rnd(.8,1.6));
  }
}

/* ---------------- the director: what runs, when, and where ---------------- */
const RANDOM = {off:null, demo:[8,14], normal:[20*60,40*60]};
const Director = {
  actor:null, run:null, interrupt:null, queue:[], log:[],
  desktop:new DesktopStage(), island:new IslandStage(),
  guards:{focus:false, approval:false, sharing:false, fullscreen:false, typing:false},
  typingUntil:0, mode:'demo', nextAt:0,

  setCharacter(key){ this.stopNow(); this.actor=new Actor(key); this.schedule() },
  note(s){ this.log.unshift(new Date().toLocaleTimeString([], {hour:'2-digit',minute:'2-digit',second:'2-digit'})+'  '+s); this.log.length=Math.min(this.log.length,8) },
  typing(){ return this.guards.typing || NOW()<this.typingUntil },
  /** Why nothing may come out at all right now, if anything. */
  heldBy(){ const g=this.guards; return g.focus?'a focus session':g.approval?'a pending approval':g.sharing?'screen sharing':null },
  /** Why a desktop scene has to play in the island instead, if anything. */
  insideBecause(){ return this.guards.fullscreen?'a full-screen app':this.typing()?'typing':null },
  schedule(){ const r=RANDOM[this.mode]; this.nextAt=r ? NOW()+rnd(r[0],r[1])*1000 : 0 },

  /** kind: 'desktop' | 'idle' (one island idle scene) | 'event'. */
  play(kind,name,why='on demand'){
    const a=this.actor, label=this.labelOf(kind,name);
    const held=this.heldBy();
    if(held){
      if(kind==='event'){ if(!this.queue.includes(name)) this.queue.push(name); this.note(`held ${label}: ${held}`) }
      else this.note(`skipped ${label}: ${held}`);
      return;
    }
    if(this.run) this.stopNow();
    let st=this.desktop, where='desktop';
    const inside=this.insideBecause();
    if(kind==='idle' || inside){ st=this.island; where=kind==='idle' ? 'island' : `island (${inside})` }
    a.stage=st;
    const gen = kind==='event' ? eventScene(a,st,EVENTS[name])
              : kind==='idle'  ? (function*(){ yield* a.exit(st); yield* idleScenes(a.key)[name].run(a,st); yield* a.home(st) })()
              : desktopScenes(a.key)[name].run(a,st);
    this.run={gen, kind, name, stage:st, label};
    this.note(`${why}: ${CHARS[a.key].name} · ${label} — ${where}`);
  },
  labelOf(kind,name){
    if(kind==='event') return EVENTS[name].label;
    const k=this.actor.key, s=kind==='idle' ? idleScenes(k)[name] : desktopScenes(k)[name];
    return s ? s.label : name;
  },
  /** Ends the scene: the actor walks home, quickly. */
  cancel(reason){
    if(!this.run || !this.actor.out) { this.stopNow(); return }
    const a=this.actor, st=this.run.stage; this.cleanup();
    this.run={gen:a.home(st,true), kind:'home', name:'home', stage:st, label:'going home'};
    this.interrupt=null; if(reason) this.note(`back home: ${reason}`);
  },
  /** Ends the scene at once: the actor is simply home. */
  stopNow(){
    this.run=null; this.interrupt=null; this.cleanup();
    if(this.actor) this.actor.snapHome();
    if(!ISLAND.idle) ISLAND.want=false;
  },
  cleanup(){
    PROPS.length=0;
    const a=this.actor; if(!a) return;
    a.held=null; a.bubble=null; a.card=null; a.behind=null; a.alpha=1; a.rot=0; a.look=null;
    a.bot.mem.wigOff=false; a.bot.mem.pose=null; a.bot.brand='own'; VIEW.swatch=null; a.setState('idle');
  },
  update(dt,t){
    const a=this.actor; if(!a) return;
    const held=this.heldBy(), inside=this.insideBecause();
    if(this.run){
      const st=this.run.stage;
      // Screen sharing: gone at once, so it never shows up in someone else's meeting.
      if(this.guards.sharing && a.out){ this.stopNow(); this.note('gone: screen sharing') }
      else if(this.run.kind!=='home' && (held || (inside && st.kind==='desktop'))) this.cancel(held||inside);
    }
    if(!this.run){
      if(this.queue.length && !held) this.play('event', this.queue.shift(), 'released');
      else if(ISLAND.idle && !held){ a.stage=this.island; this.run={gen:idleLife(a,this.island), kind:'life', name:'life', stage:this.island, label:'idle life'} }
      else if(this.nextAt && NOW()>this.nextAt){
        this.schedule();
        const pool=Object.keys(desktopScenes(a.key)); this.play('desktop', pick(pool), 'random');
      }
    } else if(this.run.kind==='life' && !ISLAND.idle){ this.cancel() }
    if(this.run && !a.grabbed){
      const g=this.interrupt || this.run.gen, r=g.next(dt);
      if(r.done){
        if(g===this.interrupt){ this.interrupt=null; a.displaced=true }
        else { const was=this.run.kind; this.run=null; this.cleanup(); if(was!=='home') this.schedule() }
      }
    }
    a.update(dt,t);
    for(const p of PROPS) p.update(dt,t);
    for(let i=PROPS.length-1;i>=0;i--) if(PROPS[i].dead) PROPS.splice(i,1);
    ISLAND.update(dt);
  },

  /* ---- touching the buddy ---- */
  hitActor(wx,wy){ const a=this.actor; return a && Math.hypot(wx-a.x,wy-a.y)<Math.max(14,a.size*.55) },
  click(){
    const a=this.actor;
    if(!a.out){ this.play('desktop', pick(Object.keys(desktopScenes(a.key))), 'clicked in the notch'); return }
    a.emote(pick(['happy','laugh','love','surprised'])); a.bot.anim('oy',[[-.25,120,E.out],[0,300,E.back]]);
  },
  grab(){ const a=this.actor; if(!a.out) return false; a.grabbed=true; a.behind=null; a.emote('surprised'); return true },
  drag(wx,wy,dt){
    const a=this.actor, c=a.stage.clampIn({x:wx,y:wy});
    a.vx=(c.x-a.x)/Math.max(dt,.008); a.vy=(c.y-a.y)/Math.max(dt,.008);
    a.x=c.x; a.y=c.y; a.rot=clamp(a.vx*.0007,-.6,.6);
  },
  release(){
    const a=this.actor; a.grabbed=false; a.rot=0;
    const fast=Math.hypot(a.vx,a.vy)>900;
    a.vx=clamp(a.vx,-1400,1400); a.vy=clamp(a.vy,-1400,1400);
    this.interrupt=(function*(){ if(a.style==='hop') yield* a.fall(); else yield* a.drift(); a.emote(fast?'confused':'happy'); yield* a.wait(.6) })();
  },
  shoo(){ const a=this.actor; a.emote(pick(['sad','annoyed'])); this.cancel('shooed') },
  /** An answer from the message card (or its ×). */
  answer(choice){ const c=this.actor.card; if(!c || c.done) return; c.done=choice; this.note(`→ ${choice} (${c.ev.label})`) },
};
