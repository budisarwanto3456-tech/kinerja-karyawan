-- HRPH 0003: approved manual KPI templates; editable monthly results with revision history.
begin;
create table public.kpi_templates(id uuid primary key default gen_random_uuid(), company_id uuid references public.companies(id), position_id uuid not null references public.positions(id), name text not null, archived boolean not null default false, created_at timestamptz not null default now(), foreign key(company_id,position_id) references public.company_positions(company_id,position_id));
create unique index kpi_global on public.kpi_templates(position_id) where company_id is null;
create unique index kpi_company on public.kpi_templates(company_id,position_id) where company_id is not null;
create table public.kpi_template_versions(id uuid primary key default gen_random_uuid(), template_id uuid not null references public.kpi_templates(id), version_no int not null check(version_no>0), effective_from date not null check(extract(day from effective_from)=1), status text not null default 'published' check(status in ('draft','published','retired')), source_note text, approved_by uuid not null references public.app_users(id), approved_at timestamptz not null default now(), unique(template_id,version_no));
create table public.kpi_indicators(id uuid primary key default gen_random_uuid(), version_id uuid not null references public.kpi_template_versions(id), indicator_code text not null, label text not null, category text not null default 'general', method text not null default 'manual_0_100' check(method='manual_0_100'), weight_bp integer not null check(weight_bp between 1 and 10000), display_order int not null, default_target numeric, unique(version_id,indicator_code), unique(version_id,id));
create table public.grade_schemes(id uuid primary key default gen_random_uuid(), company_id uuid references public.companies(id),name text not null,archived boolean not null default false);
create unique index grade_global on public.grade_schemes((1)) where company_id is null;
create unique index grade_company on public.grade_schemes(company_id) where company_id is not null;
create table public.grade_versions(id uuid primary key default gen_random_uuid(),scheme_id uuid not null references public.grade_schemes(id),version_no int not null check(version_no>0),effective_from date,status text not null default 'draft' check(status in ('draft','published','retired')),approved_by uuid references public.app_users(id),approved_at timestamptz,unique(scheme_id,version_no));
create table public.grade_bands(id uuid primary key default gen_random_uuid(),version_id uuid not null references public.grade_versions(id),lower_bound numeric(5,2) not null check(lower_bound between 0 and 100),label text not null,unique(version_id,lower_bound));
create table public.assessment_periods(id uuid primary key default gen_random_uuid(),company_id uuid not null references public.companies(id),month_start date not null check(extract(day from month_start)=1),created_at timestamptz not null default now(),unique(company_id,id),unique(company_id,month_start));
create table public.assessment_roster(id uuid primary key default gen_random_uuid(),company_id uuid not null references public.companies(id),period_id uuid not null,assignment_id uuid not null,created_at timestamptz not null default now(),unique(company_id,id),unique(period_id,assignment_id),foreign key(company_id,period_id) references public.assessment_periods(company_id,id),foreign key(company_id,assignment_id) references public.employee_assignments(company_id,id));
create table public.assessments(id uuid primary key default gen_random_uuid(),company_id uuid not null references public.companies(id),roster_id uuid not null,template_version_id uuid not null references public.kpi_template_versions(id),status text not null default 'draft' check(status in ('draft','completed')),identity_snapshot jsonb not null,final_score numeric(5,2) check(final_score between 0 and 100),grade_version_id uuid references public.grade_versions(id),grade_label text,final_note text,updated_by uuid references public.app_users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),lock_version int not null default 1,unique(company_id,id,template_version_id),unique(company_id,roster_id),foreign key(company_id,roster_id) references public.assessment_roster(company_id,id),check(status<>'completed' or final_score is not null));
create table public.assessment_details(id uuid primary key default gen_random_uuid(),company_id uuid not null,assessment_id uuid not null,template_version_id uuid not null,indicator_id uuid not null,indicator_code text not null,label text not null,weight_bp integer not null check(weight_bp between 1 and 10000),manual_score numeric(7,4) check(manual_score between 0 and 100),unique(assessment_id,indicator_id),foreign key(company_id,assessment_id,template_version_id) references public.assessments(company_id,id,template_version_id),foreign key(template_version_id,indicator_id) references public.kpi_indicators(version_id,id));
create table private.assessment_revisions(id uuid primary key default gen_random_uuid(),company_id uuid not null references public.companies(id),assessment_id uuid not null references public.assessments(id),previous_version int not null,previous_result jsonb not null,previous_details jsonb not null,changed_by uuid references public.app_users(id),changed_at timestamptz not null default now(),unique(assessment_id,previous_version));
alter table private.assessment_revisions enable row level security;
revoke all on private.assessment_revisions from public,anon,authenticated;
do $$ declare t text; begin
 foreach t in array array['kpi_templates','kpi_template_versions','kpi_indicators','grade_schemes','grade_versions','grade_bands','assessment_periods','assessment_roster','assessments','assessment_details'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('create trigger audit_change after insert or update on public.%I for each row execute function private.log_core_change()',t);
 end loop;
end $$;
create trigger assessment_version before update on public.assessments for each row execute function private.bump_version();
create policy kpi_template_read on public.kpi_templates for select to authenticated using(case when company_id is null then private.has_app_access() else private.can_read_company(company_id) end);
create policy kpi_version_read on public.kpi_template_versions for select to authenticated using(exists(select 1 from public.kpi_templates t where t.id=template_id));
create policy kpi_indicator_read on public.kpi_indicators for select to authenticated using(exists(select 1 from public.kpi_template_versions v where v.id=version_id));
create policy grade_scheme_read on public.grade_schemes for select to authenticated using(case when company_id is null then private.has_app_access() else private.can_read_company(company_id) end);
create policy grade_version_read on public.grade_versions for select to authenticated using(exists(select 1 from public.grade_schemes s where s.id=scheme_id));
create policy grade_band_read on public.grade_bands for select to authenticated using(exists(select 1 from public.grade_versions v where v.id=version_id));
create policy period_read on public.assessment_periods for select to authenticated using(private.can_read_company(company_id));
create policy roster_read on public.assessment_roster for select to authenticated using(private.can_read_company(company_id));
create policy assessment_read on public.assessments for select to authenticated using(private.can_read_company(company_id));
create policy details_read on public.assessment_details for select to authenticated using(private.can_read_company(company_id));
create function public.save_manual_kpi_template(p_company uuid,p_position uuid,p_name text,p_month date,p_indicators jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare f uuid; v uuid; n int; total int; item jsonb; i int:=0;
begin
 if (p_company is null and not private.is_owner()) or (p_company is not null and not private.can_read_company(p_company)) then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_month is null or extract(day from p_month)<>1 or nullif(trim(p_name),'') is null or not exists(select 1 from public.positions where id=p_position and active) then raise exception 'Invalid template'; end if;
 if p_company is not null and not exists(select 1 from public.company_positions where company_id=p_company and position_id=p_position and enabled) then raise exception 'Position not enabled in company'; end if;
 if coalesce(jsonb_typeof(p_indicators),'')<>'array' then raise exception 'Expected indicator array'; end if;
 if jsonb_array_length(p_indicators) not between 1 and 50 then raise exception 'Invalid number of indicators'; end if;
 total:=0;
 for item in select value from jsonb_array_elements(p_indicators) loop
  if coalesce(item->>'code','') !~ '^[A-Za-z0-9_-]{1,64}$' or nullif(trim(item->>'label'),'') is null or coalesce(item->>'weight_bp','') !~ '^[0-9]{1,5}$' then raise exception 'Invalid indicator'; end if;
  n:=(item->>'weight_bp')::int; if n not between 1 and 10000 then raise exception 'Invalid weight'; end if; total:=total+n;
 end loop;
 if total<>10000 then raise exception 'Weights must total 10000 basis points'; end if;
 if p_company is null then insert into public.kpi_templates(position_id,name) values(p_position,trim(p_name)) on conflict(position_id) where company_id is null do nothing;
 else insert into public.kpi_templates(company_id,position_id,name) values(p_company,p_position,trim(p_name)) on conflict(company_id,position_id) where company_id is not null do nothing; end if;
 select id into f from public.kpi_templates where company_id is not distinct from p_company and position_id=p_position and not archived for update;
 if f is null then raise exception 'Template unavailable'; end if;
 select coalesce(max(version_no),0)+1 into n from public.kpi_template_versions where template_id=f;
 insert into public.kpi_template_versions(template_id,version_no,effective_from,approved_by,source_note) values(f,n,p_month,auth.uid(),'Manual KPI saved by authorized HR') returning id into v;
 for item in select value from jsonb_array_elements(p_indicators) loop i:=i+1; insert into public.kpi_indicators(version_id,indicator_code,label,weight_bp,display_order) values(v,item->>'code',trim(item->>'label'),(item->>'weight_bp')::int,i); end loop;
 return v;
end $$;
create function public.save_monthly_assessment(p_company uuid,p_assignment uuid,p_month date,p_scores jsonb,p_note text,p_expected int default null,p_complete boolean default true) returns uuid language plpgsql security definer set search_path='' as $$
declare a public.employee_assignments%rowtype; e public.employments%rowtype; old_result public.assessments%rowtype; p uuid; r uuid; v uuid; result uuid; pos uuid; score_value numeric; n int; total int;
begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_month is null or extract(day from p_month)<>1 or p_complete is null or coalesce(jsonb_typeof(p_scores),'')<>'object' then raise exception 'Invalid assessment request'; end if;
 select * into a from public.employee_assignments where id=p_assignment and company_id=p_company for update;
 if not found then raise exception 'Assignment not found'; end if;
 select * into e from public.employments where id=a.employment_id and company_id=p_company;
 select position_id into pos from public.company_positions where id=a.company_position_id and company_id=p_company;
 select rr.id into r from public.assessment_roster rr join public.assessment_periods pp on pp.id=rr.period_id and pp.company_id=rr.company_id where rr.company_id=p_company and rr.assignment_id=p_assignment and pp.month_start=p_month;
 if r is not null then select * into old_result from public.assessments where company_id=p_company and roster_id=r for update; end if;
 if old_result.id is null then
  if not a.active or a.valid_from>=p_month+interval '1 month' or (a.valid_to is not null and a.valid_to<=p_month) or e.assessment_eligible is false or e.lifecycle='archived' or not exists(select 1 from public.companies where id=p_company and active) then raise exception 'Assignment not eligible in period'; end if;
  if p_expected is not null and p_expected<>0 then raise exception 'Version conflict'; end if;
  select kv.id into v from public.kpi_template_versions kv join public.kpi_templates kt on kt.id=kv.template_id where kt.position_id=pos and (kt.company_id=p_company or kt.company_id is null) and not kt.archived and kv.status='published' and kv.effective_from<=p_month order by (kt.company_id is not null) desc,kv.effective_from desc,kv.version_no desc limit 1;
  if v is null then raise exception 'No approved template for month'; end if;
 else
  if p_expected is distinct from old_result.lock_version then raise exception 'Version conflict'; end if;
  v:=old_result.template_version_id; result:=old_result.id;
 end if;
 select count(*),sum(weight_bp) into n,total from public.kpi_indicators where version_id=v;
 if n=0 or total<>10000 then raise exception 'Invalid template weights'; end if;
 if exists(select 1 from jsonb_each(p_scores) j where not exists(select 1 from public.kpi_indicators k where k.version_id=v and k.indicator_code=j.key)) then raise exception 'Unknown indicator'; end if;
 if exists(select 1 from jsonb_each(p_scores) j where case when jsonb_typeof(j.value)='null' then false when jsonb_typeof(j.value)='number' then (j.value::text)::numeric not between 0 and 100 else true end) then raise exception 'Score must be numeric 0 to 100'; end if;
 if p_complete and exists(select 1 from public.kpi_indicators k where version_id=v and coalesce(jsonb_typeof(p_scores->k.indicator_code),'null')='null') then raise exception 'All indicators required to mark complete'; end if;
 if result is null then
  insert into public.assessment_periods(company_id,month_start) values(p_company,p_month) on conflict(company_id,month_start) do nothing;
  select id into p from public.assessment_periods where company_id=p_company and month_start=p_month;
  insert into public.assessment_roster(company_id,period_id,assignment_id) values(p_company,p,p_assignment) on conflict(period_id,assignment_id) do nothing;
  select id into r from public.assessment_roster where period_id=p and assignment_id=p_assignment;
  insert into public.assessments(company_id,roster_id,template_version_id,identity_snapshot,updated_by) values(p_company,r,v,jsonb_build_object('employee_code',e.employee_code,'full_name',e.full_name,'position_id',pos),auth.uid()) returning id into result;
 else
  insert into private.assessment_revisions(company_id,assessment_id,previous_version,previous_result,previous_details,changed_by) values(p_company,result,old_result.lock_version,to_jsonb(old_result),(select coalesce(jsonb_agg(to_jsonb(d)),'[]') from public.assessment_details d where assessment_id=result),auth.uid());
 end if;
 insert into public.assessment_details(company_id,assessment_id,template_version_id,indicator_id,indicator_code,label,weight_bp,manual_score)
 select p_company,result,v,k.id,k.indicator_code,k.label,k.weight_bp,case when jsonb_typeof(p_scores->k.indicator_code)='number' then (p_scores->>k.indicator_code)::numeric else null end from public.kpi_indicators k where version_id=v
 on conflict(assessment_id,indicator_id) do update set manual_score=excluded.manual_score;
 if p_complete then select round(sum(manual_score*weight_bp)/10000,2) into score_value from public.assessment_details where assessment_id=result; else score_value:=null; end if;
 update public.assessments set status=case when p_complete then 'completed' else 'draft' end,final_score=score_value,final_note=p_note,updated_by=auth.uid() where id=result;
 return result;
end $$;
revoke all on function public.save_manual_kpi_template(uuid,uuid,text,date,jsonb),public.save_monthly_assessment(uuid,uuid,date,jsonb,text,int,boolean) from public,anon,authenticated;
grant execute on function public.save_manual_kpi_template(uuid,uuid,text,date,jsonb),public.save_monthly_assessment(uuid,uuid,date,jsonb,text,int,boolean) to authenticated;
create view public.v_performance_by_company with(security_invoker=true) as select a.company_id,p.month_start,count(*) filter(where a.status='completed') as completed_count,round(avg(a.final_score) filter(where a.status='completed'),2) as avg_score,sum(a.final_score) filter(where a.status='completed') as sum_score from public.assessments a join public.assessment_roster r on r.company_id=a.company_id and r.id=a.roster_id join public.assessment_periods p on p.company_id=r.company_id and p.id=r.period_id group by a.company_id,p.month_start;
revoke all on public.v_performance_by_company from public,anon,authenticated;
grant select on public.v_performance_by_company to authenticated;
commit;
