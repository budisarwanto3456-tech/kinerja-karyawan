'use strict';
/* Daily attendance module. Legacy monthly attendance remains available. */
const DailyAttendance = (() => {
 const statuses={hadir:'Hadir',izin:'Izin',sakit:'Sakit',cuti:'Cuti',alpa:'Alpa',libur:'Libur',belum_direkonsiliasi:'Belum direkonsiliasi'};
 const headers=['perusahaan','kode_karyawan','nama','tanggal','jam_masuk','jam_keluar','status','catatan'];
 const norm=v=>String(v??'').trim().toLowerCase().replace(/[^\p{L}\p{N}]+/gu,'');
 const nameKey=norm;
 const dateValid=d=>/^\d{4}-\d{2}-\d{2}$/.test(d)&&!isNaN(Date.parse(d+'T00:00:00Z'))&&new Date(d+'T00:00:00Z').toISOString().slice(0,10)===d;
 const time=v=>{if(!String(v??'').trim())return null;const m=String(v).trim().match(/^(\d{1,2})[:.](\d{2})(?:[:.](\d{2}))?$/);if(!m||+m[1]>23||+m[2]>59||+(m[3]||0)>59)throw Error('Jam tidak valid: '+v);return m[1].padStart(2,'0')+':'+m[2]+':'+(m[3]||'00')};
 const date=v=>{const s=String(v??'').trim();let m=s.match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$/),d=m?m[3]+'-'+m[2].padStart(2,'0')+'-'+m[1].padStart(2,'0'):s;if(!dateValid(d))throw Error('Tanggal tidak valid: '+s);return d};
 const timestamp=v=>{const m=String(v??'').trim().match(/^(\d{4}-\d{2}-\d{2}|\d{1,2}[/-]\d{1,2}[/-]\d{4})[ T](\d{1,2}[:.]\d{2}(?:[:.]\d{2})?)$/);if(!m)throw Error('Waktu Absensi tidak valid: '+v);return [date(m[1]),time(m[2])]};
 const eligible=(e,d)=>e.lifecycle!=='archived'&&e.joined_on<=d&&(!e.ended_on||e.ended_on>=d);
 const key=(id,d)=>id+'|'+d;
 const sec=v=>v?v.split(':').reduce((a,b)=>a*60+Number(b),0):null;
 const metric=r=>({late:r.clock_in?Math.max(0,Math.floor((sec(r.clock_in)-28800)/60)):null,lateFlag:!!r.clock_in&&r.clock_in>'08:00:00',overtime:r.clock_out?Math.max(0,Math.floor((sec(r.clock_out)-57600)/60)):null,worked:r.clock_in&&r.clock_out?Math.floor((sec(r.clock_out)-sec(r.clock_in))/60):null});
 // Keep canonical values for CSV and database; compact display only.
 const displayDate=d=>d.split('-').reverse().join('/');
 const displayTime=t=>t?t.slice(0,5).replace(':','.'): '—';
 const displayMinutes=(n,partial=false)=>n==null?'—':partial&&n===0?'<1 mnt':n+' mnt';
 const statusLabel=s=>s==='belum_direkonsiliasi'?'Periksa HRD':statuses[s];
 const scanPair=scans=>{const unique=[...new Set(scans)].sort(),clock_in=unique.find(x=>x<='12:00:00')||null,clock_out=unique.filter(x=>x>'12:00:00').at(-1)||null;return {scans:unique,clock_in,clock_out,status:clock_in&&clock_out?'hadir':'belum_direkonsiliasi'}};
 // Resolve only exact names / codes. Explicit per-file selection overrides the name match, never date/scope.
 function parse(rows, employees, companies, month, previous=[], overrides={}){
  const hs=(rows[0]||[]).map(norm), idx=k=>hs.indexOf(norm(k)), native=idx('ID')>=0&&idx('Nama')>=0&&idx('Waktu Absensi')>=0;
  const manual=headers.every(h=>idx(h)>=0);
  if(!native&&!manual)throw Error('Format belum dikenal. Gunakan CSV mesin berkolom ID, Nama, Waktu Absensi atau template detail harian.');
  if(new Set(hs).size!==hs.length)throw Error('Header duplikat; periksa file.');
  const old=new Map(previous.map(r=>[key(r.employment_id,r.work_date),r])), groups=new Map(),error=[],unmatched=new Map(),counts={outside:0,blank:0,duplicate:0,protected:0}, seen=new Set();
  for(let i=1;i<rows.length;i++){
   const r=rows[i],v=k=>String(r[idx(k)]??'').trim(),line=i+1;
   try{
    if(r.length!==hs.length)throw Error('Jumlah kolom berbeda dari header.');
    if(!native&&!v('jam_masuk')&&!v('jam_keluar')&&!v('status')&&!v('catatan')){counts.blank++;continue}
    let d,t,e;
    if(native){
     [d,t]=timestamp(v('Waktu Absensi'));if(d.slice(0,7)!==month){counts.outside++;continue}
     const code=v('ID'),name=v('Nama'),k=code+'|'+nameKey(name);
     if(!code||!name||k.length>250)throw Error('ID dan Nama wajib diisi dan maksimal 250 karakter.');
     const candidates=employees.filter(x=>eligible(x,d)&&nameKey(x.full_name)===nameKey(name));
     const chosen=Object.hasOwn(overrides,k)?overrides[k]:null;
     const matches=chosen?employees.filter(x=>x.id===chosen&&eligible(x,d)):candidates.length>1?candidates.filter(x=>String(x.employee_code)===code):candidates;
     if(matches.length!==1){unmatched.set(k,{key:k,code,name,count:(unmatched.get(k)?.count||0)+1});throw Error('Nama/ID belum cocok: '+name+' ('+code+'). Pilih karyawan pada mapping sekali; pilihan yang disimpan digunakan untuk impor berikutnya.');}
     e=matches[0];const K=key(e.id,d),past=old.get(K);
     if(past?.source==='manual'){seen.add(K);continue}
     const group=groups.get(K)||{company_id:e.company_id,employment_id:e.id,work_date:d,source:'machine',notes:past?.notes||null,expected:past?.lock_version??null,source_key:k,scans:[...(past?.scans||[])]};
     if(group.source_key!==k)throw Error('Lebih dari satu identitas mesin untuk karyawan/tanggal yang sama.');
     if(group.scans.includes(t))counts.duplicate++;else group.scans.push(t);
     groups.set(K,group);
    }else{
     d=date(v('tanggal'));if(d.slice(0,7)!==month){counts.outside++;continue}
     const matches=employees.filter(x=>eligible(x,d)&&x.employee_code===v('kode_karyawan')&&norm(companies.find(c=>c.id===x.company_id)?.legal_name)===norm(v('perusahaan'))&&(!v('nama')||nameKey(x.full_name)===nameKey(v('nama'))));
     if(matches.length!==1)throw Error('Kode/nama/perusahaan tidak cocok atau tanggal di luar masa kerja.');
     e=matches[0];const K=key(e.id,d),past=old.get(K);
     if(groups.has(K))throw Error('Karyawan dan tanggal duplikat.');
     const clock_in=time(v('jam_masuk')),clock_out=time(v('jam_keluar')),status=v('status').toLowerCase().replaceAll(' ','_')||(clock_in&&clock_out?'hadir':'belum_direkonsiliasi');
     if(!statuses[status]||(clock_in&&clock_out&&clock_in>clock_out))throw Error('Status atau urutan jam tidak valid.');
     groups.set(K,{company_id:e.company_id,employment_id:e.id,work_date:d,clock_in,clock_out,status,notes:v('catatan')||null,source:'manual',scans:past?.scans||[],expected:past?.lock_version??null});
    }
   }catch(err){error.push('Baris '+line+': '+err.message)}
  }
  counts.protected=seen.size;
  const result=[];for(const [k,g] of groups){
   if(g.source==='machine'){
    Object.assign(g,scanPair(g.scans));
    const past=old.get(k);if(past&&past.source_key===g.source_key&&JSON.stringify([...(past.scans||[])].sort())===JSON.stringify(g.scans))continue;
   }
   result.push(g);
  }
  return {result,error,unmatched:[...unmatched.values()],counts,native};
 }
 return {statuses,headers,norm,time,date,timestamp,eligible,metric,displayDate,displayTime,displayMinutes,statusLabel,scanPair,parse,key};
})();
if(typeof module!=='undefined'&&module.exports)module.exports=DailyAttendance;
if(typeof document!=='undefined'&&typeof attendance==='function'){
 const D=DailyAttendance, legacy=attendance;
 let cache=null,tab='daily',employeeFilter='',dateFilter='',statusFilter='',pageNo=1;
 const scopeKey=()=>[user?.id,month,company,generation].join('|');
 const emps=()=>data.employments.filter(inScope);
 const refresh=()=>{cache=null;render()};
 async function readDaily(token){
  try{
   const rows=[];for(let start=0;;start+=500){
    let q=api.from('attendance_daily').select('*').gte('work_date',monthDate()).lt('work_date',periodEnd()).order('work_date').order('id');if(company!=='all')q=q.eq('company_id',company);
    const batch=await fetchRows(q.range(start,start+499));if(cache?.token!==token||scopeKey()!==token)return;
    rows.push(...batch);if(batch.length<500)break;
   }cache.rows=rows;
  }catch(err){if(cache?.token!==token||scopeKey()!==token)return;cache.error=err.message}
  if(page==='attendance'&&scopeKey()===token)render();
 }
 function dailyRows(){return cache?.rows||[]}
 const fmtTime=v=>v?'<span title="'+esc(v)+'">'+esc(D.displayTime(v))+'</span>':'—';
 const statusBadge=r=>'<span class="daily-status '+(r.status==='hadir'?'ok':r.status==='belum_direkonsiliasi'?'review':'')+'">'+esc(D.statusLabel(r.status))+'</span>';
 const lateText=r=>{const m=D.metric(r);return '<span class="'+(m.lateFlag?'daily-late':'')+'">'+esc(D.displayMinutes(m.late,m.lateFlag))+'</span>'};
 const overtimeText=r=>esc(D.displayMinutes(D.metric(r).overtime,!!r.clock_out&&r.clock_out>'16:00:00'));
 function visibleRows(){return dailyRows().filter(r=>(!employeeFilter||r.employment_id===employeeFilter)&&(!dateFilter||r.work_date===dateFilter)&&(!statusFilter||r.status===statusFilter))}
 function legacyMarkup(){const t=document.createElement('template');t.innerHTML=legacy();const cards=[...t.content.querySelectorAll('.section-card')];return (tab==='monthly'?cards.slice(1,2):cards.filter((_,i)=>i!==1)).map(x=>x.outerHTML).join('')}
 attendance=function(){
  const token=scopeKey();if(cache?.token!==token){cache={token,rows:null,error:null};setTimeout(()=>{if(cache?.token===token&&scopeKey()===token)readDaily(token)},0)}
  const rows=visibleRows(),total=rows.length,per=50,max=Math.max(1,Math.ceil(total/per));pageNo=Math.min(pageNo,max);
  const actionbar=heading('Absensi','Data kehadiran dan rekonsiliasi harian.',filters()+button('daily-template','Unduh template','','secondary')+button('daily-import','Impor CSV mesin','','')+button('daily-edit','Tambah absensi','','secondary'));
  const tabs='<div class="daily-tabs" role="tablist">'+[['daily','Detail harian'],['monthly','Rekap bulanan lama'],['device','Perangkat & mapping']].map(([k,v])=>'<button class="btn '+(tab===k?'':'secondary')+'" role="tab" aria-selected="'+(tab===k)+'" data-action="daily-tab" data-id="'+k+'">'+v+'</button>').join('')+'</div>';
  if(tab!=='daily')return actionbar+tabs+(tab==='monthly'?'<div class="card section-card"><p class="muted">Rekap versi lama tetap terpisah dari detail harian.</p>'+button('attendance-import','Impor rekap lama')+button('attendance-template','Template lama')+button('attendance-export','Unduh rekap')+button('attendance-pdf','Unduh PDF')+'</div>':'')+legacyMarkup();
  if(cache.error)return actionbar+tabs+'<section class="card section-card"><p>Detail harian belum dapat dimuat: '+esc(cache.error)+'</p><p class="muted">Aktifkan migrasi database atau coba muat ulang. Rekap bulanan lama tetap tersedia.</p>'+button('daily-retry','Coba lagi')+'</section>';
  if(!cache.rows)return actionbar+tabs+'<div class="card section-card" role="status">Memuat detail harian…</div>';
  const all=dailyRows(),n=s=>all.filter(x=>x.status===s).length;
  const summary='<div class="daily-stats">'+[['Catatan harian',all.length],['Hadir',n('hadir')],['Terlambat',all.filter(r=>D.metric(r).lateFlag).length],['Perlu diperiksa HRD',n('belum_direkonsiliasi')]].map(([label,v])=>tiny(label,v)).join('')+'</div>';
  const filter='<div class="daily-filters"><label>Karyawan<select class="select" id="daily-employee"><option value="">Semua karyawan</option>'+options(emps(),e=>e.full_name,employeeFilter,'')+'</select></label><label>Tanggal<input class="field" id="daily-date" type="date" min="'+monthDate()+'" max="'+month+'-'+new Date(Date.UTC(+month.slice(0,4),+month.slice(5),0)).getUTCDate()+'" value="'+esc(dateFilter)+'"></label><label>Status<select class="select" id="daily-status"><option value="">Semua status</option>'+Object.entries(D.statuses).map(([v,l])=>'<option value="'+v+'" '+(v===statusFilter?'selected':'')+'>'+esc(D.statusLabel(v))+'</option>').join('')+'</select></label>'+button('daily-export','Unduh detail')+'</div>';
  const columns=['No.','Nama','Perusahaan','Tanggal','Masuk','Keluar','Status','Telat','Lembur','Aksi'];
  const cells=(r,i)=>{const e=get('employments',r.employment_id);return [String((pageNo-1)*per+i+1),'<strong>'+esc(e?.full_name||'Karyawan')+'</strong>',esc(comp(r.company_id)),esc(D.displayDate(r.work_date)),fmtTime(r.clock_in),fmtTime(r.clock_out),statusBadge(r),lateText(r),overtimeText(r),button('daily-edit','Edit',r.id)]};
  return actionbar+tabs+summary+'<section class="card section-card daily-card">'+filter+'<div class="daily-scroll" tabindex="0" aria-label="Tabel absensi harian, geser untuk kolom lain"><table class="daily-table"><thead><tr>'+columns.map(x=>'<th scope="col">'+x+'</th>').join('')+'</tr></thead><tbody>'+rows.slice((pageNo-1)*per,pageNo*per).map((r,i)=>'<tr>'+cells(r,i).map(x=>'<td>'+x+'</td>').join('')+'</tr>').join('')+'</tbody></table></div>'+(total?'':'<p class="muted">Belum ada catatan harian. Impor file mesin atau tambah absensi. Hari tanpa data tidak dianggap alpa.</p>')+'<div class="daily-pagination"><span>'+total+' catatan · Halaman '+pageNo+' / '+max+'</span>'+button('daily-prev','Sebelumnya')+button('daily-next','Berikutnya')+'</div></section>';
 };
 function dailyTemplate(){
  const result=[D.headers];const end=periodEnd();for(const e of emps().sort((a,b)=>a.full_name.localeCompare(b.full_name)))for(let d=monthDate();d<end;d=new Date(Date.parse(d+'T00:00:00Z')+86400000).toISOString().slice(0,10))if(D.eligible(e,d))result.push([comp(e.company_id),e.employee_code,e.full_name,d,'','','','']);
  csvDownload('template-absensi-harian-'+month+'.csv',result);
 }
 function dailyExport(){
  csvDownload('detail-absensi-harian-'+month+'.csv',[D.headers,...visibleRows().map(r=>[comp(r.company_id),get('employments',r.employment_id)?.employee_code,get('employments',r.employment_id)?.full_name,r.work_date,r.clock_in,r.clock_out,r.status,r.notes])]);
 }
 function edit(id){
  if(!cache?.rows)throw Error('Tunggu detail harian dimuat.');
  const r=dailyRows().find(x=>x.id===id),token=scopeKey();if(id&&!r)throw Error('Data berubah, muat ulang.');const opts=Object.entries(D.statuses).map(([v,l])=>'<option value="'+v+'" '+(v===(r?.status||'belum_direkonsiliasi')?'selected':'')+'>'+esc(D.statusLabel(v))+'</option>').join('');
  dialog(r?'Edit absensi harian':'Tambah absensi harian','<form id="daily-edit-form"><div class="live-forms">'+select('employee','Karyawan',options(emps(),e=>e.full_name+' · '+comp(e.company_id),r?.employment_id||employeeFilter,''))+input('date','Tanggal',r?.work_date||dateFilter||monthDate(),'date','required min="'+monthDate()+'" max="'+month+'-'+new Date(Date.UTC(+month.slice(0,4),+month.slice(5),0)).getUTCDate()+'"')+input('clockin','Jam masuk',r?.clock_in||'','time','step="1"')+input('clockout','Jam keluar',r?.clock_out||'','time','step="1"')+select('status','Status',opts)+note('notes','Catatan',r?.notes||'')+'</div>'+(r?.scans?.length?'<p class="muted">Scan asli: '+esc(r.scans.join(', '))+'</p>':'')+'<div class="modal-actions">'+button('close','Batal')+'<button class="btn" type="submit">Simpan</button></div></form>');
  const f=$('#daily-edit-form');if(r){f.elements.employee.disabled=true;f.elements.date.disabled=true}
  f.onsubmit=async ev=>{ev.preventDefault();const b=ev.submitter;b.disabled=true;try{
   if(scopeKey()!==token)throw Error('Cakupan berubah; buka ulang form.');
   const e=get('employments',f.elements.employee.value),d=D.date(f.elements.date.value),clock_in=D.time(f.elements.clockin.value),clock_out=D.time(f.elements.clockout.value);
   if(!e||!inScope(e)||!D.eligible(e,d)||d.slice(0,7)!==month)throw Error('Karyawan/tanggal di luar cakupan.');
   if(clock_in&&clock_out&&clock_in>clock_out)throw Error('Jam keluar harus setelah jam masuk.');
   const old=dailyRows().find(x=>x.employment_id===e.id&&x.work_date===d);
   if(old&&!r)throw Error('Data tanggal ini sudah ada. Gunakan Edit.');
   await rpc('save_attendance_daily',{p_rows:[{company_id:e.company_id,employment_id:e.id,work_date:d,clock_in,clock_out,status:f.elements.status.value,notes:f.elements.notes.value||null,source:'manual',scans:old?.scans||[],expected:r?.lock_version??null}]});
   close();refresh();toast('Absensi harian tersimpan.');
  }catch(err){fail(err);b.disabled=false}};
 }
 async function importDaily(){
  if(!cache?.rows)throw Error('Tunggu detail harian dimuat.');
  const token=scopeKey();let raw,overrides=Object.create(null); const identities=await rpc('attendance_daily_identities',{});if(scopeKey()!==token||page!=='attendance')return;const persisted=Object.create(null);for(const row of identities||[]){if(emps().some(e=>e.id===row.employment_id&&e.joined_on<periodEnd()&&(!e.ended_on||e.ended_on>=monthDate())))persisted[row.source_key]=row.employment_id;}
  dialog('Impor absensi harian','<p class="muted">Unggah CSV asli mesin (ID, Nama, Waktu Absensi) atau template detail harian. Pilih periode yang sesuai; jam masuk adalah scan paling awal hingga 12.00; jam pulang scan terakhir setelah 12.00. Masuk setelah 08.00 dihitung telat, pulang setelah 16.00 dihitung lembur. Scan ganda diabaikan dan scan tidak lengkap ditandai Periksa HRD. Kolom status mesin tidak digunakan.</p><form id="daily-import-form"><label>File CSV<input class="field" type="file" name="file" accept=".csv,text/csv" required></label><div class="modal-actions"><button class="btn" type="submit">Pratinjau</button></div></form><div id="daily-preview"></div>');
  const f=$('#daily-import-form'),out=$('#daily-preview');
  let fileRevision=0;
  f.elements.file.addEventListener('change',()=>{fileRevision++;raw=null;out.replaceChildren()});
  const preview=()=>{if(scopeKey()!==token)throw Error('Cakupan berubah. Buka ulang impor.');const p=D.parse(raw,emps(),data.companies,month,dailyRows(),overrides);
   out.innerHTML='<h3>Pratinjau impor</h3><p>'+p.result.length+' hari siap · '+p.error.length+' baris bermasalah · '+p.counts.outside+' scan/baris di luar periode · '+p.counts.duplicate+' scan duplikat · '+p.result.filter(r=>r.status==='belum_direkonsiliasi').length+' perlu diperiksa HRD · '+p.counts.protected+' hari koreksi manual dilindungi.</p>'+p.unmatched.map(x=>'<label>'+esc(x.name)+' · ID '+esc(x.code)+' ('+x.count+' scan)<select class="select daily-map" data-key="'+esc(x.key)+'"><option value="">Pilih karyawan yang benar</option>'+options(emps(),e=>e.full_name+' · '+comp(e.company_id),overrides[x.key]||'','')+'</select></label>').join('')+(p.error.length?'<details open><summary>Periksa baris bermasalah</summary><ul>'+p.error.slice(0,40).map(x=>'<li>'+esc(x)+'</li>').join('')+'</ul></details>':'')+'<div class="daily-scroll"><table class="daily-table"><thead><tr><th>Nama</th><th>Tanggal</th><th>Masuk</th><th>Keluar</th><th>Status</th><th>Telat</th><th>Lembur</th></tr></thead><tbody>'+p.result.slice(0,25).map(r=>'<tr><td>'+esc(get('employments',r.employment_id)?.full_name)+'</td><td>'+esc(D.displayDate(r.work_date))+'</td><td>'+fmtTime(r.clock_in)+'</td><td>'+fmtTime(r.clock_out)+'</td><td>'+statusBadge(r)+'</td><td>'+lateText(r)+'</td><td>'+overtimeText(r)+'</td></tr>').join('')+'</tbody></table></div>'+(p.result.length>25?'<p class="muted">Pratinjau 25 dari '+p.result.length+' hari.</p>':'')+(p.result.length&&!p.error.length&&p.result.length<=1000?'<button type="button" class="btn" id="daily-commit">Simpan '+p.result.length+' hari</button>':p.result.length>1000?'<p>Pilih cakupan perusahaan lebih sempit (maksimum 1000 hari).</p>':'');
   out.querySelectorAll('.daily-map').forEach(s=>s.onchange=()=>{overrides[s.dataset.key]=s.value;preview()});
   const b=$('#daily-commit');if(b)b.onclick=async()=>{if(scopeKey()!==token)return fail(Error('Cakupan berubah.'));b.disabled=true;try{const n=await rpc('save_attendance_daily',{p_rows:p.result});close();refresh();toast(n+' hari tersimpan.')}catch(err){fail(err);b.disabled=false}};
  };
  f.onsubmit=async ev=>{ev.preventDefault();const revision=++fileRevision;out.replaceChildren();try{const file=f.elements.file.files[0];if(!file||file.size>2000000)throw Error('Pilih CSV maksimal 2 MB.');const contents=await file.text();if(revision!==fileRevision||!f.isConnected)return;raw=csvRows(contents);overrides=Object.assign(Object.create(null),persisted);preview()}catch(err){if(revision===fileRevision&&f.isConnected)out.textContent=err.message}};
 }
 document.addEventListener('change',e=>{const id=e.target.id;if(id==='month'||id==='scope'){employeeFilter='';dateFilter='';statusFilter='';pageNo=1;if(page==='attendance'&&id==='scope')render();return}if(id==='daily-employee')employeeFilter=e.target.value;else if(id==='daily-date')dateFilter=e.target.value;else if(id==='daily-status')statusFilter=e.target.value;else return;pageNo=1;render()});
 document.addEventListener('click',e=>{const b=e.target.closest('[data-action^="daily-"]');if(!b)return;const {action,id}=b.dataset;try{switch(action){case'daily-tab':tab=id;render();break;case'daily-retry':refresh();break;case'daily-template':dailyTemplate();break;case'daily-export':dailyExport();break;case'daily-import':importDaily().catch(fail);break;case'daily-edit':edit(id);break;case'daily-prev':pageNo=Math.max(1,pageNo-1);render();break;case'daily-next':pageNo++;render();break}}catch(err){fail(err)}});
 // A cached auth session can finish rendering before this deferred script runs.
 if(page==='attendance'&&data.profile&&Array.isArray(data.employments))render();
}
