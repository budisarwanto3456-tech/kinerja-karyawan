// Only known public static files; no Supabase requests, auth tokens, or employee data.
const CACHE='hrph-static-v15';
const ASSETS=new Set(['style.css','live.css','live.js','motion.js','attendance-daily.js','attendance-daily.css','onboarding.webp','brand-light.webp','brand-dark.webp','empty-work.webp','empty-question.webp','empty-empty.webp','empty-search.webp','empty-box.webp','welcome-1.webp','welcome-2.webp','welcome-3.webp','welcome-4.webp','welcome-5.webp','logo-192.png','logo-512.png','logo.svg','manifest.webmanifest']);
self.addEventListener('install',event=>event.waitUntil(self.skipWaiting()));
self.addEventListener('activate',event=>event.waitUntil((async()=>{for(const k of await caches.keys())if(k.startsWith('hrph-static-')&&k!==CACHE)await caches.delete(k);await self.clients.claim()})()));
self.addEventListener('fetch',event=>{
 const req=event.request,url=new URL(req.url);
 if(req.method!=='GET'||url.origin!==self.location.origin)return;
 // The authenticated workspace never gets cached as an HTML response.
 if(req.mode==='navigate'&&['/','/index.html','/live.html'].includes(url.pathname)){
  event.respondWith(fetch(req,{cache:'no-cache'}).catch(()=>new Response('<!doctype html><html lang="id"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Performance Hub</title><body style="font:16px system-ui;margin:40px;color:#17365c"><h1>Performance Hub</h1><p>Koneksi internet diperlukan untuk mengakses workspace HRD.</p><a href="./">Coba lagi</a></body></html>',{headers:{'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store'}})));return;
 }
 if(!ASSETS.has(url.pathname.split('/').pop()))return;
 event.respondWith((async()=>{const cache=await caches.open(CACHE);try{const response=await fetch(req,{cache:'no-cache'});if(response.ok)await cache.put(req,response.clone());return response}catch(e){return await cache.match(req)||Response.error()}})());
});
