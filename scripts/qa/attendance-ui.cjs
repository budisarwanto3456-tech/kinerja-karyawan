const { chromium }=require('playwright');
const fs=require('node:fs'),assert=require('node:assert/strict');
(async()=>{
 const {db,query,setUser,owner,c1,c2,e1,e2}=await require('./db-setup.cjs')();
 await setUser(owner);
 const bundled=require('@sparticuz/chromium').default; const browser=await chromium.launch({executablePath:await bundled.executablePath(),headless:true,args:bundled.args});
 const page=await browser.newPage({viewport:{width:1440,height:900}});const errors=[];
 await page.clock.setFixedTime(new Date('2026-12-21T07:00:00Z'));
 // Test-only adapter: browser invokes the real SQL/RPCs under the authenticated
 // PostgreSQL role in an in-memory database. No production credentials or URLs.
 const ident=x=>{if(!/^[a-z_][a-z0-9_]*$/.test(x))throw Error('Invalid identifier');return '"'+x+'"'};
 await page.exposeFunction('__testSelect',async({table,cols,filters,sort,range})=>{
  try{let params=[],qs=[];
   for(const [op,k,v] of filters){const col=ident(k);if(op==='in'){params.push(v);qs.push(col+'::text = any($'+params.length+'::text[])')}else{params.push(v);qs.push(col+({eq:'=',gte:'>=',lt:'<'})[op]+'$'+params.length)}}
   const select=cols==='*'?'*':cols.split(',').map(ident).join(',');
   let sql='select '+select+' from public.'+ident(table)+(qs.length?' where '+qs.join(' and '):'')+(sort.length?' order by '+sort.map(([k,asc])=>ident(k)+(asc?' asc':' desc')).join(','):'')+(range?' offset '+Number(range[0])+' limit '+(Number(range[1])-Number(range[0])+1):'');
   const rows=await query('select to_jsonb(t) as row from ('+sql+') t',params);
   return {data:rows.map(r=>r.row),error:null}
  }catch(e){return {data:null,error:{message:e.message}}}
 });
 await page.exposeFunction('__testRpc',async(n,p)=>{
  try{if(n==='attendance_daily_identities')return {data:await query('select * from public.attendance_daily_identities()'),error:null};
   if(n==='save_attendance_daily')return {data:(await query('select public.save_attendance_daily($1::jsonb) as n',[JSON.stringify(p.p_rows)]))[0].n,error:null};
   if(n==='hr_save_overtime_entry')return {data:(await query('select public.hr_save_overtime_entry($1::uuid,$2::uuid,$3::int,$4::uuid,$5::uuid,$6::date,$7::text,$8::text,$9::numeric,$10::numeric,$11::text,$12::text) as id',[p.p_company,p.p_id,p.p_expected,p.p_employee,p.p_rate_id,p.p_date,p.p_description,p.p_unit,p.p_quantity,p.p_rate,p.p_status,p.p_notes]))[0].id,error:null};
   throw Error('Unexpected RPC '+n)
  }catch(e){return {data:null,error:{message:e.message}}}
 });
 page.on('pageerror',e=>{errors.push(e.message);console.error('PAGE ERROR',e.message)});
 // Intercept every request; no real Supabase or external network.
 await page.route('**/*',async route=>{
 const url=new URL(route.request().url());
 if(url.hostname==='cdn.jsdelivr.net')return route.fulfill({contentType:'application/javascript',body:`
 class Query {constructor(t){this.table=t;this.cols='*';this.filters=[];this.sort=[];this.limits=null;}select(c){this.cols=c||'*';return this}eq(k,v){this.filters.push(['eq',k,v]);return this}gte(k,v){this.filters.push(['gte',k,v]);return this}lt(k,v){this.filters.push(['lt',k,v]);return this}in(k,v){this.filters.push(['in',k,v]);return this}order(k,o={}){this.sort.push([k,o.ascending!==false]);return this}range(a,b){this.limits=[a,b];return this}then(resolve,reject){return window.__testSelect({table:this.table,cols:this.cols,filters:this.filters,sort:this.sort,range:this.limits}).then(resolve,reject)}}
 window.supabase={createClient:()=>({auth:{getSession:async()=>({data:{session:{}}}),getUser:async()=>({data:{user:{id:'${owner}'}}}),onAuthStateChange:()=>{},signOut:async()=>({})},from:t=>new Query(t),rpc:(n,p)=>window.__testRpc(n,p)})};

 `});
 if(url.hostname!=='local.test')return route.abort();
 const path=url.pathname.slice(1)||'index.html';if(fs.existsSync(path)&&fs.statSync(path).isFile()){const ext=path.split('.').pop();return route.fulfill({contentType:({html:'text/html',js:'application/javascript',css:'text/css',webmanifest:'application/manifest+json'})[ext]||'application/octet-stream',body:fs.readFileSync(path)})}return route.fulfill({status:404,body:''});
 });
 const wait=async(sel)=>page.locator(sel).waitFor({timeout:10000});
 const check=async(label,fn)=>{await fn();console.log('UI PASS',label)};
 await page.goto('http://local.test/?page=attendance');await wait('.welcome-splash');try{await wait('.daily-table')}catch(e){console.log('BODY',await page.locator('body').innerText());throw e}
 await check('initial daily table + empty state',async()=>{assert(await page.getByText('Belum ada catatan harian.',{exact:false}).isVisible())});
 const csv='ID,Nama,Waktu Absensi,Status\n123,Unknown,03/12/2026 08.00.00,in\n123,Unknown,03/12/2026 16.30.00,out';
 const preview=async(csv)=>{await page.getByRole('button',{name:'Impor CSV mesin'}).click();await wait('#daily-import-form');await page.locator('input[type=file]').setInputFiles({name:'test.csv',mimeType:'text/csv',buffer:Buffer.from(csv)});await page.getByRole('button',{name:'Pratinjau',exact:true}).click();await wait('#daily-preview h3')};
 await check('unknown machine identity requires mapping before save',async()=>{await preview(csv);assert.equal(await page.locator('#daily-commit').count(),0);await page.locator('.daily-map').selectOption(e1);await wait('#daily-commit');assert(await page.locator('#daily-preview').getByText('08.00',{exact:true}).isVisible());await page.locator('#daily-commit').click();await page.locator('.daily-card tbody tr').waitFor()});
 await check('daily table after import shows one row',async()=>{assert.equal(await page.locator('.daily-card tbody tr').count(),1);assert(await page.locator('.daily-card tbody').getByText('TEST ONE').isVisible());assert(await page.locator('.daily-card').getByText('16.30',{exact:true}).isVisible())});
 await check('compact columns, date, time, zero late and overtime',async()=>{
  assert.deepEqual(await page.locator('.daily-card th').allTextContents(),['No.','Nama','Perusahaan','Tanggal','Masuk','Keluar','Status','Telat','Lembur','Aksi']);
  const td=await page.locator('.daily-card tbody tr td').allTextContents();
  assert.deepEqual(td.slice(3,9),['03/12/2026','08.00','16.30','Hadir','0 mnt','30 mnt']);
 });
 await check('repeated import has no new rows',async()=>{await preview(csv);assert.equal(await page.locator('#daily-commit').count(),0);assert(await page.locator('#daily-preview').getByText('0 hari siap',{exact:false}).isVisible());await page.getByRole('button',{name:'Tutup',exact:true}).click()});
 await check('changing file invalidates previous preview',async()=>{await preview('ID,Nama,Waktu Absensi,Status\nE1,TEST ONE,04/12/2026 08.00.00,in');await wait('#daily-commit');await page.locator('input[type=file]').setInputFiles({name:'other.csv',mimeType:'text/csv',buffer:Buffer.from('invalid')});assert.equal(await page.locator('#daily-commit').count(),0);await page.getByRole('button',{name:'Tutup',exact:true}).click()});
 await check('manual correction persisted',async()=>{await page.locator('.daily-card').getByRole('button',{name:'Edit',exact:true}).click();await wait('#daily-edit-form');await page.locator('[name=clockin]').fill('08:10:00');await page.locator('[name=notes]').fill('Synthetic correction');await page.getByRole('button',{name:'Simpan',exact:true}).click();await page.locator('.daily-card').getByText('08.10',{exact:true}).waitFor()});
 await check('manual correction protected against reimport',async()=>{await preview(csv);assert.equal(await page.locator('#daily-commit').count(),0);assert(await page.locator('#daily-preview').getByText('1 hari koreksi manual dilindungi',{exact:false}).isVisible());await page.getByRole('button',{name:'Tutup',exact:true}).click()});
 await check('company scope filters records',async()=>{await page.locator('#scope').selectOption(c2);await wait('.daily-card');assert.equal(await page.locator('.daily-card tbody tr').count(),0);await page.locator('#scope').selectOption('all');await page.locator('.daily-card tbody tr').waitFor()});
 await check('incomplete scans flagged and HRD filter isolates them',async()=>{
  await preview('ID,Nama,Waktu Absensi,Status\nE1,TEST ONE,05/12/2026 08.15.00,in\nE1,TEST ONE,05/12/2026 08.15.00,in\nE1,TEST ONE,06/12/2026 16.30.00,out');
  assert(await page.locator('#daily-preview').getByText('2 perlu diperiksa HRD',{exact:false}).isVisible());
  assert(await page.locator('#daily-preview').getByText('1 scan duplikat',{exact:false}).isVisible());
  await page.locator('#daily-commit').click();
  await page.locator('.daily-card tbody tr').nth(2).waitFor();
  await page.locator('#daily-status').selectOption('belum_direkonsiliasi');
  assert.equal(await page.locator('.daily-card tbody tr').count(),2);
  assert.deepEqual((await page.locator('.daily-card tbody tr').first().locator('td').allTextContents()).slice(3,9),['05/12/2026','08.15','—','Periksa HRD','15 mnt','—']);
  assert.deepEqual((await page.locator('.daily-card tbody tr').nth(1).locator('td').allTextContents()).slice(3,9),['06/12/2026','—','16.30','Periksa HRD','—','30 mnt']);
  await page.locator('#daily-from').fill('2026-12-05');await page.locator('#daily-to').fill('2026-12-05');assert.equal(await page.locator('.daily-card tbody tr').count(),1);
  await page.locator('#daily-employee').selectOption(e2);assert.equal(await page.locator('.daily-card tbody tr').count(),0);
  await page.locator('#daily-employee').selectOption(e1);assert.equal(await page.locator('.daily-card tbody tr').count(),1);
  await page.locator('#daily-to').fill('2026-12-06');assert.equal(await page.locator('.daily-card tbody tr').count(),2);await page.getByRole('button',{name:'Reset filter'}).click();
  assert.equal(await page.locator('.daily-card tbody tr').count(),3);
 });
 await check('unified views filter the same rows; old recap and device tab absent',async()=>{
  assert.equal(await page.getByRole('tab',{name:'Rekap bulanan lama'}).count(),0);
  assert.equal(await page.getByRole('tab',{name:'Perangkat & mapping'}).count(),0);
  await page.getByRole('tab',{name:'Harian',exact:true}).click();await page.locator('#daily-anchor').fill('2026-12-05');assert.equal(await page.locator('.daily-card tbody tr').count(),1);
  await page.getByRole('tab',{name:'Pekanan',exact:true}).click();assert.equal(await page.locator('.daily-card tbody tr').count(),3);
  await page.getByRole('tab',{name:'Bulanan',exact:true}).click();assert.equal(await page.locator('.daily-card tbody tr').count(),3);
 });
 await check('single-month CSV auto-detects period and displays rows after saving',async()=>{
  await preview('ID,Nama,Waktu Absensi,Status\nE1,TEST ONE,02/01/2027 08.00.00,in');
  await wait('#daily-commit');assert((await page.locator('#daily-preview h3').innerText()).includes('2027-01'));
  await page.locator('#daily-commit').click();await page.locator('.daily-card tbody').getByText('02/01/2027',{exact:true}).waitFor();
  assert.equal(await page.locator('#month').inputValue(),'2027-01');assert.equal(await page.locator('.daily-card tbody tr').count(),1);
 });

 await check('cross-year range includes both months, can edit prior month, protects manual correction',async()=>{
  await page.locator('#daily-from').fill('2026-12-03');
  await page.locator('#daily-to').fill('2027-01-02');
  await page.locator('.daily-card tbody').getByText('03/12/2026',{exact:true}).waitFor();
  assert.equal(await page.locator('.daily-card tbody tr').count(),4);
  assert(await page.locator('.daily-card tbody').getByText('02/01/2027',{exact:true}).isVisible());
  const downloaded=page.waitForEvent('download');await page.getByRole('button',{name:'Unduh detail',exact:true}).click();const download=await downloaded;assert.equal(download.suggestedFilename(),'detail-absensi-2026-12-03_2027-01-02.csv');
  const csv=fs.readFileSync(await download.path(),'utf8');assert(csv.includes('2026-12-03')&&csv.includes('2027-01-02'));
  await page.locator('.daily-card tbody tr').filter({hasText:'03/12/2026'}).getByRole('button',{name:'Edit',exact:true}).click();
  await page.locator('[name=notes]').fill('Corrected across months');await page.getByRole('button',{name:'Simpan',exact:true}).click();await wait('.daily-card');
  assert.equal(await page.locator('.daily-card tbody tr').count(),4);
  await page.locator('#daily-from').fill('2026-12-05');await wait('.daily-card');assert.equal(await page.locator('.daily-card tbody tr').count(),3);
  await preview('ID,Nama,Waktu Absensi,Status\nE1,TEST ONE,03/12/2026 08.00.00,in');
  assert(await page.locator('#daily-preview').getByText('1 hari koreksi manual dilindungi',{exact:false}).isVisible());await page.getByRole('button',{name:'Tutup',exact:true}).click();
  await page.getByRole('button',{name:'Reset filter'}).click();await wait('.daily-card');assert.equal(await page.locator('.daily-card tbody tr').count(),1);
 });
 await check('assessment table layout, filters, CSV and existing scoring action',async()=>{
  await page.locator('[data-action=nav][data-id=assessments]').first().click();await wait('.assessment-card');
  // UI-only fixture in the isolated test browser, never production; test scoring presentation without changing KPI tables.
  await page.evaluate(({e1,e2,c1,c2})=>{
   data.employee_assignments=[{id:'test-assignment-1',employment_id:e1,company_id:c1,active:true,valid_from:'2026-12-01'},{id:'test-assignment-2',employment_id:e2,company_id:c2,active:true,valid_from:'2026-12-01'}];data.rosters=[{id:'test-roster',assignment_id:'test-assignment-1'}];data.assessments=[{roster_id:'test-roster',status:'completed',final_score:91,grade_label:'A'}];render();
  },{e1,e2,c1,c2});
  assert.deepEqual(await page.locator('.assessment-card th').allTextContents(),['No.','Nama','Kode','Perusahaan','Jabatan','Periode','Status','Skor','Predikat','Aksi']);
  assert.equal(await page.locator('.assessment-card tbody tr').count(),2);
  assert(await page.locator('.assessment-card').getByRole('button',{name:'Edit nilai'}).isVisible());
  await page.locator('#assessment-status').selectOption('completed');assert.equal(await page.locator('.assessment-card tbody tr').count(),1);
  await page.locator('#assessment-employee').selectOption(e2);assert.equal(await page.locator('.assessment-card tbody tr').count(),0);
  await page.getByRole('button',{name:'Reset filter'}).click();assert.equal(await page.locator('.assessment-card tbody tr').count(),2);
  const downloading=page.waitForEvent('download');await page.getByRole('button',{name:'Unduh detail',exact:true}).click();const exportFile=await downloading;assert.equal(exportFile.suggestedFilename(),'penilaian-bulanan-2027-01.csv');
  assert(fs.readFileSync(await exportFile.path(),'utf8').includes('TEST ONE'));
  await page.locator('[data-action=nav][data-id=attendance]').first().click();await wait('.daily-card');
 });
 await check('payroll calculator uses completed scores, per-employee allowance, CSV, no duplicate employee',async()=>{
  await page.locator('[data-action=nav][data-id=payroll]').first().click();await wait('.payroll-card');
  await page.evaluate(({e1,e2,c1,c2})=>{
   data.employee_assignments=[{id:'test-assignment-1',employment_id:e1,company_id:c1,active:true,valid_from:'2026-12-01'},{id:'test-assignment-2',employment_id:e2,company_id:c2,active:true,valid_from:'2026-12-01'}];data.rosters=[{id:'test-roster-1',assignment_id:'test-assignment-1'},{id:'test-roster-2',assignment_id:'test-assignment-2'}];data.assessments=[{roster_id:'test-roster-1',status:'completed',final_score:56},{roster_id:'test-roster-2',status:'draft',final_score:87}];render();
  },{e1,e2,c1,c2});
  assert.equal(await page.locator('.payroll-card tbody tr').count(),2);
  const first=page.locator('[data-payroll-row="'+e1+'"]'),second=page.locator('[data-payroll-row="'+e2+'"]');
  assert.equal(await first.locator('[data-payroll-amount]').innerText(),'Rp 168.000');assert.equal(await second.locator('[data-payroll-amount]').innerText(),'—');
  await page.locator('#payroll-base').fill('400000');assert.equal(await first.locator('[data-payroll-amount]').innerText(),'Rp 224.000');
  await first.locator('.payroll-override').fill('300000');assert.equal(await first.locator('[data-payroll-amount]').innerText(),'Rp 168.000');
  await page.evaluate(()=>{data.assessments[1].status='completed';render()});assert.equal(await second.locator('[data-payroll-amount]').innerText(),'Rp 348.000');
  await second.locator('.payroll-override').fill('300000');assert.equal(await second.locator('[data-payroll-amount]').innerText(),'Rp 261.000');
  await page.locator('#payroll-employee').selectOption(e1);assert.equal(await page.locator('.payroll-card tbody tr').count(),1);
  const downloading=page.waitForEvent('download');await page.getByRole('button',{name:'Unduh CSV',exact:true}).click();const file=await downloading;const csv=fs.readFileSync(await file.path(),'utf8');assert(csv.includes('168000')&&!csv.includes('TEST TWO'));
  await page.locator('#payroll-employee').selectOption('');
  await page.evaluate(({e1,c1})=>{data.employee_assignments.push({id:'test-assignment-3',employment_id:e1,company_id:c1,active:true,valid_from:'2026-12-01'});render()},{e1,c1});
  assert.equal(await page.locator('.payroll-card tbody tr').count(),2);assert.equal(await first.locator('[data-payroll-amount]').innerText(),'—');
  await first.locator('.payroll-assignment').selectOption('test-assignment-1');assert.equal(await first.locator('[data-payroll-amount]').innerText(),'Rp 168.000');
  assert.deepEqual(await page.evaluate(()=>[payrollAmount(300000,100),payrollAmount(300000,87),payrollAmount(300000,56),payrollAmount(300000,0),payrollAmount(300000,null),payrollAmount(300000,101)]),[300000,261000,168000,0,null,null]);
  await page.locator('[data-action=nav][data-id=attendance]').first().click();await wait('.daily-card');
 });
 await check('overtime pulls live attendance across months, flags incomplete scans, no payment created',async()=>{
  await page.locator('[data-action=nav][data-id=overtime]').first().click();await wait('.overtime-card');
  await page.locator('#ot-from').fill('2026-12-03');await page.locator('#ot-to').fill('2027-01-02');
  await page.locator('.overtime-card tbody').getByText('03/12/2026',{exact:true}).waitFor();
  assert.equal(await page.locator('.overtime-card tbody tr').count(),2);
  assert(await page.locator('.overtime-card tbody tr').filter({hasText:'03/12/2026'}).getByText('30 mnt',{exact:true}).isVisible());
  assert(await page.locator('.overtime-card tbody tr').filter({hasText:'06/12/2026'}).getByText('Periksa HRD',{exact:true}).isVisible());
  assert.equal((await query('select count(*)::int as n from public.overtime_entries'))[0].n,0);
  await page.locator('#ot-employee').selectOption(e2);assert.equal(await page.locator('.overtime-card tbody tr').count(),0);
  await page.locator('#ot-employee').selectOption(e1);assert.equal(await page.locator('.overtime-card tbody tr').count(),2);
  const dl=page.waitForEvent('download');await page.getByRole('button',{name:'Unduh detail',exact:true}).click();const file=await dl;assert(fs.readFileSync(await file.path(),'utf8').includes('1800'));
 });
 await check('overtime source prefill and payment requires explicit save; duplicate hourly record not offered',async()=>{
  await page.locator('.overtime-card').getByRole('button',{name:'Catat lembur',exact:true}).click();await wait('#overtimeform');
  assert.equal(await page.locator('#overtimeform [name=quantity]').inputValue(),'0.5');assert.equal(await page.locator('#overtimeform [name=date]').inputValue(),'2026-12-03');
  assert.equal(await page.locator('#overtimeform [name=employee]').inputValue(),e1);
  await page.locator('#overtimeform [name=rate]').fill('20000');
  await page.getByRole('button',{name:'Simpan catatan',exact:true}).click();
  await page.locator('.overtime-card tbody').getByText('Lembur dari absensi',{exact:true}).waitFor();
  assert.equal((await query('select count(*)::int as n from public.overtime_entries'))[0].n,1);
  await page.getByRole('tab',{name:'Lembur dari absensi',exact:true}).click();
  assert(await page.locator('.overtime-card tbody').getByText('Ada catatan jam',{exact:true}).isVisible());
  assert.equal(await page.locator('.overtime-card').getByRole('button',{name:'Catat lembur',exact:true}).count(),0);
  await page.locator('.overtime-card').getByRole('button',{name:'Lihat catatan',exact:true}).click();
  await page.locator('.overtime-card tbody').getByText('Lembur dari absensi',{exact:true}).waitFor();
  await page.getByRole('tab',{name:'Borongan',exact:true}).click();assert.equal(await page.locator('.overtime-card tbody tr').count(),0);
  await page.getByRole('button',{name:'Tambah catatan',exact:true}).click();await wait('#overtimeform');
  assert.equal(await page.locator('#overtimeform [name=unit]').inputValue(),'piece');
  await page.getByRole('button',{name:'Batal',exact:true}).click();
  await page.locator('[data-action=nav][data-id=attendance]').first().click();await wait('.daily-card');
 });
 await check('welcome splash repeats before login; PWA manifest and install action available',async()=>{
  const loginPage=await browser.newPage({viewport:{width:1280,height:800}});
  await loginPage.route('**/*',async route=>{
   const url=new URL(route.request().url());
   if(url.hostname==='cdn.jsdelivr.net')return route.fulfill({contentType:'application/javascript',body:`window.supabase={createClient:()=>({auth:{getSession:async()=>({data:{session:null}}),onAuthStateChange:()=>{}}})};`});
   if(url.hostname!=='local.test')return route.abort();
   const path=url.pathname.slice(1)||'index.html';if(fs.existsSync(path)&&fs.statSync(path).isFile()){const ext=path.split('.').pop();return route.fulfill({contentType:({html:'text/html',js:'application/javascript',css:'text/css',webmanifest:'application/manifest+json'})[ext]||'application/octet-stream',body:fs.readFileSync(path)})}return route.fulfill({status:404,body:''});
  });
  await loginPage.goto('http://local.test/');await loginPage.locator('.welcome-splash').waitFor();await loginPage.locator('#login').waitFor();
  await loginPage.reload();await loginPage.locator('.welcome-splash').waitFor();await loginPage.locator('#login').waitFor();
  const manifest=JSON.parse(fs.readFileSync('manifest.webmanifest','utf8'));assert.equal(manifest.display,'standalone');assert.equal(manifest.icons.length,2);
  assert.equal(await loginPage.locator('link[rel=manifest]').getAttribute('href'),'./manifest.webmanifest');
  await loginPage.getByRole('button',{name:'Pasang aplikasi',exact:true}).click();await loginPage.getByRole('dialog',{name:'Pasang aplikasi'}).waitFor();await loginPage.getByRole('button',{name:'Tutup',exact:true}).click();
  await loginPage.evaluate(()=>{const e=new Event('beforeinstallprompt',{cancelable:true});e.prompt=async()=>{window.__pwaPromptCalled=true};e.userChoice=Promise.resolve({outcome:'accepted'});window.dispatchEvent(e)});
  await loginPage.getByRole('button',{name:'Pasang aplikasi',exact:true}).click();assert.equal(await loginPage.evaluate(()=>window.__pwaPromptCalled),true);
  await loginPage.close();
 });
 await check('mobile viewport does not overflow whole page',async()=>{await page.setViewportSize({width:390,height:844});const w=await page.evaluate(()=>({page:document.documentElement.scrollWidth,viewport:innerWidth,table:document.querySelector('.daily-scroll').scrollWidth,container:document.querySelector('.daily-scroll').clientWidth}));console.log('VIEWPORT',w);assert(w.page<=w.viewport+1);assert(w.table>w.container)});
 assert.deepEqual(errors,[]);
 await browser.close();await db.close();
})().catch(e=>{console.error(e);process.exit(1)});
