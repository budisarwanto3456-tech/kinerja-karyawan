// Only public static assets are cached; no authenticated content or API calls.
const CACHE='hrph-static-v07';
const ASSETS=new Set(['style.css','live.css','live.js','onboarding.webp','logo.svg','logo-192.png','logo-512.png','manifest.webmanifest']);
self.addEventListener('install',()=>self.skipWaiting());
self.addEventListener('activate',event=>event.waitUntil((async()=>{for(const k of await caches.keys())if(k.startsWith('hrph-static-')&&k!==CACHE)await caches.delete(k);await self.clients.claim()})()));
self.addEventListener('fetch',event=>{const url=new URL(event.request.url);if(event.request.method!=='GET'||url.origin!==self.location.origin||!ASSETS.has(url.pathname.split('/').pop()))return;event.respondWith((async()=>{const cache=await caches.open(CACHE);try{const response=await fetch(event.request,{cache:'no-cache'});if(response.ok)await cache.put(event.request,response.clone());return response}catch(e){return await cache.match(event.request)||Response.error()}})())});
