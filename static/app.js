'use strict'
const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)]
// Each collection's own colour, by place in the sorted names; the same list is in ios Theme.swift `collectionHues`.
const COLL=['#ffc27a','#7fe0c8','#c7a6ff','#9fd8ff','#f5e27a','#ff8a65','#a8e67a','#ff9fd0']
const collColor=c=>COLL[Math.max(0,(S.collNames||[]).indexOf(c))%COLL.length]
const KINDS={memory:['Memories','#8ab4ff'],history:['History','#b4a0f0'],personal:['Personal notes','#ff6b81'],rule:['Rules','#e6d08a'],playbook:['Playbooks','#8ed8b0'],document:['Documents','#f0b07a'],note:['Notes','#a1a1aa']}
const ONE={memory:'Memory',history:'History',personal:'Personal note',rule:'Rule',playbook:'Playbook',document:'Document',note:'Note'},one=k=>ONE[k]||k
const AGENTS={claude:'#f0b07a',codex:'#e6d08a',you:'#f2f2f4'},agentColor=a=>AGENTS[a]||'#f2f2f4'
const kindName=k=>KINDS[k]?.[0]||k, color=k=>(KINDS[k]||KINDS.note)[1]
const reduced=matchMedia('(prefers-reduced-motion: reduce)').matches
const esc=(s='')=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'})[c])
const clamp=(v,a,b)=>Math.max(a,Math.min(b,v))
const bezier=(x1,y1,x2,y2)=>t=>{const f=(s,a,b)=>3*a*s*(1-s)**2+3*b*s*s*(1-s)+s**3;let lo=0,hi=1;for(let i=0;i<22;i++){const m=(lo+hi)/2;f(m,x1,x2)<t?lo=m:hi=m}return f((lo+hi)/2,y1,y2)}
const easeInOut=bezier(.77,0,.175,1), easeOut=bezier(.23,1,.32,1)

async function api(path,options){const r=await fetch(path,options);const body=await r.json().catch(()=>({error:r.statusText}));if(!r.ok)throw Error(body.error||r.statusText);return body}
const post=(path,data)=>api(path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)})

const S={nodes:[],edges:[],byId:new Map(),notes:[],noteById:new Map(),kinds:{},hidden:new Set(),
  selected:null,hover:null,match:null,trail:[],view:'atlas',nav:false,alpha:1,cam:{x:0,y:0,k:.9},camTween:null,camVel:null,autoFit:true,drag:null}

/* ---------- Sky: simulation + rendering ---------- */
const sky=$('#sky'),ctx=sky.getContext('2d')
let W=0,H=0,DPR=1
const stars=Array.from({length:260},()=>({x:Math.random()*2-1,y:Math.random()*2-1,z:Math.random()**2,s:Math.random()*1.1+.2,p:Math.random()*6.28}))
const sprites={}
function sprite(c){if(sprites[c])return sprites[c];const s=document.createElement('canvas');s.width=s.height=64;const g=s.getContext('2d'),r=g.createRadialGradient(32,32,0,32,32,32);r.addColorStop(0,c+'88');r.addColorStop(.35,c+'26');r.addColorStop(1,c+'00');g.fillStyle=r;g.fillRect(0,0,64,64);return sprites[c]=s}

function resize(){DPR=devicePixelRatio||1;W=innerWidth;H=innerHeight;sky.width=W*DPR;sky.height=H*DPR;wake()}
const toScreen=(x,y)=>[(x-S.cam.x)*S.cam.k+W/2,(y-S.cam.y)*S.cam.k+H/2]
const toWorld=(x,y)=>[(x-W/2)/S.cam.k+S.cam.x,(y-H/2)/S.cam.k+S.cam.y]
const visible=n=>!S.hidden.has(n.kind)&&!n.dying

function anchors(){const kinds=Object.keys(S.kinds).sort((a,b)=>S.kinds[b]-S.kinds[a]),out={};kinds.forEach((k,i)=>{if(!i){out[k]=[0,0];return}const a=(i-1)/(kinds.length-1)*Math.PI*2-Math.PI/2;out[k]=[Math.cos(a)*300,Math.sin(a)*260]});return out}

// Four-point sparkle: concave sides pulled in toward the centre.
function sparkle(x,y,R){const c=R*.26;ctx.beginPath();ctx.moveTo(x,y-R);ctx.quadraticCurveTo(x+c,y-c,x+R,y);ctx.quadraticCurveTo(x+c,y+c,x,y+R);ctx.quadraticCurveTo(x-c,y+c,x-R,y);ctx.quadraticCurveTo(x-c,y-c,x,y-R);ctx.closePath()}

function setGraph(g){
  const old=S.byId,anchor=anchors(),shape=S.nodes.length+':'+S.edges.length
  S.nodes=g.nodes.map(n=>{const o=old.get(n.id);return o?Object.assign(o,n):{...n,x:0,y:0,vx:0,vy:0,deg:0,vis:0,f:1,la:0,grow:1,fresh:true}})
  S.byId=new Map(S.nodes.map(n=>[n.id,n]))
  S.edges=g.edges.map(e=>({a:S.byId.get(e.source_id),b:S.byId.get(e.target_id)})).filter(e=>e.a&&e.b)
  S.nodes.forEach(n=>{n.deg=0;n.nbs=new Set()});S.edges.forEach(e=>{e.a.deg++;e.b.deg++;e.a.nbs.add(e.b);e.b.nbs.add(e.a)});S.nodes.forEach(n=>n.nb=n.nbs.size)
  // Your own notes are the brighter stars, and each collection gathers into its own small constellation.
  S.anchor=anchor
  const colls=S.collNames=[...new Set(S.nodes.filter(n=>n.kind==='personal'&&n.collection).map(n=>n.collection))].sort(),[px,py]=anchor.personal||[0,0],ring=80+colls.length*22
  S.coll=Object.fromEntries(colls.map((c,i)=>{const a=i/colls.length*Math.PI*2;return [c,[px+Math.cos(a)*ring,py+Math.sin(a)*ring]]}))
  $('#collections').innerHTML=colls.map(c=>`<option value="${esc(c)}">`).join('')
  for(const n of S.nodes){n.r=3+Math.sqrt(n.deg)*1.7+(n.kind==='personal'?2.2:0)
    if(n.fresh){n.fresh=false;const nb=S.edges.find(e=>(e.a===n&&!e.b.fresh)||(e.b===n&&!e.a.fresh));const src=nb?(nb.a===n?nb.b:nb.a):null
      const [ax,ay]=src?[src.x,src.y]:home(n);n.x=ax+(Math.random()-.5)*14;n.y=ay+(Math.random()-.5)*14}}
  // Re-settle only when stars or links were added or removed; an edited note shouldn't shake the sky.
  S.anchor=anchor;if(S.nodes.some(n=>!old.has(n.id))||S.nodes.length+':'+S.edges.length!==shape)S.alpha=Math.max(S.alpha,.6)
  if(reduced){for(let i=0;i<320;i++)tick();fit(true)}
  wake()
}

function tick(){
  const N=S.nodes.filter(visible),a=S.alpha
  for(let i=0;i<N.length;i++){const p=N[i]
    for(let j=i+1;j<N.length;j++){const q=N[j];let dx=p.x-q.x,dy=p.y-q.y,d2=dx*dx+dy*dy||.01
      if(d2>250000)continue;const d=Math.sqrt(d2),min=p.r+q.r+10
      let f=-200*a/d2;if(d<min)f-=(min-d)/d*.5
      dx*=f;dy*=f;p.vx-=dx;p.vy-=dy;q.vx+=dx;q.vy+=dy}}
  for(const e of S.edges){if(!visible(e.a)||!visible(e.b))continue
    const dx=e.b.x-e.a.x,dy=e.b.y-e.a.y,d=Math.hypot(dx,dy)||1,s=(d-70)/d*a*.5/Math.min(e.a.deg,e.b.deg)
    e.a.vx+=dx*s;e.a.vy+=dy*s;e.b.vx-=dx*s;e.b.vy-=dy*s}
  // Notes in a collection hold to it harder, so each one reads as its own cluster.
  for(const n of N){const [ax,ay]=home(n),grouped=n.kind==='personal'&&n.collection,pull=grouped?(n.deg>2?.03:.08):n.deg>2?.008:.05
    n.vx+=(ax-n.x)*pull*a;n.vy+=(ay-n.y)*pull*a
    if(n.pin){n.x=n.pin[0];n.y=n.pin[1];n.vx=n.vy=0;continue}
    n.vx*=.6;n.vy*=.6;n.x+=n.vx;n.y+=n.vy}
  S.alpha+=((S.drag?.node?.3:0)-S.alpha)*.0228
}

const home=n=>(n.kind==='personal'&&S.coll?.[n.collection])||S.anchor?.[n.kind]||[0,0]
// The lines of a minimum spanning tree through these stars (Prim's), as pairs.
function tree(ns){const out=[],inT=new Set([0]),best=ns.map(n=>Math.hypot(n.x-ns[0].x,n.y-ns[0].y)),from=ns.map(()=>0)
  while(inT.size<ns.length){let j=-1;for(let i=0;i<ns.length;i++)if(!inT.has(i)&&(j<0||best[i]<best[j]))j=i
    inT.add(j);out.push([ns[from[j]],ns[j]])
    for(let i=0;i<ns.length;i++)if(!inT.has(i)){const d=Math.hypot(ns[i].x-ns[j].x,ns[i].y-ns[j].y);if(d<best[i]){best[i]=d;from[i]=j}}}
  return out}
const constellations=()=>{const by={};for(const n of S.nodes)if(n.kind==='personal'&&n.collection&&n.vis>.01)(by[n.collection]=by[n.collection]||[]).push(n);return by}

function focusSet(){const f=S.hover||S.selected;if(!f)return S.match;const set=new Set([f]);for(const e of S.edges){if(e.a===f)set.add(e.b);if(e.b===f)set.add(e.a)}
  // A star in a collection keeps its whole constellation lit.
  if(f.kind==='personal'&&f.collection)for(const n of S.nodes)if(n.kind==='personal'&&n.collection===f.collection)set.add(n)
  return set}

let raf=0,last=0,busy=false
function wake(){if(!raf){last=performance.now();raf=requestAnimationFrame(frame)}}
function frame(t){
  const dt=Math.min(64,t-last);last=t;raf=0;busy=false
  if(S.alpha>.004){tick();busy=true}
  stepCamera(t,dt)
  draw(t,dt)
  // A page covers the sky, so it stops drawing until the Atlas tab comes back.
  if(S.view==='atlas'&&(busy||(S.selected||S.hover||S.spot)&&!reduced))raf=requestAnimationFrame(frame)
}
const approach=(v,target,dt,ms)=>{const n=v+(target-v)*(1-Math.exp(-dt/ms));if(Math.abs(n-target)>.003)busy=true;else return target;return n}

function stepCamera(t,dt){
  const c=S.cam
  if(S.camTween){const T=S.camTween,p=clamp((t-T.start)/T.dur,0,1),e=T.ease(p)
    // Zoom travels in log space so a big zoom change feels even.
    c.x=T.from.x+(T.to.x-T.from.x)*e;c.y=T.from.y+(T.to.y-T.from.y)*e;c.k=Math.exp(Math.log(T.from.k)+(Math.log(T.to.k)-Math.log(T.from.k))*e)
    if(p<1)busy=true;else S.camTween=null}
  else if(S.camVel){c.x-=S.camVel.x*dt/c.k;c.y-=S.camVel.y*dt/c.k;const fr=Math.pow(.994,dt);S.camVel.x*=fr;S.camVel.y*=fr
    if(Math.hypot(S.camVel.x,S.camVel.y)<.01)S.camVel=null;else busy=true}
  else if(S.autoFit&&S.alpha>.03){const f=fitTarget();if(f){c.x+=(f.x-c.x)*.06;c.y+=(f.y-c.y)*.06;c.k+=(f.k-c.k)*.06;busy=true}}
}

function draw(t,dt){
  ctx.setTransform(DPR,0,0,DPR,0,0);ctx.clearRect(0,0,W,H)
  ctx.fillStyle='#000';ctx.fillRect(0,0,W,H)
  drawNebulae()
  for(const s of stars){const px=((s.x*W*.6-S.cam.x*s.z*.25)%(W*1.2)+W*1.8)%(W*1.2)-W*.1,py=((s.y*H*.6-S.cam.y*s.z*.25)%(H*1.2)+H*1.8)%(H*1.2)-H*.1
    ctx.globalAlpha=.1+.4*s.z*(reduced?1:.75+.25*Math.sin(t*.0006+s.p));ctx.fillStyle=s.p<1?'#ff6b81':'#c8d4ff';ctx.fillRect(px,py,s.s,s.s)}
  ctx.globalAlpha=1
  const focus=focusSet(),k=S.cam.k
  for(const n of S.nodes){n.vis=approach(n.vis,visible(n)?1:0,dt,120);n.f=approach(n.f,!focus||focus.has(n)?1:.14,dt,90);n.grow=approach(n.grow,n===S.hover||n===S.selected||n===S.spot?1.45:1,dt,70)}
  ctx.save();ctx.translate(W/2,H/2);ctx.scale(k,k);ctx.translate(-S.cam.x,-S.cam.y)
  // edges
  ctx.lineCap='round'
  for(const e of S.edges){const v=Math.min(e.a.vis,e.b.vis);if(v<.01)continue
    const hot=focus&&focus.has(e.a)&&focus.has(e.b)&&(e.a===(S.hover||S.selected)||e.b===(S.hover||S.selected))
    ctx.globalAlpha=v*(hot?.75:focus?.05:.16);ctx.strokeStyle=hot?color((S.hover||S.selected).kind):'#5a6378';ctx.lineWidth=(hot?1.3:.8)/Math.sqrt(k)
    ctx.beginPath();ctx.moveTo(e.a.x,e.a.y);ctx.lineTo(e.b.x,e.b.y);ctx.stroke()
    if(hot&&!reduced){const from=(S.hover||S.selected)===e.a?e.a:e.b,to=from===e.a?e.b:e.a,p=(t*.00045+((e.a.deg*7+e.b.deg*3)%10)/10)%1
      ctx.globalAlpha=v*Math.sin(p*Math.PI);ctx.fillStyle='#fff';ctx.beginPath();ctx.arc(from.x+(to.x-from.x)*p,from.y+(to.y-from.y)*p,1.6/Math.sqrt(k),0,7);ctx.fill()}}
  // Each collection is drawn as a constellation in its own colour: lines joining its nearest stars (a minimum
  // spanning tree, so no line crosses the cluster), a ring on each member, and its name and size above. The one
  // holding the star in focus lights up and sparks run along its lines.
  const lead=S.hover||S.selected
  for(const [c,ns] of Object.entries(constellations())){const v=Math.min(...ns.map(n=>n.vis)),hot=lead&&ns.includes(lead),base=v*(hot?.9:focus?.08:.5)
    ctx.strokeStyle=collColor(c);ctx.globalAlpha=base;ctx.lineWidth=(hot?1.5:1.1)/Math.sqrt(k)
    tree(ns).forEach(([a,b],i)=>{ctx.globalAlpha=base;ctx.beginPath();ctx.moveTo(a.x,a.y);ctx.lineTo(b.x,b.y);ctx.stroke()
      if(hot&&!reduced){const p=(t*.00035+i/7)%1;ctx.globalAlpha=v*Math.sin(p*Math.PI);ctx.fillStyle='#fff'
        ctx.beginPath();ctx.arc(a.x+(b.x-a.x)*p,a.y+(b.y-a.y)*p,1.7/Math.sqrt(k),0,7);ctx.fill();busy=true}})
    ctx.globalAlpha=base*.9;ctx.lineWidth=1/k
    for(const n of ns){ctx.beginPath();ctx.arc(n.x,n.y,n.r*n.grow*2.3+3/k,0,7);ctx.stroke()}}
  // nodes
  // Glows add up, so stars that sit together light up the sky around them.
  ctx.globalCompositeOperation='lighter'
  for(const n of S.nodes){if(n.vis<.01)continue;const r=n.r*n.grow*(.4+.6*n.vis),gs=r*10
    ctx.globalAlpha=n.vis*n.f*.8;ctx.drawImage(sprite(color(n.kind)),n.x-gs/2,n.y-gs/2,gs,gs)}
  ctx.globalCompositeOperation='source-over'
  for(const n of S.nodes){if(n.vis<.01)continue;const c=color(n.kind),r=n.r*n.grow*(.4+.6*n.vis),a=n.vis*n.f
    ctx.globalAlpha=a
    ctx.fillStyle=c;sparkle(n.x,n.y,r*1.75);ctx.fill()
    if(n.f>.5&&r*k>3){ctx.fillStyle='#fff';ctx.globalAlpha=a*.85;sparkle(n.x,n.y,r*.7);ctx.fill()}
    if(n===S.selected||n===S.spot)reticle(n,r,t,k)
    if(n.ai){const p=(t-n.ai.t)/2600;if(p>=1)n.ai=null;else{ctx.strokeStyle=agentColor(n.ai.agent);ctx.lineWidth=2/k
      for(const off of [0,.33,.66]){const q=(p*1.5+off)%1;ctx.globalAlpha=(1-p)*(1-q);ctx.beginPath();ctx.arc(n.x,n.y,r+easeOut(q)*38/k,0,7);ctx.stroke()};busy=true}}
    if(n.ripple){const p=(t-n.ripple)/700;if(p>=1)n.ripple=0;else{ctx.globalAlpha=(1-p)*.8;ctx.strokeStyle=c;ctx.lineWidth=1.5/k;ctx.beginPath();ctx.arc(n.x,n.y,r+easeOut(p)*40/k,0,7);ctx.stroke();busy=true}}}
  ctx.restore()
  if(k>.3){ctx.font='600 11px Switzer, sans-serif';ctx.letterSpacing='1.2px';ctx.textAlign='center';ctx.textBaseline='bottom';ctx.shadowColor='rgba(0,0,0,.9)';ctx.shadowBlur=4
    for(const [c,ns] of Object.entries(constellations())){const [x,y]=toScreen(ns.reduce((a,n)=>a+n.x,0)/ns.length,Math.min(...ns.map(n=>n.y)))
      ctx.fillStyle=collColor(c);ctx.globalAlpha=.95*Math.min(...ns.map(n=>n.vis))*(!focus||ns.includes(S.hover||S.selected)?1:.3);ctx.fillText(`${c.toUpperCase()}  ${ns.length}`,x,y-26*Math.max(k,.6))}
    ctx.shadowBlur=0;ctx.letterSpacing='0px'}
  drawLabels(focus,dt)
  readout()
  ctx.globalAlpha=1
}

function reticle(n,r,t,k){
  // Target lock: four brackets close in on the star, then breathe.
  const p=reduced?1:clamp((t-(n.ripple||0))/260,0,1),e=easeOut(p),s=(r+9/k+4)*(1+(1-e)*1.4)+(reduced?0:Math.sin(t*.003)*1.2/k),l=6/k
  ctx.globalAlpha=e;ctx.strokeStyle='#ff6b81';ctx.lineWidth=1.4/k;ctx.shadowColor='#ff6b81';ctx.shadowBlur=8
  ctx.beginPath();for(const [sx,sy] of [[-1,-1],[1,-1],[1,1],[-1,1]]){const x=n.x+sx*s,y=n.y+sy*s;ctx.moveTo(x-sx*l,y);ctx.lineTo(x,y);ctx.lineTo(x,y-sy*l)}ctx.stroke();ctx.shadowBlur=0
  if(k>.6){ctx.font=`${10/k}px Switzer, sans-serif`;ctx.fillStyle='#ff6b81';ctx.textAlign='left';ctx.textBaseline='bottom';ctx.fillText(`${n.nb} links`,n.x+s+3/k,n.y-s)}
}
function drawNebulae(){
  const sums={};for(const n of S.nodes){if(n.vis<.05)continue;const s=sums[n.kind]||(sums[n.kind]={x:0,y:0,c:0,v:0});s.x+=n.x;s.y+=n.y;s.c++;s.v+=n.vis}
  ctx.globalCompositeOperation='lighter'
  for(const [kind,s] of Object.entries(sums)){const [sx,sy]=toScreen(s.x/s.c,s.y/s.c),R=(90+Math.sqrt(s.c)*38)*S.cam.k,g=ctx.createRadialGradient(sx,sy,0,sx,sy,R)
    g.addColorStop(0,color(kind)+'1c');g.addColorStop(1,color(kind)+'00');ctx.globalAlpha=s.v/s.c;ctx.fillStyle=g;ctx.fillRect(sx-R,sy-R,R*2,R*2)}
  ctx.globalCompositeOperation='source-over';ctx.globalAlpha=1
}
function drawLabels(focus,dt){
  // Hubs earn a label further out than leaves; padded boxes and a screen-size budget keep the sky from filling with text.
  const k=S.cam.k,boxes=[],f=S.hover||S.selected,budget=Math.round(W*H/26000);let shown=0
  const order=[...S.nodes].sort((a,b)=>(b===f)-(a===f)||(focus?(focus.has(b)-focus.has(a)):0)||b.deg-a.deg)
  ctx.textAlign='center';ctx.textBaseline='top';ctx.lineJoin='round'
  for(const n of order){
    const must=!!focus?.has(n),big=must||n.deg>=4,h=big?15:13
    const want=n.vis>.5&&(focus?must:shown<budget&&k*(1+.3*Math.sqrt(n.deg))>=.6)
    let ok=false,x,y,w,label
    ctx.font=`500 ${big?13:11}px Switzer, sans-serif`
    if(want){[x,y]=toScreen(n.x,n.y);y+=n.r*n.grow*k+6;label=n.title.length>30?n.title.slice(0,28)+'…':n.title;w=ctx.measureText(label).width+10
      ok=x>-w&&x<W+w&&y>-20&&y<H+20&&!boxes.some(b=>x-w/2<b[2]&&x+w/2>b[0]&&y<b[3]&&y+h>b[1])
      if(ok){boxes.push([x-w/2-18,y-10,x+w/2+18,y+h+10]);if(!must)shown++}}
    n.la=approach(n.la,ok?1:0,dt,ok?110:60)
    if(n.la<.02||!label)continue
    ctx.globalAlpha=n.la*(n===f?1:big?.85:.6)*n.f;ctx.lineWidth=3;ctx.strokeStyle='rgba(5,7,13,.85)';ctx.strokeText(label,x,y)
    ctx.fillStyle=n===f?'#ffffff':n.kind&&focus?color(n.kind):'#a1a1aa';ctx.fillText(label,x,y)}
}

let roLast=''
function readout(){const z=S.cam.k.toFixed(2),p=`${Math.round(S.cam.x)}, ${Math.round(-S.cam.y)}`;if(z+p===roLast)return;roLast=z+p;$('#ro-zoom').textContent=z;$('#ro-pos').textContent=p}

/* ---------- Camera ---------- */
function visibleArea(){const left=W>760?(palette.classList.contains('open')?480:S.nav?64:222):16,right=W>760&&S.selected?(Math.min(480,W-32)+40):16,top=70,bottom=80;return {l:left,r:W-right,t:top,b:H-bottom}}
function fitTarget(N=S.nodes.filter(visible)){if(!N.length)return null
  let x0=Infinity,y0=Infinity,x1=-Infinity,y1=-Infinity;for(const n of N){x0=Math.min(x0,n.x);y0=Math.min(y0,n.y);x1=Math.max(x1,n.x);y1=Math.max(y1,n.y)}
  const A=visibleArea(),k=clamp(Math.min((A.r-A.l)/(x1-x0+80),(A.b-A.t)/(y1-y0+80)),.25,1.6)
  return {k,x:(x0+x1)/2-((A.l+A.r)/2-W/2)/k,y:(y0+y1)/2-((A.t+A.b)/2-H/2)/k}}
function flyTo(to,dur=500){S.camVel=null;S.autoFit=false;if(reduced){Object.assign(S.cam,to);wake();return}S.camTween={from:{...S.cam},to,start:performance.now(),dur,ease:easeInOut};wake()}
function fit(instant){const f=fitTarget();if(!f)return;instant?Object.assign(S.cam,f):flyTo(f)}
function focusNode(n){const A=visibleArea(),k=Math.max(S.cam.k,1.5);flyTo({k,x:n.x-((A.l+A.r)/2-W/2)/k,y:n.y-((A.t+A.b)/2-H/2)/k})}
function zoomBy(f,sx=W/2,sy=H/2){const [wx,wy]=toWorld(sx,sy),k=clamp(S.cam.k*f,.25,4);return {k,x:wx-(sx-W/2)/k,y:wy-(sy-H/2)/k}}

/* ---------- Pointer ---------- */
function hit(sx,sy){const [x,y]=toWorld(sx,sy);let best=null,bd=Infinity
  for(const n of S.nodes){if(n.vis<.5)continue;const d=Math.hypot(n.x-x,n.y-y)*S.cam.k;if(d<Math.max(n.r*n.grow*S.cam.k+6,11)&&d<bd){best=n;bd=d}}return best}
sky.addEventListener('pointerdown',e=>{
  sky.setPointerCapture(e.pointerId);S.camTween=null;S.camVel=null;S.autoFit=false
  const n=hit(e.clientX,e.clientY);S.drag={node:n,x:e.clientX,y:e.clientY,lx:e.clientX,ly:e.clientY,lt:performance.now(),vx:0,vy:0,moved:false}
  if(!n)sky.classList.add('grabbing')})
sky.addEventListener('pointermove',e=>{
  const d=S.drag
  if(!d){const n=hit(e.clientX,e.clientY);if(n!==S.hover){S.hover=n;sky.classList.toggle('pointing',!!n);showTip(n);wake()}else if(n)showTip(n);return}
  if(!d.moved&&Math.hypot(e.clientX-d.x,e.clientY-d.y)>4){d.moved=true;hideTip()}
  if(!d.moved)return
  const now=performance.now(),dx=e.clientX-d.lx,dy=e.clientY-d.ly,dt=Math.max(1,now-d.lt)
  if(d.node){d.node.pin=toWorld(e.clientX,e.clientY);S.alpha=Math.max(S.alpha,.3)}
  else{S.cam.x-=dx/S.cam.k;S.cam.y-=dy/S.cam.k;d.vx=d.vx*.6+dx/dt*.4;d.vy=d.vy*.6+dy/dt*.4}
  d.lx=e.clientX;d.ly=e.clientY;d.lt=now;wake()})
function endDrag(e){const d=S.drag;S.drag=null;sky.classList.remove('grabbing');if(!d)return
  // While searching, the sky stays live: drag and zoom to look around, click to leave the search.
  const searching=!d.moved&&palette.classList.contains('open');if(searching)closePalette(!d.node)
  if(d.node){d.node.pin=null;if(!d.moved)select(d.node.id)}
  else if(!d.moved&&!searching){if(S.selected)closeDrawer();else if(S.match)clearMatch()}
  else if(performance.now()-d.lt<80&&!reduced)S.camVel={x:d.vx,y:d.vy}
  wake()}
sky.addEventListener('pointerup',endDrag);sky.addEventListener('pointercancel',endDrag)
sky.addEventListener('pointerleave',()=>{if(!S.drag&&S.hover){S.hover=null;hideTip();wake()}})
sky.addEventListener('wheel',e=>{e.preventDefault();S.camTween=null;S.camVel=null;S.autoFit=false
  Object.assign(S.cam,zoomBy(Math.exp(-e.deltaY*(e.ctrlKey?.012:.0016)),e.clientX,e.clientY));hideTip();wake()},{passive:false})
sky.addEventListener('dblclick',e=>{if(!hit(e.clientX,e.clientY))flyTo(zoomBy(1.8,e.clientX,e.clientY),350)})

const tip=$('#tip')
function showTip(n){if(!n)return hideTip();const [x,y]=toScreen(n.x,n.y),note=S.noteById.get(n.id)
  tip.style.setProperty('--c',color(n.kind));tip.innerHTML=`<div class="t-kind">${esc(one(n.kind))}</div><div class="t-title">${esc(n.title)}</div><div class="t-meta">${n.nb} connection${n.nb===1?'':'s'}${note?' · '+ago(note.updated_at):''}</div>`
  tip.style.setProperty('--x',clamp(x+18,8,W-310)+'px');tip.style.setProperty('--y',clamp(y-84,8,H-90)+'px');tip.classList.add('show')}
function hideTip(){tip.classList.remove('show')}

/* ---------- Constellations (kind filter) ---------- */
function renderKinds(){
  // Your own notes come first, then the rest by size.
  const kinds=Object.keys(S.kinds).sort((a,b)=>(b==='personal')-(a==='personal')||S.kinds[b]-S.kinds[a]),solo=kinds.filter(k=>!S.hidden.has(k))
  $('#kinds').innerHTML=`<button class="kind press ${S.hidden.size?'':'solo'}" data-kind="all" style="--c:#f2f2f4"><span class="idx">00</span><span class="dot"></span><span class="name">Everything</span><b>${S.nodes.length}</b></button>`+
    kinds.map((k,i)=>`<button class="kind press ${S.hidden.has(k)?'off':''} ${S.hidden.size&&solo.length===1&&solo[0]===k?'solo':''}" data-kind="${k}" style="--c:${color(k)}" title="${esc(kindName(k))} · click to show only these · ⇧-click to toggle"><span class="idx">${String(i+1).padStart(2,'0')}</span><span class="dot"></span><span class="name">${esc(kindName(k))}</span><b>${S.kinds[k]}</b></button>`).join('')
  $('#meter').innerHTML=kinds.map(k=>`<i style="--c:${color(k)};flex-grow:${S.hidden.has(k)?0:S.kinds[k]};opacity:${S.hidden.has(k)?0:1}"></i>`).join('')
  const shown=kinds.reduce((a,k)=>a+(S.hidden.has(k)?0:S.kinds[k]),0);$('#visible-count').textContent=`${shown}/${S.nodes.length}`
}
$('#kinds').addEventListener('click',e=>{const b=e.target.closest('[data-kind]');if(!b)return;const k=b.dataset.kind,all=Object.keys(S.kinds)
  if(k==='all')S.hidden.clear()
  else if(e.shiftKey||e.metaKey){S.hidden.has(k)?S.hidden.delete(k):S.hidden.add(k);if(S.hidden.size===all.length)S.hidden.clear()}
  else{const only=S.hidden.size===all.length-1&&!S.hidden.has(k);S.hidden=new Set(only?[]:all.filter(x=>x!==k))}
  renderKinds();S.alpha=Math.max(S.alpha,.35);if(S.selected&&S.hidden.has(S.selected.kind))closeDrawer()
  setTimeout(()=>fit(),reduced?0:160);wake()})

/* ---------- Drawer ---------- */
const drawer=$('#drawer')
function stripFront(body){const m=body.match(/^---\s*\n([\s\S]*?)\n---\s*\n?/);if(!m)return {meta:{},body};const meta={};for(const l of m[1].split('\n')){const x=l.match(/^(\w[\w-]*):\s*(.*)$/);if(x)meta[x[1]]=x[2].replace(/^["']|["']$/g,'')}return {meta,body:body.slice(m[0].length)}}

async function select(id,{push=true,fly=true}={}){
  if(editing()&&dirty)return toast('Unsaved changes. Save or cancel first.')
  let n
  try{n=await api('/api/notes/'+encodeURIComponent(id))}catch(e){return toast('Could not open memory: '+e.message)}
  if(!n.id)return toast('That memory no longer exists.')
  const node=S.byId.get(n.id)
  if(node&&S.hidden.has(node.kind)){S.hidden.delete(node.kind);renderKinds()}
  S.selected=node||null;S.note=n;stopEditing()
  S.trail=[n.id,...S.trail.filter(x=>x!==n.id)].slice(0,6)
  renderDrawer(n)
  drawer.classList.add('open');drawer.setAttribute('aria-hidden','false');document.body.classList.add('drawer-open')
  if(push){const u='/?note='+encodeURIComponent(n.id);if(location.pathname+location.search!==u)history.pushState({note:n.id},'',u)}
  if(node){node.ripple=performance.now();if(fly&&S.view==='atlas')requestAnimationFrame(()=>focusNode(node))}
  wake()
}
function renderDrawer(n){
  const {meta,body}=stripFront(n.body||''),c=color(n.kind),pdf=n.mime==='application/pdf',html=n.mime==='text/html'
  const links=[...(n.links||[])].sort((a,b)=>a.kind.localeCompare(b.kind)||a.title.localeCompare(b.title))
  disarm();$('#edit').classList.toggle('hidden',pdf)
  $('#pin').classList.toggle('on',!!n.pinned);$('#pin').setAttribute('aria-pressed',!!n.pinned)
  const base=(n.body||'').replace(/\r/g,'').split('\n').length-body.replace(/\r/g,'').split('\n').length
  drawer.style.setProperty('--c',c)
  $('#trail').innerHTML=S.trail.slice(1).reverse().map(id=>{const x=S.byId.get(id);return x?`<button data-id="${esc(id)}" title="${esc(x.title)}">${esc(x.title)}</button><span class="sep">›</span>`:''}).join('')+`<span class="here">${esc(n.title)}</span>`
  $('#drawer-body').innerHTML=`<div class="swap" style="--c:${c}">
    <div class="d-kind">${esc(one(n.kind))} <span>· ${n.links?.length||0} links</span>${n.kind==='personal'?`<label class="d-coll">in <input id="d-coll" list="collections" value="${esc(n.collection||'')}" placeholder="Unsorted" maxlength="60" spellcheck="false" aria-label="Collection"></label>`:''}</div>
    <h1 class="d-title">${esc(n.title)}</h1>
    ${meta.description?`<p class="d-lede">${inline(meta.description)}</p>`:''}
    <div class="d-meta">Updated ${ago(n.updated_at)}${n.written_by?.agent?` by <b style="color:${agentColor(n.written_by.agent)}">${esc(n.written_by.agent==='you'?'you':n.written_by.agent[0].toUpperCase()+n.written_by.agent.slice(1))}</b>`:''}${n.source?' · '+esc(n.source):''}</div>
    ${links.length?`<div class="label">Linked</div><div class="d-links">${links.map(l=>`<button class="chip press" data-id="${esc(l.id)}" style="--c:${color(l.kind)}" title="${esc(kindName(l.kind))}"><i></i><span>${esc(l.title)}</span></button>`).join('')}</div>`:''}
    ${pdf?`<a class="btn primary press doc-link" href="/api/attachment/${encodeURIComponent(n.id)}" target="_blank" rel="noreferrer">Open PDF ↗</a>`:''}
    ${html?`<button class="btn primary press doc-link" id="open-html">Open HTML document ↗</button>`:''}
    <div class="rule"></div>
    ${pdf||html?'':`<div class="prose">${markdown(body,base)}</div>`}
    <div id="day-activity"></div></div>`
  $('#drawer-body').scrollTop=0
  if(/^\d{4}-\d{2}-\d{2}$/.test(n.title))renderDay(n.title)
}
async function renderDay(day){let rows;try{rows=await api('/api/day/'+day)}catch{return}
  const box=$('#day-activity');if(!box||S.note?.title!==day)return
  box.innerHTML=`<div class="rule"></div><div class="label">Activity this day · ${rows.length}</div>`+(rows.length?`<ol class="day-log">${rows.map(r=>`<li style="--c:${agentColor(r.agent)}"><time>${new Date(r.at).toLocaleTimeString([],{hour:'2-digit',minute:'2-digit'})}</time><b>${esc(r.agent||'you')}</b><span>${esc(r.action)}</span>${r.title&&S.byId.has(r.note_id)?`<button data-id="${esc(r.note_id)}">${esc(r.title)}</button>`:`<em>${esc(r.title||'removed memory')}</em>`}</li>`).join('')}</ol>`:'<div class="feed-empty">Nothing happened this day.</div>')}
function closeDrawer(push=true){if(editing()&&dirty)return toast('Unsaved changes. Save or cancel first.');stopEditing();S.selected=null;S.note=null;drawer.classList.remove('open');drawer.setAttribute('aria-hidden','true');document.body.classList.remove('drawer-open')
  if(push&&location.search)history.pushState({},'','/');wake()}
drawer.addEventListener('click',e=>{
  const t=e.target.closest('input[data-line]');if(t)return toggleTask(S.note.id,+t.dataset.line,t)
  const b=e.target.closest('[data-id]');if(b)return select(b.dataset.id)
  const w=e.target.closest('.wiki');if(w){const t=w.dataset.title.toLowerCase(),c=S.nodes.filter(n=>n.title.toLowerCase()===t);const pick=c.find(n=>n.kind===S.note?.kind)||c.find(n=>n.kind!=='history')||c[0];return pick?select(pick.id):toast(`No memory called “${w.dataset.title}” yet.`)}
  if(e.target.id==='open-html'){const url=URL.createObjectURL(new Blob([S.note.body],{type:'text/html'}));open(url,'_blank','noopener');setTimeout(()=>URL.revokeObjectURL(url),60000)}})
// The collection is a field you can retype: pick another one or name a new one, and the note moves.
drawer.addEventListener('change',async e=>{if(e.target.id!=='d-coll'||!S.note)return;const collection=e.target.value.trim(),{id,title,kind,body}=S.note
  try{S.note=await post('/api/notes',{id,title,kind,body,collection});toast(collection?`Moved to ${collection}.`:'Moved to Unsorted.');await load()}catch(err){toast(err.message)}})
drawer.addEventListener('keydown',e=>{if(e.target.id==='d-coll'&&e.key==='Enter')e.target.blur()})
$('#close-drawer').addEventListener('click',()=>editing()?closeEditor():closeDrawer())
$('#edit').addEventListener('click',()=>S.note&&openEditor(S.note))
$('#locate').addEventListener('click',()=>{if(!S.selected)return toast('This memory is not on the map.');setView('atlas');focusNode(S.selected)})
// Two clicks, no dialog: the first arms the button, the second deletes. Undo stays one click away in the toast.
let delTimer
function disarm(){const b=$('#delete');b.classList.remove('armed');b.textContent='⌫';clearTimeout(delTimer)}
$('#delete').addEventListener('click',async()=>{const b=$('#delete');if(!S.note)return
  if(!b.classList.contains('armed')){b.classList.add('armed');b.textContent='Delete?';delTimer=setTimeout(disarm,3000);return}
  disarm();const {id,title}=S.note
  try{await post('/api/delete',{id})}catch(e){return toast(e.message)}
  const node=S.byId.get(id);if(node)node.dying=true
  closeDrawer();setTimeout(load,reduced?0:450)
  toast(`Deleted “${title}”.`,{action:'Undo',run:async()=>{try{const n=await post('/api/undo',{id});await load();if(n.id)select(n.id)}catch(e){toast(e.message)}}})})
$('#pin').addEventListener('click',async()=>{if(!S.note)return;try{const r=await post('/api/pin',{id:S.note.id});S.note.pinned=r.pinned;$('#pin').classList.toggle('on',r.pinned);$('#pin').setAttribute('aria-pressed',r.pinned);renderPins();toast(r.pinned?'Pinned.':'Unpinned.')}catch(e){toast(e.message)}})
// Reflect a ticked task in the open drawer without re-rendering it (keeps scroll, no title replay).
function syncTask(line,n){const cb=drawer.querySelector(`input[data-line="${line}"]`);if(!cb)return
  const done=/^\s*[-*+] \[[xX]\]/.test((n.body||'').replace(/\r/g,'').split('\n')[line]||'');cb.checked=done;cb.closest('.task')?.classList.toggle('done',done)}
async function toggleTask(id,line,box){if(box)box.disabled=true
  try{const n=await post('/api/toggle',{id,line});if(S.note?.id===n.id){S.note=n;syncTask(line,n)}if(box)box.disabled=false;renderToday()}
  catch(e){toast(e.message);if(box){box.disabled=false;box.checked=!box.checked}}}
addEventListener('popstate',()=>{const id=new URLSearchParams(location.search).get('note');id?select(id,{push:false}):closeDrawer(false)})

/* ---------- Markdown (enough for the vault) ---------- */
function inline(s){const codes=[];s=esc(s).replace(/`([^`]+)`/g,(_,c)=>`\u0000${codes.push(c)-1}\u0000`)
  s=s.replace(/\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\]/g,(_,t,a)=>{const n=S.nodes.find(x=>x.title.toLowerCase()===t.trim().toLowerCase());return `<span class="wiki" data-title="${t.trim()}" ${n?`style="--c:${color(n.kind)}"`:''}>${a||t}</span>`})
    .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g,'<a href="$2" target="_blank" rel="noreferrer">$1</a>')
    .replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g,'$1<a href="$2" target="_blank" rel="noreferrer">$2</a>')
    .replace(/\*\*(.+?)\*\*/g,'<strong>$1</strong>').replace(/(^|[^*\w])\*([^*\n]+)\*(?!\w)/g,'$1<em>$2</em>')
  return s.replace(/\u0000(\d+)\u0000/g,(_,i)=>`<code>${codes[i]}</code>`)}
function markdown(src,base=null){
  const L=src.replace(/\r/g,'').split('\n'),out=[];let i=0
  const row=l=>l.trim().replace(/^\||\|$/g,'').split('|').map(c=>c.trim())
  while(i<L.length){const l=L[i]
    if(/^```/.test(l)){const buf=[];i++;while(i<L.length&&!/^```/.test(L[i]))buf.push(L[i++]);i++;out.push(`<pre><code>${esc(buf.join('\n'))}</code></pre>`);continue}
    let m
    if(m=l.match(/^(#{1,4})\s+(.*)/)){out.push(`<h${m[1].length}>${inline(m[2])}</h${m[1].length}>`);i++;continue}
    if(/^\s*([-*_])\s*\1\s*\1[\s\1]*$/.test(l)){out.push('<hr>');i++;continue}
    if(/^\s*\|/.test(l)&&/^\s*\|?[\s:|-]+\|?\s*$/.test(L[i+1]||'')&&L[i+1].includes('-')){const head=row(l);i+=2;const rows=[];while(i<L.length&&/^\s*\|/.test(L[i]))rows.push(row(L[i++]))
      out.push(`<table><thead><tr>${head.map(c=>`<th>${inline(c)}</th>`).join('')}</tr></thead><tbody>${rows.map(r=>`<tr>${r.map(c=>`<td>${inline(c)}</td>`).join('')}</tr>`).join('')}</tbody></table>`);continue}
    if(/^>\s?/.test(l)){const buf=[];while(i<L.length&&/^>\s?/.test(L[i]))buf.push(L[i++].replace(/^>\s?/,''));out.push(`<blockquote>${markdown(buf.join('\n'))}</blockquote>`);continue}
    if(/^\s*([-*+]|\d+[.)])\s+/.test(l)){const ordered=/^\s*\d/.test(l),items=[];
      while(i<L.length&&(/^\s*([-*+]|\d+[.)])\s+/.test(L[i])||(/^\s{2,}\S/.test(L[i])&&items.length))){const ln=i,x=L[i++];if(/^\s*([-*+]|\d+[.)])\s+/.test(x))items.push({ln,d:Math.floor(x.match(/^\s*/)[0].length/2),t:x.replace(/^\s*([-*+]|\d+[.)])\s+/,'')});else items[items.length-1].t+=' '+x.trim()}
      out.push(`<${ordered?'ol':'ul'}>${items.map(x=>`<li style="margin-left:${x.d*1.1}em">${task(x,base)}</li>`).join('')}</${ordered?'ol':'ul'}>`);continue}
    if(!l.trim()){i++;continue}
    const buf=[];while(i<L.length&&L[i].trim()&&!/^(#{1,4}\s|```|>|\s*([-*+]|\d+[.)])\s|\s*\|)/.test(L[i]))buf.push(L[i++]);if(!buf.length)buf.push(L[i++])
    out.push(`<p>${buf.map(inline).join('<br>')}</p>`)}
  return out.join('')}

// A checkbox only when we know which source line it came from, so ticking edits the right task.
function task(x,base){const m=x.t.match(/^\[( |x)\]\s*/i);if(!m)return inline(x.t);const done=m[1]!==' ',rest=inline(x.t.slice(m[0].length))
  return base===null?(done?'☑ ':'☐ ')+rest:`<label class="task ${done?'done':''}"><input type="checkbox" data-line="${base+x.ln}" ${done?'checked':''}><span>${rest}</span></label>`}

/* ---------- Pinned + Today (left HUD) ---------- */
async function renderPins(){let rows;try{rows=await api('/api/pins')}catch{return}
  $('#pins').innerHTML=`<div class="label"><span>Pinned</span><button class="press" id="open-daily" title="Open today's daily note">Today</button></div>`+(rows.length?rows.map(n=>`<button class="pin-row press" data-id="${esc(n.id)}" style="--c:${color(n.kind)}"><i></i><span>${esc(n.title)}</span></button>`).join(''):'<div class="feed-empty">Pin a memory from its ★ button.</div>')}
async function renderToday(){let rows;try{rows=await api('/api/today')}catch{return}
  const label={overdue:'Overdue',today:'Today',week:'This week',top:'Priority'}
  $('#today').innerHTML=`<div class="label"><span>Due</span><span>${rows.length||''}</span></div>`+(rows.length?rows.slice(0,8).map(t=>`<div class="today-row g-${t.group}"><input type="checkbox" data-today="${esc(t.id)}" data-line="${t.line}" aria-label="Done"><button class="press" data-id="${esc(t.id)}" title="${esc(t.title)}"><span>${esc(t.text)}</span><small>${label[t.group]}${t.due?' · '+t.due.slice(5):''} · ${esc(t.title)}</small></button></div>`).join(''):'<div class="feed-empty">Nothing due. Add <code>due:2026-10-10</code> to a task.</div>')}
$('.hud-left').addEventListener('click',async e=>{
  if(e.target.closest('#nav-toggle'))return setNav(!S.nav)
  const t=e.target.closest('input[data-today]');if(t)return toggleTask(t.dataset.today,+t.dataset.line,t)
  if(e.target.closest('#open-daily')){try{const n=await post('/api/daily',{});if(!S.byId.has(n.id))await load();setView('atlas');select(n.id)}catch(err){toast(err.message)}return}
  const b=e.target.closest('.pin-row,.today-row [data-id]');if(b){setView('atlas');select(b.dataset.id)}})

function setNav(c){S.nav=c;document.body.classList.toggle('nav-collapsed',c);const t=$('#nav-toggle');t.textContent=c?'›':'‹';t.setAttribute('aria-expanded',!c);t.setAttribute('aria-label',c?'Expand navigator':'Collapse navigator')
  try{localStorage.setItem('nav',c?'collapsed':'open')}catch{}}
try{setNav(localStorage.getItem('nav')==='collapsed')}catch{}

/* ---------- New note ---------- */
// One box: the first line is the title, the lines under it the text. Closing keeps the draft; saving clears it.
const capture=$('#capture'),cin=$('#capture-input')
function openCapture(){openOverlay(capture);grow();setTimeout(()=>cin.focus(),20)}
function grow(){cin.style.height='auto';cin.style.height=Math.min(cin.scrollHeight,320)+'px'}
capture.addEventListener('click',e=>{if(e.target===capture)closeOverlay(capture)})
cin.addEventListener('input',grow)
cin.addEventListener('keydown',async e=>{if(e.key!=='Enter'||e.shiftKey||e.isComposing)return;e.preventDefault();if(!cin.value.trim())return
  try{const n=await post('/api/capture',{text:cin.value});cin.value='';closeOverlay(capture)
    toast(n.collection?`Saved to ${n.collection}.`:'Saved. It is in Unsorted for now.',{action:'Open',run:()=>select(n.id)});await load()}catch(err){toast(err.message)}})

/* ---------- Sheet: notes, library, changes ---------- */
const sheet=$('#sheet'),scrolls={}
function setView(v){if(S.view!=='atlas')scrolls[S.view]=$('#sheet-body').scrollTop;if(v!==S.view)$('#library-filter').value='';S.view=v
  $$('[role=tab]').forEach(b=>{const on=b.dataset.view===v;b.setAttribute('aria-selected',on)})
  const open=v!=='atlas';sheet.classList.toggle('open',open);sheet.setAttribute('aria-hidden',!open);document.body.classList.toggle('sheet-open',open)
  if(!open)return wake()
  $('#sheet-label').textContent=({library:'Library',activity:'Change log',health:'Maintenance'})[v]
  $('#sheet-title').textContent=({library:'Everything you know',activity:'Recent changes',health:'Memory health'})[v]
  $('#library-filter').classList.toggle('hidden',v!=='library');$('#grouping').classList.toggle('hidden',v!=='library')
  $('#undo').classList.toggle('hidden',v!=='activity');$('#new-memory').classList.toggle('hidden',v!=='library')
  Promise.resolve(v==='library'?renderLibrary():v==='activity'?renderActivity():renderHealth()).then(()=>{if(S.view===v)$('#sheet-body').scrollTop=scrolls[v]||0})}
$$('[role=tab]').forEach(b=>b.addEventListener('click',()=>setView(b.dataset.view)))
sheet.addEventListener('click',async e=>{const t=e.target.closest('[data-restore]');if(t){t.disabled=true;try{const n=await post('/api/undo',{id:t.dataset.restore});await load();renderActivity();toast(`Put back “${n.title}”.`)}catch(err){toast(err.message);t.disabled=false}return}
  // Orphan suggestions toggle; "Link selected" links every picked note at once.
  const p=e.target.closest('[data-pick]');if(p){p.setAttribute('aria-pressed',p.getAttribute('aria-pressed')!=='true');p.closest('.acts').querySelector('.primary').disabled=!p.closest('.acts').querySelector('[aria-pressed=true]');return}
  const c=e.target.closest('[data-coll]');if(c){S.collection=c.dataset.coll||null;$('#library-filter').value='';renderNotes();$('#sheet-body').scrollTop=0;return}
  if(e.target.closest('[data-today-all]')){S.allToday=!S.allToday;return renderNotes()}
  const so=e.target.closest('[data-sort]');if(so){so.disabled=true;try{const r=await post('/api/sort',{});toast(r.sorted?`Sorted ${r.sorted} note${r.sorted===1?'':'s'}.`:'Nothing else fits a collection yet.');await load()}catch(err){toast(err.message);so.disabled=false}return}
  const h=e.target.closest('[data-act]');if(h)return healthAct(h);const b=e.target.closest('[data-id]');if(b)select(b.dataset.id)})

const card=(n,i,_all,meta)=>`<button class="card reveal" data-id="${esc(n.id)}" style="--c:${color(n.kind)};--i:${Math.min(i,24)}"><span class="c-title">${esc(n.title)}</span><span class="c-ex">${esc(n.excerpt||'')}</span><span class="c-meta">${meta===''?'':esc(meta||one(n.kind))+' · '}${ago(n.updated_at)}</span></button>`
const group=(k,label,items,c)=>`<div class="group-head" style="--c:${c}"><i></i>${esc(label)} <b>${items.length}</b></div><div class="cards">${items.map(card).join('')}</div>`
let filterTimer
async function renderLibrary(){if(byColl)return renderNotes()
  const q=$('#library-filter').value.trim(),body=$('#sheet-body')
  if(q){let r;try{r=await api('/api/notes?'+new URLSearchParams({q}))}catch(e){return toast(e.message)}
    if($('#library-filter').value.trim()!==q)return
    body.innerHTML=r.length?group('q',`Best matches for “${q}”`,r,'#8ab4ff'):'<div class="empty">Nothing matches that yet.</div>';return}
  const by={};for(const n of S.notes)(by[n.kind]=by[n.kind]||[]).push(n)
  body.innerHTML=(S.notes.length?group('recent','Recently touched',S.notes.slice(0,4),'#e6d08a'):'<div class="empty">No memories yet. Create one to begin.</div>')+
    Object.keys(by).sort((a,b)=>by[b].length-by[a].length).map(k=>group(k,kindName(k),by[k],color(k))).join('')}
$('#library-filter').addEventListener('input',()=>{clearTimeout(filterTimer);filterTimer=setTimeout(renderLibrary,140)})
// The Library groups by type, or your own notes by collection; the choice stays.
let byColl=false;try{byColl=localStorage.getItem('library.by')==='coll'}catch{}
function setGrouping(on){byColl=on;S.collection=null;try{localStorage.setItem('library.by',on?'coll':'type')}catch{}
  $$('#grouping button').forEach(b=>b.setAttribute('aria-pressed',(b.dataset.by==='coll')===on));$('#library-filter').placeholder=on?'Search notes or a collection':'Filter'}
setGrouping(byColl)
$('#grouping').addEventListener('click',e=>{const b=e.target.closest('[data-by]');if(b&&(b.dataset.by==='coll')!==byColl){setGrouping(!byColl);renderLibrary();$('#sheet-body').scrollTop=0}})
$('#new-memory').addEventListener('click',()=>openEditor())

/* ---------- Notes: your own notes, sorted into collections ---------- */
// Inside one collection the cards don't repeat its name; elsewhere they say where each note is.
const notesGroup=(label,items,c=color('personal'),extra='',inside=false)=>`<div class="group-head" style="--c:${c}"><i></i>${esc(label)} <b>${items.length}</b>${extra}</div><div class="cards">${items.map((n,i)=>card(n,i,0,inside?'':n.collection||'Unsorted')).join('')}</div>`
const collCard=([name,items],i)=>`<button class="card coll reveal" data-coll="${esc(name)}" style="--c:${color('personal')};--i:${Math.min(i,24)}"><span class="c-title"><i class="c-dot" style="--d:${collColor(name)}"></i>${esc(name)}</span><span class="c-ex">${esc(items.slice(0,4).map(n=>n.title).join(' · '))}</span><span class="c-meta">${items.length} note${items.length===1?'':'s'} · ${ago(items[0].updated_at)}</span></button>`
async function renderNotes(){
  const q=$('#library-filter').value.trim(),body=$('#sheet-body');let mine
  try{mine=await api('/api/notes?'+new URLSearchParams({kind:'personal',limit:500}))}catch(e){return toast(e.message)}
  if(S.view!=='library'||!byColl||$('#library-filter').value.trim()!==q)return
  const by={};for(const n of mine)if(n.collection)(by[n.collection]=by[n.collection]||[]).push(n)
  if(q){const lq=q.toLowerCase(),named=Object.keys(by).filter(c=>c.toLowerCase().includes(lq));let r
    try{r=await api('/api/notes?'+new URLSearchParams({q,kind:'personal'}))}catch(e){return toast(e.message)}
    if($('#library-filter').value.trim()!==q)return
    const shown=new Set(named.flatMap(c=>by[c].map(n=>n.id))),rest=r.filter(n=>!shown.has(n.id))
    body.innerHTML=named.map(c=>notesGroup(c,by[c],undefined,'',true)).join('')+(rest.length?notesGroup(named.length?'Other matches':`Best matches for “${q}”`,rest,'#8ab4ff'):'')||'<div class="empty">No note or collection matches that.</div>';return}
  if(S.collection){body.innerHTML=`<button class="btn ghost press back" data-coll="">‹ All collections</button>`+notesGroup(S.collection,by[S.collection]||[],undefined,'',true);return}
  const today=new Date().toDateString(),fresh=mine.filter(n=>new Date(n.created_at).toDateString()===today),loose=mine.filter(n=>!n.collection)
  // Today shows its newest row, so a busy day never pushes the collections down; the rest are one click away.
  const more=fresh.length>4?`<button class="press group-act" data-today-all>${S.allToday?'Show fewer':`Show all ${fresh.length} ›`}</button>`:''
  const colls=Object.entries(by).sort((a,b)=>b[1][0].updated_at.localeCompare(a[1][0].updated_at))
  body.innerHTML=(fresh.length?notesGroup('Today',S.allToday?fresh:fresh.slice(0,4),'#e6d08a',more).replace(/<b>\d+<\/b>/,`<b>${fresh.length}</b>`):'')+
    (colls.length?`<div class="group-head" style="--c:${color('personal')}"><i></i>Collections <b>${colls.length}</b></div><div class="cards">${colls.map(collCard).join('')}</div>`:'')+
    (loose.length?notesGroup('Unsorted',loose,'#8e8e96','<button class="press group-act" data-sort>Sort</button>'):'')+
    (mine.length?'':'<div class="empty">Nothing here yet. Press ⌥Space or + New note; it finds its own collection.</div>')}

async function renderActivity(){let items,bin;try{[items,bin]=await Promise.all([api('/api/revisions'),api('/api/trash')])}catch(e){return toast(e.message)}
  $('#sheet-body').innerHTML=(bin.length?`<div class="group-head" style="--c:#ff6b81"><i></i>Trash <b>${bin.length}</b></div><div class="cards">${bin.map((n,i)=>`<div class="card trashed reveal" style="--c:${color(n.kind)};--i:${Math.min(i,24)}"><span class="c-title">${esc(n.title)}</span><span class="c-ex">${esc(n.excerpt||'')}</span><span class="c-meta">${esc(one(n.kind))} · deleted ${ago(n.deleted_at)}</span><button class="btn press" data-restore="${esc(n.id)}">↶ Put back</button></div>`).join('')}</div><div class="group-head" style="--c:#8ab4ff"><i></i>History</div>`:'')+(items.length?`<ol class="timeline">${items.map((x,i)=>{const n=S.byId.get(x.note_id);return `<li class="reveal" style="--i:${i};--c:${n?color(n.kind):'#8e8e96'}"><span class="mark">${x.action==='undo'?'↶':x.action==='create'?'+':'✦'}</span><div><span class="act">${esc(x.action)}</span>${x.agent?`<span class="who" style="--c:${agentColor(x.agent)}">${esc(x.agent)}</span> `:''}${n?`<button data-id="${esc(x.note_id)}">${esc(x.title||x.note_id)}</button>`:`<span style="color:var(--muted)">${esc(x.title||'Removed memory')}</span>`}</div><time>${new Date(x.changed_at).toLocaleString()}</time></li>`}).join('')}</ol>`:'<div class="empty">Changes saved here or by Claude and Codex show up here, with undo.</div>')}
$('#undo').addEventListener('click',async()=>{try{const r=await post('/api/undo',{});if(r.ok===false)return toast(r.message)
  await load();if(r.removed){if(S.note?.id===r.removed)closeDrawer()}else if(S.note?.id===r.id)renderDrawer(r)
  renderActivity();toast('Latest change undone.')}catch(e){toast(e.message)}})

/* ---------- Health ---------- */
const ISSUES={duplicate:['Possible duplicates','#ff6b81'],split:['Could be split in two','#b4a0f0'],stale:['Mentions files that no longer exist','#e6d08a'],orphan:['Not linked to anything','#8ab4ff']}
const act=(label,data,cls='')=>`<button class="btn press ${cls}" data-act="${esc(JSON.stringify(data))}">${esc(label)}</button>`
const nlink=n=>`<button class="chip press" data-id="${esc(n.id)}" style="--c:${color(n.kind)}"><i></i><span>${esc(n.title)}</span></button>`
function issueHTML(x){
  const c=ISSUES[x.type][1],skip=label=>act(label,{action:'dismiss',key:x.key},'ghost')
  if(x.type==='duplicate'){const [a,b]=x.notes;return `<div class="issue" style="--c:${c}"><div class="notes">${nlink(a)}${nlink(b)}</div><div class="what">Same type and ${x.score>=.97?`${Math.round(x.score*100)}% alike in meaning`:'the same title'}. Merging keeps one, appends the other's text and moves its links.</div><div class="acts">${act('Keep first, merge second in',{action:'merge',keep:a.id,drop:b.id})}${act('Keep second, merge first in',{action:'merge',keep:b.id,drop:a.id})}${skip('Not duplicates')}</div></div>`}
  if(x.type==='split')return `<div class="issue" style="--c:${c}"><div class="notes">${nlink(x.note)}</div><div class="what">Its sections cover different topics. Split before <code>${esc(x.parts[x.at])}</code> into a new linked memory.</div><div class="acts">${act('Split here',{action:'split',id:x.note.id,at:x.at})}${skip('Keep together')}</div></div>`
  if(x.type==='stale')return `<div class="issue" style="--c:${c}"><div class="notes">${nlink(x.note)}</div><div class="what">${x.paths.map(p=>`<code>${esc(p)}</code>`).join(' ')}</div><div class="acts">${Object.entries(x.fix||{}).map(([o,n])=>act('Moved to '+n,{action:'repath',id:x.note.id,old:o,new:n})).join('')}${skip('Checked, still right')}</div></div>`
  return `<div class="issue" style="--c:${c}"><div class="notes">${nlink(x.note)}</div><div class="what">${x.suggest.length?'Closest in meaning:':'Nothing similar enough to suggest.'}</div><div class="acts">${x.suggest.map(s=>`<button class="btn press" data-pick="${esc(s.id)}" aria-pressed="false">${esc(s.title)}</button>`).join('')}${x.suggest.length?`<button class="btn press primary" data-act="${esc(JSON.stringify({action:'link',source:x.note.id}))}" disabled>Link selected</button>`:''}${skip('Leave alone')}</div></div>`}
async function renderHealth(){let items;try{items=await api('/api/health')}catch(e){return toast(e.message)}
  $('#health-count').textContent=items.length||'';if(S.view!=='health')return
  const by={};for(const x of items)(by[x.type]=by[x.type]||[]).push(x)
  $('#sheet-body').innerHTML=items.length?Object.keys(ISSUES).filter(k=>by[k]).map(k=>`<div class="group-head" style="--c:${ISSUES[k][1]}"><i></i>${ISSUES[k][0]} <b>${by[k].length}</b></div><div class="cards">${by[k].map((x,i)=>`<div class="reveal" style="--i:${Math.min(i,24)}">${issueHTML(x)}</div>`).join('')}</div>`).join(''):'<div class="empty">All clear. Nothing needs attention.</div>'}
async function healthAct(b){const d=JSON.parse(b.dataset.act);b.disabled=true
  if(d.action==='link')d.targets=[...b.closest('.acts').querySelectorAll('[aria-pressed=true]')].map(p=>p.dataset.pick)
  try{await post('/api/health',d);toast(({dismiss:'Dismissed.',link:'Linked.',merge:'Merged. Undo it from Changes (two steps).',split:'Split into two linked memories.',repath:'Path updated.'})[d.action]);if(d.action!=='dismiss')await load();renderHealth()}
  catch(err){toast(err.message);b.disabled=false}}

/* ---------- Live AI activity ---------- */
let aiAfter=0,aiReload,peekTimer,unread=0
const feed=$('#feed')
function unpeek(){if(feed.matches(':hover'))peekTimer=setTimeout(unpeek,1000);else feed.classList.remove('peek')}
function setUnread(n){unread=n;$('#feed-unread').textContent=n?' · '+n:''}
feed.addEventListener('pointerenter',()=>setUnread(0))
async function pollAI(){
  try{const rows=await api('/api/ai'+(aiAfter?'?after='+aiAfter:''));const live=aiAfter>0
    for(const r of rows){aiAfter=Math.max(aiAfter,r.id);const n=S.byId.get(r.note_id)
      if(live&&n){n.ai={t:performance.now(),agent:r.agent};wake()}
      if(live&&(r.action==='save'||r.action==='undo')){clearTimeout(aiReload);aiReload=setTimeout(load,400)}
      const box=$('#ai-feed');box.querySelector('.feed-empty')?.remove()
      box.insertAdjacentHTML('afterbegin',`<button class="feed-row" data-id="${esc(r.note_id)}" style="--c:${agentColor(r.agent)}"><b>${esc(r.agent)}</b><span>${esc(r.action)}</span><em>${esc(r.title||'removed memory')}</em></button>`)
      while(box.children.length>6)box.lastChild.remove()
      // A live event slides the feed open for a moment; hover keeps it open.
      if(live){feed.style.setProperty('--c',agentColor(r.agent));if(!feed.matches(':hover'))setUnread(unread+1);feed.classList.add('peek');clearTimeout(peekTimer);peekTimer=setTimeout(unpeek,5000)}}}
  catch{}
  setTimeout(pollAI,document.hidden?6000:1500)}
$('#ai-feed').addEventListener('click',e=>{const b=e.target.closest('[data-id]');if(b&&S.byId.has(b.dataset.id))select(b.dataset.id)})

/* ---------- Command palette ---------- */
const palette=$('#palette'),pin=$('#palette-input');let results=[],active=0,pTimer
function closePalette(restore=true){closeOverlay(palette);S.spot=null;const had=S.match;setMatch(null);if(restore&&had&&S.camBefore)flyTo(S.camBefore,400)}
// The stars behind the results light up while you type; ⇧↵ keeps them lit on the map.
function setMatch(rows){S.match=rows?.length?new Set(rows.map(r=>S.byId.get(r.id)).filter(Boolean)):null;if(!S.match?.size)S.match=null
  if(!S.match)$('#match-chip').classList.add('hidden');wake()}
function clearMatch(){setMatch(null)}
function showAll(){const q=pin.value.trim(),N=[...(S.match||[])];if(!N.length)return
  closeOverlay(palette);S.spot=null;setView('atlas');if(S.selected||S.note)closeDrawer()
  if(N.some(n=>S.hidden.has(n.kind))){N.forEach(n=>S.hidden.delete(n.kind));renderKinds()}
  $('#match-text').textContent=`${N.length} star${N.length===1?'':'s'} · “${q}”`;$('#match-chip').classList.remove('hidden')
  const f=fitTarget(N);if(f)flyTo(f)}
$('#match-clear').addEventListener('click',clearMatch)
function openOverlay(el){el.classList.add('open');el.setAttribute('aria-hidden','false')}
function closeOverlay(el){el.classList.remove('open');el.setAttribute('aria-hidden','true')}
function openPalette(){S.camBefore={...S.cam};openOverlay(palette);pin.value='';paletteSearch();setTimeout(()=>pin.focus(),20)}
async function paletteSearch(){const q=pin.value.trim()
  if(!q)results=S.notes.slice(0,8)
  else{let r;try{r=await api('/api/notes?'+new URLSearchParams({q}))}catch{r=[]};if(pin.value.trim()!==q)return
    const lq=q.toLowerCase();results=r.sort((a,b)=>(b.title.toLowerCase().includes(lq))-(a.title.toLowerCase().includes(lq))).slice(0,30)}
  active=0;setMatch(q?results:null);renderResults()
  // Fly the camera to what was found, into the space beside the search column.
  if(S.match&&S.view==='atlas'){const f=fitTarget([...S.match]);if(f)flyTo(f,400)}}
function renderResults(){const q=pin.value.trim(),hl=s=>q?esc(s).replace(new RegExp('('+q.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')+')','ig'),'<mark>$1</mark>'):esc(s)
  $('#palette-results').innerHTML=(q&&S.match?`<button class="show-all" id="show-all"><span>⌖ Show ${S.match.size} on map</span><kbd>⇧↵</kbd></button>`:'')+(q?'':'<div class="label" style="padding:8px 12px 4px">Recent</div>')+(results.length?results.map((n,i)=>`<button class="result ${i===active?'active':''}" data-i="${i}" role="option" style="--c:${color(n.kind)}"><i></i><span><span class="r-title">${hl(n.title)}</span><span class="r-ex">${esc(n.excerpt||'')}</span></span><small>${esc(one(n.kind))}</small></button>`).join(''):'<div class="empty">No memory matches that.</div>')
  $('#palette-results .active')?.scrollIntoView({block:'nearest'});spot()}
// The highlighted result gets a target lock on the sky, so you can see which star it is.
function spot(){const n=S.byId.get(results[active]?.id)||null;if(n!==S.spot){S.spot=n;if(n)n.ripple=performance.now();wake()}}
pin.addEventListener('input',()=>{clearTimeout(pTimer);pTimer=setTimeout(paletteSearch,90)})
pin.addEventListener('keydown',e=>{if(e.key==='ArrowDown'||e.key==='ArrowUp'){e.preventDefault();active=clamp(active+(e.key==='ArrowDown'?1:-1),0,results.length-1);renderResults()}
  if(e.key==='Enter'&&e.shiftKey){e.preventDefault();return showAll()}
  if(e.key==='Enter'&&results[active]){closePalette(false);setView('atlas');select(results[active].id)}})
$('#palette-results').addEventListener('click',e=>{if(e.target.closest('#show-all'))return showAll();const b=e.target.closest('[data-i]');if(b){closePalette(false);setView('atlas');select(results[+b.dataset.i].id)}})
$('#palette-results').addEventListener('pointermove',e=>{const b=e.target.closest('[data-i]');if(b&&+b.dataset.i!==active){$$('.result').forEach(x=>x.classList.toggle('active',x===b));active=+b.dataset.i;spot()}})
$('#open-palette').addEventListener('click',openPalette)

/* ---------- Editor ---------- */
// Writing happens in the side panel, next to the sky, instead of in a pop-up.
const form=$('#memory-form');let dirty=false
const editing=()=>drawer.classList.contains('editing')
// Leaving the editor also drops focus from its hidden fields, so the tab and sky shortcuts work again.
function stopEditing(){drawer.classList.remove('editing');if(form.contains(document.activeElement))document.activeElement.blur()}
function openEditor(n=null){if(editing()&&dirty)return toast('Unsaved changes. Save or cancel first.');form.reset();$('#note-id').value=n?.id||'';$('#note-title').value=n?.title||'';$('#note-kind').value=n?.kind||'memory';$('#note-body').value=n?.body||'';$('#note-collection').value=n?.collection||'';collectionRow()
  $('#note-links').value=n?.editable_links?.map(x=>x.title).join(', ')||'';$('#modal-title').textContent=n?'Edit memory':'New memory'
  if(!n){S.selected=null;S.note=null;$('#trail').innerHTML='<span class="here">New memory</span>';drawer.style.setProperty('--c','#e6d08a')}
  drawer.classList.add('open','editing');drawer.setAttribute('aria-hidden','false');document.body.classList.add('drawer-open');dirty=false
  setTimeout(()=>$(n?'#note-body':'#note-title').focus(),30);wake()}
// The first Cancel with unsaved text only warns; the second discards.
function closeEditor(){if(dirty){dirty=false;return toast('Unsaved changes. Cancel again to discard.')}stopEditing();if(!S.note)closeDrawer()}
form.addEventListener('input',()=>dirty=true)
function collectionRow(){$('#note-collection-row').classList.toggle('hidden',$('#note-kind').value!=='personal')}
$('#note-kind').addEventListener('change',collectionRow)
form.addEventListener('click',e=>{if(e.target.closest('[data-close]'))closeEditor()})
form.addEventListener('keydown',e=>{if(e.key==='Enter'&&(e.metaKey||e.ctrlKey)){e.preventDefault();form.requestSubmit()}})
$('#new-note').addEventListener('click',()=>openCapture())
$('#memory-form').addEventListener('submit',async e=>{e.preventDefault()
  const links=$('#note-links').value.split(',').map(x=>x.trim()).filter(Boolean)
  // A new note with the collection left empty sorts itself; on an edit, empty means Unsorted.
  const id=$('#note-id').value||undefined,collection=$('#note-collection').value.trim(),personal=$('#note-kind').value==='personal'
  try{const n=await post('/api/notes',{id,title:$('#note-title').value.trim(),kind:$('#note-kind').value,body:$('#note-body').value,links,...(personal&&(id||collection)?{collection}:{})})
    stopEditing();dirty=false;await load();await select(n.id);toast('Saved to your shared memory.')}catch(err){toast(err.message)}})

/* ---------- Shell ---------- */
let toastTimer
function toast(m,o){const t=$('#toast');t.textContent=m
  if(o){const b=document.createElement('button');b.className='toast-act press';b.textContent=o.action;b.onclick=()=>{t.classList.remove('show');o.run()};t.append(b)}
  t.classList.toggle('act',!!o);t.classList.add('show');clearTimeout(toastTimer);toastTimer=setTimeout(()=>t.classList.remove('show'),o?6000:2600)}
function ago(iso){const s=(Date.now()-new Date(iso))/1000;if(s<60)return 'just now';if(s<3600)return Math.floor(s/60)+' min ago';if(s<86400)return Math.floor(s/3600)+' h ago';if(s<86400*7)return Math.floor(s/86400)+' d ago';return new Date(iso).toLocaleDateString(undefined,{day:'numeric',month:'short',year:'numeric'})}
$('#zoom-in').addEventListener('click',()=>flyTo(zoomBy(1.4),250))
$('#zoom-out').addEventListener('click',()=>flyTo(zoomBy(1/1.4),250))
$('#fit').addEventListener('click',()=>fit())
document.addEventListener('keydown',e=>{
  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'){e.preventDefault();palette.classList.contains('open')?closePalette():openPalette();return}
  if((e.metaKey||e.ctrlKey)&&e.shiftKey&&e.key.toLowerCase()==='n'){e.preventDefault();openCapture();return}
  if(e.key==='Escape'){if(capture.classList.contains('open'))return closeOverlay(capture);if(palette.classList.contains('open'))return closePalette();if(editing())return closeEditor();if(S.selected||S.note)return closeDrawer();if(S.match)return clearMatch()}
  if(e.target.closest('input,textarea,select'))return
  if(e.key==='/'){e.preventDefault();openPalette()}
  if(e.metaKey||e.ctrlKey||e.altKey)return
  if(e.key==='f')fit()
  if(e.key==='[')setNav(!S.nav)
  if(/^[1-4]$/.test(e.key))setView(['atlas','library','activity','health'][e.key-1])})
addEventListener('resize',resize)

async function load(){
  try{const [graph,notes,stats]=await Promise.all([api('/api/graph'),api('/api/notes'),api('/api/stats')])
    S.notes=notes;S.noteById=new Map(notes.map(n=>[n.id,n]));S.kinds=stats.kinds
    setGraph(graph);renderKinds()
    $('#stat-line').textContent=`${stats.total} nodes // ${stats.edges} links`
    if(S.view==='library')renderLibrary()
    renderHealth();renderPins();renderToday()}
  catch(e){toast('Could not load memory: '+e.message)}}

resize();setView('atlas');pollAI()
load().then(()=>{const id=new URLSearchParams(location.search).get('note');if(id){S.autoFit=false;setTimeout(()=>select(id,{push:false}),reduced?0:900)}})
