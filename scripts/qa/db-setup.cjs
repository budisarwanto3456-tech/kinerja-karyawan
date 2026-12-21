const {PGlite}=require('@electric-sql/pglite');
const fs=require('node:fs');
module.exports=async function createTestDb(){
 const db=new PGlite();
 const query=async(s,p=[]) => (await db.query(s,p)).rows;
 const exec=s=>db.exec(s);
 await exec(`create role anon; create role authenticated; create schema auth; create table auth.users(id uuid primary key); create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$; grant usage on schema auth to anon,authenticated; grant execute on function auth.uid() to anon,authenticated;`);
 for(const f of fs.readdirSync('supabase/migrations').sort()){
 if(f.includes('000600_')){ // Migration 0006 is data-dependent: reproduce its documented 20 legacy v2 prerequisite using synthetic data.
 await exec(`insert into auth.users values ('00000000-0000-0000-0000-000000000999');
 insert into public.app_users(id,display_name,global_role) values ('00000000-0000-0000-0000-000000000999','TEST LEGACY OWNER','owner_hr');
 insert into public.job_groups(code,name) values ('ZZZTEST','TEST');
 insert into public.positions(job_group_id,code,title) select (select id from public.job_groups where code='ZZZTEST'),'ZZZ'||i,'TEST '||i from generate_series(1,20) i;
 insert into public.kpi_templates(position_id,name) select id,title from public.positions where code like 'ZZZ%';
 insert into public.kpi_template_versions(template_id,version_no,effective_from,approved_by,legacy_config) select id,2,'2026-12-01','00000000-0000-0000-0000-000000000999','{"aspects":[{"id":"quality","name":"Quality","weight":100,"indicators":[{"id":"quality_0","name":"test","weight":1,"active":true}]}]}' from public.kpi_templates;`);
 console.log('FIXTURE: synthetic 20 legacy v2 templates');
 }
 await exec(fs.readFileSync('supabase/migrations/'+f,'utf8'));console.log('MIGRATION PASS',f)
 }
 const uid=n=>'00000000-0000-0000-0000-'+String(n).padStart(12,'0');
 const [owner,hr,viewer,inactive,outsider,c1,c2,p1,p2,e1,e2,g,pos]=Array.from({length:13},(_,i)=>uid(i+1));
 for(const [id,role,active] of [[owner,'owner_hr',true],[hr,'member',true],[viewer,'member',true],[inactive,'member',false],[outsider,'member',true]]){
 await query('insert into auth.users values ($1)',[id]);await query("insert into public.app_users(id,display_name,global_role,active) values ($1,'TEST ONLY',$2,$3)",[id,role,active]);}
 await query("insert into public.companies(id,code,legal_name,business_description) values ($1,'A','Company A','test'),($2,'B','Company B','test')",[c1,c2]);
 await query("insert into public.company_memberships(company_id,user_id,role) values ($1,$2,'company_hr'),($1,$3,'company_viewer'),($1,$4,'company_hr')",[c1,hr,viewer,inactive]);
 await query("insert into public.job_groups(id,code,name) values ($1,'TEST','Test')",[g]);await query("insert into public.positions(id,job_group_id,code,title) values ($1,$2,'TEST','Test')",[pos,g]);
 await query('insert into private.people(id) values ($1),($2)',[p1,p2]);
 await query("insert into public.employments(id,company_id,person_id,employee_code,full_name,joined_on) values ($1,$2,$3,'E1','TEST ONE','2026-12-01'),($4,$5,$6,'E2','TEST TWO','2026-12-01')",[e1,c1,p1,e2,c2,p2]);
 const setUser=async(id,role='authenticated')=>{await exec('reset role');await query("select set_config('request.jwt.claim.sub',$1,false)",[id]);await exec('set role '+role)};

 return {db,query,exec,setUser,owner,hr,viewer,inactive,outsider,c1,c2,e1,e2};
};
