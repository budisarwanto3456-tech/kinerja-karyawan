const {test}=require('node:test'),assert=require('node:assert/strict'),D=require('./attendance-daily.js');
const companies=[{id:'a',legal_name:'CV A'},{id:'b',legal_name:'CV B'}];
const employees=[{id:'e1',company_id:'a',employee_code:'DEMO-004',full_name:'Sample Employee',joined_on:'2025-01-01',lifecycle:'active'},{id:'e2',company_id:'b',employee_code:'2000',full_name:'Another Employee',joined_on:'2025-06-01',lifecycle:'active'}];
const h=['ID','Nama','Waktu Absensi','Status'];
const run=(rows,past=[],overrides={})=>D.parse([h,...rows],employees,companies,'2026-11',past,overrides);
test('native export, status labels inverted, earliest in latest out, duplicate scan',()=>{
 const p=run([['1001','Sample Employee','01/11/2026 08.15.04','Absensi Pulang'],['1001','Sample Employee','01/11/2026 16.30.00','Absensi Masuk'],['1001','Sample Employee','01/11/2026 08.00.02','Absensi Pulang'],['1001','Sample Employee','01/11/2026 08.00.02','Absensi Pulang']]);
 assert.equal(p.error.length,0);assert.equal(p.result.length,1);assert.equal(p.counts.duplicate,1);
 const r=p.result[0];assert.equal(r.clock_in,'08:00:02');assert.equal(r.clock_out,'16:30:00');assert.equal(r.status,'hadir');assert.deepEqual(D.metric(r),{late:0,lateFlag:true,overtime:30,worked:509});
});
test('12:00 inclusive and 12:00:01 out; incomplete and future period filtered',()=>{
 const p=run([['2000','Another Employee','01/11/2026 12.00.00','in'],['2000','Another Employee','01/11/2026 12.00.01','out'],['2000','Another Employee','02/11/2026 07.59.00','in'],['2000','Another Employee','01/12/2026 08.00.00','in']]);
 assert.equal(p.result[0].clock_in,'12:00:00');assert.equal(p.result[0].clock_out,'12:00:01');assert.equal(p.result[1].status,'belum_direkonsiliasi');assert.equal(p.counts.outside,1);
});
test('reimport is idempotent and protects a manual correction',()=>{
 const rows=[['2000','Another Employee','01/11/2026 08.00.00','in']];const old=run(rows).result[0];old.lock_version=1;
 assert.equal(run(rows,[old]).result.length,0);
 old.source='manual';assert.equal(run(rows,[old]).counts.protected,1);
});
test('partial reimport combines old scans and retains optimistic version',()=>{
 const old=run([['2000','Another Employee','01/11/2026 08.03.00','in']]).result[0];old.lock_version=4;
 const p=run([['2000','Another Employee','01/11/2026 16.30.00','out']],[old]);assert.equal(p.result[0].clock_in,'08:03:00');assert.equal(p.result[0].expected,4);assert.equal(p.result[0].status,'hadir');
});
test('unknown ID/name requires explicit mapping; invalid dates/time rejected',()=>{
 const rows=[['99','Unknown','01/11/2026 08.00.00','in']];assert.equal(run(rows).error.length,1);assert.equal(run(rows,[],{'99|unknown':'e2'}).result[0].employment_id,'e2');
 assert.equal(run([['2000','Another Employee','31/11/2026 08.00.00','in']]).error.length,1);assert.throws(()=>D.time('24:00'));
});
test('template blank days skipped, leave explicit, duplicate not saved',()=>{
 const rows=[D.headers,['CV A','DEMO-004','Sample Employee','2026-11-01','','','',''],['CV A','DEMO-004','Sample Employee','2026-11-02','','','izin','HR']];
 const p=D.parse(rows,employees,companies,'2026-11');assert.equal(p.counts.blank,1);assert.equal(p.result[0].status,'izin');
 assert.equal(D.parse([...rows,rows[2]],employees,companies,'2026-11').error.length,1);
});
test('eligible dates and scope enforced for native and manual',()=>{
 const late=[{...employees[1],joined_on:'2026-12-01'}];
 const p=D.parse([h,['2000','Another Employee','01/11/2026 08.00.00','in']],late,companies,'2026-11');assert.equal(p.result.length,0);assert.equal(p.error.length,1);
 const r=D.parse([D.headers,['CV A','2000','Another Employee','2026-11-01','08:00','16:00','hadir','']],employees,companies,'2026-11');assert.equal(r.error.length,1);
});

test('automatic attendance boundaries, duplicate scans, both missing sides and compact presentation',()=>{
 const cases=[
  [['08:00:00','16:00:00'],['08:00:00','16:00:00','hadir'],['0 mnt','0 mnt']],
  [['08:15:00','16:30:00','08:15:00'],['08:15:00','16:30:00','hadir'],['15 mnt','30 mnt']],
  [['12:00:00','12:00:01'],['12:00:00','12:00:01','hadir'],['240 mnt','0 mnt']],
  [['08:00:01','16:00:01'],['08:00:01','16:00:01','hadir'],['<1 mnt','<1 mnt']],
  [['07:30:00'],['07:30:00',null,'belum_direkonsiliasi'],['0 mnt','—']],
  [['16:20:00'],[null,'16:20:00','belum_direkonsiliasi'],['—','20 mnt']]
 ];
 for(const [scans,expected,minutes] of cases){
  const r=D.scanPair(scans), m=D.metric(r);
  assert.deepEqual([r.clock_in,r.clock_out,r.status],expected);
  assert.equal(r.scans.length,new Set(scans).size);
  assert.deepEqual([D.displayMinutes(m.late,m.lateFlag),D.displayMinutes(m.overtime,!!r.clock_out&&r.clock_out>'16:00:00')],minutes);
 }
 assert.equal(D.statusLabel('belum_direkonsiliasi'),'Periksa HRD');
 assert.equal(D.displayDate('2026-11-01'),'01/11/2026');
 assert.equal(D.displayTime('08:00:00'),'08.00');
 assert.equal(D.displayTime(null),'—');
});

test('daily, weekly and monthly rekap share records and clip weeks to the selected month',()=>{
 const rows=['2026-11-30','2026-12-01','2026-12-06','2026-12-07','2026-12-31','2027-01-01'].map(work_date=>({work_date}));
 assert.deepEqual(D.periodRange('2026-12','weekly','2026-12-01'),['2026-12-01','2026-12-07']);
 assert.deepEqual(D.periodRange('2026-12','weekly','2026-12-31'),['2026-12-28','2027-01-01']);
 assert.deepEqual(D.periodRows(rows,'2026-12','daily','2026-12-06').map(r=>r.work_date),['2026-12-06']);
 assert.equal(D.periodRows(rows,'2026-12','weekly','2026-12-01').length,2);
 assert.equal(D.periodRows(rows,'2026-12','monthly','').length,4);
});
test('CSV period detection reads native dates and ignores blank template rows',()=>{
 assert.deepEqual(D.csvPeriods([['ID','Nama','Waktu Absensi'],['1','Demo','01/11/2026 08.00.00'],['1','Demo','01/12/2026 08.00.00']]),['2026-11','2026-12']);
 assert.deepEqual(D.csvPeriods([D.headers,['Demo','1','Demo','2026-11-01','','','',''],['Demo','1','Demo','2026-12-02','','','izin','']]),['2026-12']);
});

test('custom attendance dates span month and year boundaries, inclusive end',()=>{
 assert.deepEqual(D.customRange('2026-12','monthly','','2026-11-25','2026-12-21'),['2026-11-25','2026-12-22']);
 assert.deepEqual(D.customRange('2027-01','monthly','','2026-12-31','2027-01-01'),['2026-12-31','2027-01-02']);
 assert.deepEqual(D.customRange('2026-12','monthly','','','2026-11-25'),['2026-11-25','2026-11-26']);
 assert.deepEqual(D.customRange('2026-12','monthly','','2027-01-02',''),['2027-01-02','2027-01-03']);
 assert.throws(()=>D.customRange('2026-12','monthly','','2026-12-24','2026-12-21'),/terbalik/);
 assert.deepEqual(D.customRange('2026-12','monthly','','',''),['2026-12-01','2027-01-01']);
});
