const fs=require('node:fs'), assert=require('node:assert/strict');
(async()=>{
 const {db,query,exec,setUser,owner,hr,viewer,inactive,outsider,c1,c2,e1,e2}=await require('./db-setup.cjs')();
 const save=async(rows)=>(await query('select public.save_attendance_daily($1::jsonb) as n',[JSON.stringify(rows)]))[0].n;
 const list=()=>query('select * from public.attendance_daily order by work_date');
 const row={company_id:c1,employment_id:e1,work_date:'2026-12-03',source:'machine',source_key:'111|testone',status:'hadir',clock_in:'08:00:00',clock_out:'16:15:00',scans:['08:00:00','16:15:00'],expected:null};
 const check=async(label,fn)=>{await fn();console.log('DB PASS',label)};
 await setUser(hr);
 await check('insert + recompute from scans',async()=>{assert.equal(await save([{...row,clock_in:'07:00:00',clock_out:'17:00:00'}]),1);let [r]=await list();assert.equal(r.clock_in,'08:00:00');assert.equal(r.clock_out,'16:15:00');assert.equal(r.lock_version,1)});
 await check('duplicate repeat with null expected rejected',async()=>{await assert.rejects(save([row]),/Data berubah/);assert.equal((await list()).length,1)});
 await check('partial reimport preserves scans and increases version',async()=>{await save([{...row,scans:[...row.scans,'17:00:00'],expected:1}]);let [r]=await list();assert.equal(r.clock_out,'17:00:00');assert.equal(r.lock_version,2)});
 await check('dropping historical scans rejected',async()=>{await assert.rejects(save([{...row,expected:2}]),/Scan sebelumnya/)});
 await check('manual correction preserves raw scans/source identity',async()=>{await save([{...row,source:'manual',clock_in:'08:10:00',expected:2,scans:[]}]);let [r]=await list();assert.equal(r.clock_in,'08:10:00');assert.equal(r.scans.length,3);assert.equal(r.source_key,row.source_key);assert.equal(r.lock_version,3)});
 await check('machine cannot override manual correction',async()=>{await assert.rejects(save([{...row,expected:3}]),/Koreksi manual/)});
 await check('atomic bulk rollback on scope failure',async()=>{await assert.rejects(save([{...row,work_date:'2026-12-04'},{...row,company_id:c2,employment_id:e2,work_date:'2026-12-04'}]),/Forbidden/);assert.equal((await list()).length,1)});
 await check('employment date rejected',async()=>{await assert.rejects(save([{...row,work_date:'2026-11-30'}]),/Tanggal di luar/)});
 await check('direct writes forbidden',async()=>{await assert.rejects(query('update public.attendance_daily set notes=\'bad\''),/permission denied/)});
 await setUser(owner);await save([{...row,company_id:c2,employment_id:e2,work_date:'2026-12-04',source_key:'222|testtwo'}]);
 await check('owner can see both companies',async()=>assert.equal((await list()).length,2));
 await setUser(hr);
 await check('company HR sees only own company and identities',async()=>{assert.equal((await list()).length,1);assert.equal((await query('select * from public.attendance_daily_identities()')).length,1)});
 for(const [u,label] of [[viewer,'viewer'],[inactive,'inactive'],[outsider,'outsider']]){await setUser(u);await check(label+' denied read and write',async()=>{assert.equal((await list()).length,0);await assert.rejects(save([row]),/Forbidden/)})}
 await setUser('', 'anon');await check('anon permission denied',async()=>{await assert.rejects(list(),/permission denied/);await assert.rejects(save([row]),/permission denied/)});
 await exec('reset role');await query("select set_config('request.jwt.claim.sub','',false)");
 await exec(fs.readFileSync('supabase/seed/approved_general_kpi.sql','utf8'));
 for(const f of fs.readdirSync('supabase/tests').sort()){
 try{const results=await exec(fs.readFileSync('supabase/tests/'+f,'utf8'));console.log('LEGACY SQL PASS',f,JSON.stringify(results.at(-1)?.rows));}catch(e){console.error('LEGACY SQL FAIL',f,e.message);await exec('rollback; reset role');process.exitCode=1;}}
 await db.close();
})().catch(e=>{console.error(e.message);process.exitCode=1});
