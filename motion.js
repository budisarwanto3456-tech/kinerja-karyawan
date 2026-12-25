/* HR Performance Hub V15 — motion is presentation-only; no data or API access. */
'use strict';
const HRPHMotion=(()=>{
 const key='hrph-motion', root=document.documentElement, preference=window.matchMedia('(prefers-reduced-motion: reduce)');
 let enabled=true;try{enabled=localStorage.getItem(key)!=='off'}catch{}
 let rendered=null,activeAnimations=new Set(),counters=new Map();
 const ease='cubic-bezier(.22,.72,.24,1)', spring='cubic-bezier(.2,.85,.25,1)';
 const allowed=()=>enabled&&!preference.matches&&typeof Element.prototype.animate==='function';
 const app=()=>document.getElementById('app');
 function finishCounters(){for(const [el,info] of counters){cancelAnimationFrame(info.frame);el.textContent=info.final;if(info.label===null)el.removeAttribute('aria-label');else el.setAttribute('aria-label',info.label)}counters.clear()}
 function stop(){for(const a of activeAnimations)a.cancel();activeAnimations.clear();finishCounters()}
 function sync(){root.dataset.hrphMotion=allowed()?'on':'off';if(!allowed())stop()}
 function setEnabled(value){enabled=!!value;try{localStorage.setItem(key,enabled?'on':'off')}catch{}sync()}
 sync();preference.addEventListener?.('change',sync);
 window.addEventListener('beforeprint',stop);
 function run(el,frames,options){if(!el||!allowed())return;const a=el.animate(frames,{easing:ease,fill:'backwards',...options});activeAnimations.add(a);const done=()=>activeAnimations.delete(a);a.onfinish=done;a.oncancel=done;return a}
 function rect(el){if(!el)return null;const r=el.getBoundingClientRect();return {left:r.left,top:r.top,width:r.width,height:r.height,right:r.right,bottom:r.bottom}}
 function snapshot(){const a=app(),nav=a?.querySelector('.mobile-nav button.active'),sidebar=a?.querySelector('.sidebar'),workspace=a?.querySelector('.workspace');return {nav:rect(nav),side:rect(sidebar),margin:workspace?parseFloat(getComputedStyle(workspace).marginLeft):0,drawer:sidebar?.classList.contains('drawer-open')}}
 function visible(el){const r=rect(el);return r&&r.width>0&&r.height>0&&r.bottom>=0&&r.top<=window.innerHeight+100&&getComputedStyle(el).visibility!=='hidden'}
 function sequential(elements,max=10,step=60,frames=[{opacity:0,transform:'translateY(13px) scale(.99)'},{opacity:1,transform:'none'}],duration=370){
  const list=Array.from(elements).filter(visible).sort((a,b)=>{const x=rect(a),y=rect(b);return Math.abs(x.top-y.top)<9?x.left-y.left:x.top-y.top}).slice(0,max);
  list.forEach((el,i)=>run(el,frames,{duration,delay:Math.min(i,5)*step}));
 }
 function chartMotion(content,onlyTrend=false){
  const areas=onlyTrend?Array.from(content.querySelectorAll('.dash-chart')):[content];
  for(const area of areas){
   const vertical=area.querySelectorAll('.chart-track,.trend-track,.hist-track');
   sequential(vertical,12,28,[{opacity:.55,transform:'scaleY(.08)'},{opacity:1,transform:'none'}],500);
   const horizontal=area.querySelectorAll('.track .fill,.analytic-track i,.tile-track i,.segmented-progress');
   sequential(horizontal,12,22,[{transform:'scaleX(0)'},{transform:'none'}],520);
   sequential(area.querySelectorAll('.analytic-donut,.dash-donut,.hero-ring,.line-plot svg'),6,45,[{opacity:.15,transform:'scale(.94)'},{opacity:1,transform:'none'}],420);
  }
 }
 function countUp(el,index){
  const final=el.textContent.trim();
  // Animate plain non-currency statistics only. The actual value remains the accessible label.
  if(!/^\d{1,3}(?:\.\d{3})*(?:,\d{1,2})?%?$|^\d+(?:,\d{1,2})?%?$/.test(final))return;
  const suffix=final.endsWith('%')?'%':'',decimals=(final.replace('%','').split(',')[1]||'').length,target=Number(final.replace(/\./g,'').replace(',','.').replace('%',''));
  if(!Number.isFinite(target)||target===0||target>1000000)return;
  const info={final,label:el.getAttribute('aria-label'),frame:0};counters.set(el,info);el.setAttribute('aria-label',final);
  const start=performance.now()+Math.min(index,5)*40;const format=new Intl.NumberFormat('id-ID',{minimumFractionDigits:decimals,maximumFractionDigits:decimals});
  const tick=now=>{if(!el.isConnected||!allowed()||now>=start+440){el.textContent=final;if(info.label===null)el.removeAttribute('aria-label');else el.setAttribute('aria-label',info.label);counters.delete(el);return}const p=Math.max(0,(now-start)/440);el.textContent=format.format(target*(1-(1-p)**3))+suffix;info.frame=requestAnimationFrame(tick)};
  info.frame=requestAnimationFrame(tick);
 }
 function afterRender(page,month,historyReady,before){
  const content=app()?.querySelector('.content');if(!content)return;
  const tabs=Array.from(content.querySelectorAll('[role=tab][aria-selected=true]')).map(e=>e.dataset.action+':'+e.dataset.id).join('|');
  const next={page,month,tabs,historyReady:!!historyReady},previous=rendered;rendered=next;
  stop();if(!allowed())return;
  const changed=!previous||previous.page!==page,tabChanged=!!previous&&previous.page===page&&previous.tabs!==tabs,monthChanged=!!previous&&previous.month!==month;
  const after=snapshot();
  if(before?.side?.width&&after.side?.width&&Math.abs(before.side.width-after.side.width)>2&&window.innerWidth>=768){
   run(app().querySelector('.sidebar'),[{width:before.side.width+'px'},{width:after.side.width+'px'}],{duration:240});
   run(app().querySelector('.workspace'),[{marginLeft:before.margin+'px'},{marginLeft:after.margin+'px'}],{duration:240});
  }
  if(after.drawer&&!before?.drawer)run(app().querySelector('.sidebar'),[{transform:'translateX(-100%)'},{transform:'none'}],{duration:240});
  if(changed&&before?.nav?.width&&after.nav?.width&&Math.abs(before.nav.left-after.nav.left)>2){
   const el=app().querySelector('.mobile-nav button.active');el.style.setProperty('--motion-nav-offset',(before.nav.left-after.nav.left)+'px');el.classList.add('motion-nav-shift');el.addEventListener('animationend',()=>el.classList.remove('motion-nav-shift'),{once:true});
  }
  if(changed||tabChanged){
   if(changed)run(content.querySelector('.page-title'),[{opacity:0,transform:'translateY(5px)'},{opacity:1,transform:'none'}],{duration:250});
   const cards=Array.from(content.querySelectorAll('.dash-hero,.card')).filter(e=>!e.parentElement.closest('.card'));
   sequential(cards,10);
   const rows=content.querySelectorAll('.live-list .live-item,.report-list .report-row,.daily-table tbody tr');
   // Rows get a smaller, shorter entrance than cards; at most six visible rows.
   sequential(rows,6,35,[{opacity:.35,transform:'translateY(6px)'},{opacity:1,transform:'none'}],250);
   chartMotion(content);
   if(changed)Array.from(content.querySelectorAll('.live-metric')).filter(visible).slice(0,6).forEach(countUp);
  }else if(monthChanged){
   run(content.querySelector('.calendar-grid'),[{opacity:.35,transform:'translateY(4px)'},{opacity:1,transform:'none'}],{duration:230});
   chartMotion(content);
  }else if(previous&&!previous.historyReady&&next.historyReady){
   if(page==='dashboard')chartMotion(content,true);
   else if(['analytics','history','growth','individual'].includes(page)){sequential(content.querySelectorAll('.card'),10);chartMotion(content)}
  }
 }
 function dialog(){const modal=document.getElementById('modal');if(!allowed())return;run(modal?.querySelector('.dialog-backdrop'),[{opacity:0},{opacity:1}],{duration:180});run(modal?.querySelector('.dialog'),[{opacity:0,transform:'translateY(9px) scale(.985)'},{opacity:1,transform:'none'}],{duration:280,easing:spring})}
 function reset(){rendered=null;stop()}
 document.addEventListener('pointerdown',e=>{if(!allowed()||e.button!==0)return;const button=e.target.closest?.('button');if(!button||button.disabled||!button.closest('#app,#modal'))return;const el=button.querySelector('.icon')||button;run(el,[{transform:'none'},{transform:'scale(.94)'},{transform:'none'}],{duration:190,easing:spring})},{passive:true});
 return {snapshot,afterRender,dialog,reset,setEnabled,get enabled(){return enabled}};
})();
