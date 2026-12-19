-- HRPH 0004: fingerprint event staging and manual attendance summary. No biometric templates or automatic penalties.
begin;
create table public.attendance_devices(id uuid primary key default gen_random_uuid(),company_id uuid not null references public.companies(id),code text not null,name text not null,active boolean not null default true,created_at timestamptz not null default now(),unique(company_id,id),unique(company_id,code));
create table public.attendance_id_mappings(id uuid primary key default gen_random_uuid(),company_id uuid not null,device_id uuid not null,external_employee_code text not null,employment_id uuid not null,valid_from date not null,valid_to date,created_at timestamptz not null default now(),unique(company_id,id),foreign key(company_id,device_id) references public.attendance_devices(company_id,id),foreign key(company_id,employment_id) references public.employments(company_id,id),check(valid_to is null or valid_to>valid_from));
create table public.attendance_import_batches(id uuid primary key default gen_random_uuid(),company_id uuid not null,device_id uuid not null,month_start date not null check(extract(day from month_start)=1),content_hash text not null,status text not null default 'previewed' check(status in ('previewed','committed')),totals jsonb not null default '{}',created_by uuid not null references public.app_users(id),created_at timestamptz not null default now(),committed_at timestamptz,committed_by uuid references public.app_users(id),unique(company_id,id),foreign key(company_id,device_id) references public.attendance_devices(company_id,id));
create table private.attendance_staging_rows(id uuid primary key default gen_random_uuid(),company_id uuid not null,batch_id uuid not null,row_no int not null,external_code text,event_at timestamptz,event_type text,employment_id uuid,validation_state text not null check(validation_state in ('valid','invalid','duplicate','unmapped')),error_code text,unique(batch_id,row_no),foreign key(company_id,batch_id) references public.attendance_import_batches(company_id,id),foreign key(company_id,employment_id) references public.employments(company_id,id));
create table public.attendance_raw_events(id uuid primary key default gen_random_uuid(),company_id uuid not null,batch_id uuid not null,device_id uuid not null,employment_id uuid not null,external_code text not null,event_at timestamptz not null,event_type text not null check(event_type in ('scan','in','out')),business_date date not null,source_row_no int not null,created_at timestamptz not null default now(),unique(company_id,device_id,external_code,event_at,event_type),foreign key(company_id,batch_id) references public.attendance_import_batches(company_id,id),foreign key(company_id,device_id) references public.attendance_devices(company_id,id),foreign key(company_id,employment_id) references public.employments(company_id,id));
create table public.attendance_summaries(id uuid primary key default gen_random_uuid(),company_id uuid not null,period_id uuid not null,employment_id uuid not null,version_no int not null check(version_no>0),source_kind text not null default 'manual' check(source_kind='manual'),status text not null check(status in ('draft','verified')),is_current boolean not null default true,metrics jsonb not null check(jsonb_typeof(metrics)='object'),notes text,created_by uuid not null references public.app_users(id),created_at timestamptz not null default now(),verified_at timestamptz,verified_by uuid references public.app_users(id),unique(period_id,employment_id,version_no),foreign key(company_id,period_id) references public.assessment_periods(company_id,id),foreign key(company_id,employment_id) references public.employments(company_id,id),check(status<>'verified' or (verified_at is not null and verified_by is not null)));
create unique index attendance_summary_current on public.attendance_summaries(period_id,employment_id) where is_current;
create index attendance_mapping_lookup on public.attendance_id_mappings(device_id,external_employee_code,valid_from,valid_to);
create index attendance_event_lookup on public.attendance_raw_events(company_id,employment_id,business_date);
alter table private.attendance_staging_rows enable row level security;
revoke all on private.attendance_staging_rows from public,anon,authenticated;
do $$ declare t text; begin foreach t in array array['attendance_devices','attendance_id_mappings','attendance_import_batches','attendance_raw_events','attendance_summaries'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated',t);
 execute format('grant select on public.%I to authenticated',t);
 execute format('create policy attendance_read on public.%I for select to authenticated using(private.can_read_company(company_id))',t);
 execute format('create trigger audit_change after insert or update on public.%I for each row execute function private.log_core_change()',t);
end loop; end $$;
create function public.create_attendance_device(p_company uuid,p_code text,p_name text) returns uuid language plpgsql security definer set search_path='' as $$ declare d uuid; begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 if nullif(trim(p_code),'') is null or nullif(trim(p_name),'') is null or not exists(select 1 from public.companies where id=p_company and active) then raise exception 'Invalid device'; end if;
 insert into public.attendance_devices(company_id,code,name) values(p_company,upper(trim(p_code)),trim(p_name)) returning id into d; return d;
end $$;
create function public.map_fingerprint_id(p_company uuid,p_device uuid,p_external text,p_employee uuid,p_from date,p_to date default null) returns uuid language plpgsql security definer set search_path='' as $$ declare m uuid; begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 perform 1 from public.attendance_devices where id=p_device and company_id=p_company and active for update; if not found then raise exception 'Invalid device/company'; end if;
 if nullif(trim(p_external),'') is null or length(trim(p_external))>100 or p_from is null or (p_to is not null and p_to<=p_from) or not exists(select 1 from public.employments where id=p_employee and company_id=p_company and p_from>=joined_on and (ended_on is null or (p_to is not null and p_to<=ended_on+1))) then raise exception 'Invalid mapping'; end if;
 if exists(select 1 from public.attendance_id_mappings where device_id=p_device and external_employee_code=trim(p_external) and daterange(valid_from,valid_to,'[)') && daterange(p_from,p_to,'[)')) then raise exception 'Overlapping fingerprint mapping'; end if;
 insert into public.attendance_id_mappings(company_id,device_id,external_employee_code,employment_id,valid_from,valid_to) values(p_company,p_device,trim(p_external),p_employee,p_from,p_to) returning id into m; return m;
end $$;
create function public.preview_fingerprint_import(p_company uuid,p_device uuid,p_month date,p_rows jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare b uuid; item jsonb; i int:=0; ext text; typ text; ts timestamptz; bd date; st text; err text; emp uuid; tz text; counts jsonb;
begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 perform 1 from public.attendance_devices where id=p_device and company_id=p_company and active for update; if not found then raise exception 'Invalid device/company'; end if;
 select timezone into tz from public.companies where id=p_company and active;
 if tz is null or p_month is null or extract(day from p_month)<>1 or coalesce(jsonb_typeof(p_rows),'')<>'array' then raise exception 'Invalid import'; end if;
 if jsonb_array_length(p_rows) not between 1 and 3000 or octet_length(p_rows::text)>2000000 then raise exception 'Import must have 1–3000 rows and at most 2 MB'; end if;
 insert into public.attendance_import_batches(company_id,device_id,month_start,content_hash,created_by) values(p_company,p_device,p_month,md5(p_rows::text),auth.uid()) returning id into b;
 for item in select value from jsonb_array_elements(p_rows) loop
  i:=i+1; ext:=null; typ:=null; ts:=null; bd:=null; emp:=null; st:='valid'; err:=null;
  if jsonb_typeof(item)<>'object' then st:='invalid'; err:='INVALID_ROW';
  elsif exists(select 1 from jsonb_object_keys(item) k where k not in ('external_code','event_at','event_type')) then st:='invalid'; err:='UNSUPPORTED_COLUMNS';
  else
   ext:=nullif(trim(item->>'external_code'),''); typ:=coalesce(nullif(lower(trim(item->>'event_type')),''),'scan');
   if ext is null or length(ext)>100 or typ not in ('scan','in','out') or coalesce(item->>'event_at','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$' then st:='invalid'; err:='INVALID_FIELDS';
   else begin ts:=(item->>'event_at')::timestamptz; exception when others then st:='invalid'; err:='INVALID_TIMESTAMP'; end; end if;
  end if;
  if st='valid' then bd:=(ts at time zone tz)::date;
   if bd<p_month or bd>=p_month+interval '1 month' then st:='invalid'; err:='OUTSIDE_MONTH';
   else
    select employment_id into emp from public.attendance_id_mappings where company_id=p_company and device_id=p_device and external_employee_code=ext and valid_from<=bd and (valid_to is null or valid_to>bd);
    if emp is null then st:='unmapped'; err:='UNMAPPED_ID';
    elsif exists(select 1 from public.attendance_raw_events where company_id=p_company and device_id=p_device and external_code=ext and event_at=ts and event_type=typ) or exists(select 1 from private.attendance_staging_rows where batch_id=b and external_code=ext and event_at=ts and event_type=typ and validation_state='valid') then st:='duplicate'; err:='DUPLICATE_SCAN'; end if;
   end if;
  end if;
  insert into private.attendance_staging_rows(company_id,batch_id,row_no,external_code,event_at,event_type,employment_id,validation_state,error_code) values(p_company,b,i,case when length(ext)<=100 then ext end,ts,case when typ in ('scan','in','out') then typ end,emp,st,err);
 end loop;
 select jsonb_build_object('rows',count(*),'valid',count(*) filter(where validation_state='valid'),'invalid',count(*) filter(where validation_state='invalid'),'unmapped',count(*) filter(where validation_state='unmapped'),'duplicate',count(*) filter(where validation_state='duplicate')) into counts from private.attendance_staging_rows where batch_id=b;
 update public.attendance_import_batches set totals=counts where id=b;
 return jsonb_build_object('batch_id',b,'totals',counts,'errors',(select coalesce(jsonb_agg(jsonb_build_object('row_no',row_no,'state',validation_state,'error',error_code,'external_code',external_code)),'[]') from private.attendance_staging_rows where batch_id=b and validation_state<>'valid'));
end $$;
create function public.commit_fingerprint_import(p_company uuid,p_batch uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare b public.attendance_import_batches%rowtype; n int; tz text;
begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 select * into b from public.attendance_import_batches where id=p_batch and company_id=p_company for update; if not found then raise exception 'Batch not found'; end if;
 if b.status='committed' then return b.totals; end if;
 perform 1 from public.attendance_devices where id=b.device_id and company_id=p_company and active for update; if not found then raise exception 'Invalid device/company'; end if;
 select timezone into tz from public.companies where id=p_company and active; if tz is null then raise exception 'Company inactive'; end if;
 if exists(select 1 from private.attendance_staging_rows where batch_id=p_batch and validation_state in ('invalid','unmapped')) then raise exception 'Resolve invalid and unmapped rows before commit'; end if;
 if exists(select 1 from private.attendance_staging_rows s where s.batch_id=p_batch and s.validation_state='valid' and not exists(select 1 from public.attendance_id_mappings m where m.company_id=p_company and m.device_id=b.device_id and m.external_employee_code=s.external_code and m.employment_id=s.employment_id and m.valid_from<=(s.event_at at time zone tz)::date and (m.valid_to is null or m.valid_to>(s.event_at at time zone tz)::date))) then raise exception 'Mapping changed; preview again'; end if;
 insert into public.attendance_raw_events(company_id,batch_id,device_id,employment_id,external_code,event_at,event_type,business_date,source_row_no) select p_company,p_batch,b.device_id,employment_id,external_code,event_at,event_type,(event_at at time zone tz)::date,row_no from private.attendance_staging_rows where batch_id=p_batch and validation_state='valid' on conflict(company_id,device_id,external_code,event_at,event_type) do nothing;
 get diagnostics n=row_count;
 update public.attendance_import_batches set status='committed',committed_by=auth.uid(),committed_at=now(),totals=totals||jsonb_build_object('inserted',n) where id=p_batch returning totals into b.totals;
 return b.totals;
end $$;
create function public.save_manual_attendance_summary(p_company uuid,p_employee uuid,p_month date,p_metrics jsonb,p_notes text,p_verified boolean,p_expected int default null) returns uuid language plpgsql security definer set search_path='' as $$
declare p uuid; old_s public.attendance_summaries%rowtype; s uuid; days int; v int;
begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_month is null or extract(day from p_month)<>1 or p_verified is null or coalesce(jsonb_typeof(p_metrics),'')<>'object' then raise exception 'Invalid summary'; end if;
 perform 1 from public.employments where id=p_employee and company_id=p_company and joined_on<p_month+interval '1 month' and (ended_on is null or ended_on>=p_month) for update; if not found then raise exception 'Invalid employee/month'; end if;
 days:=extract(day from (p_month+interval '1 month - 1 day'))::int;
 if exists(select 1 from jsonb_each(p_metrics) j where key not in ('scheduled_workdays','present_days','approved_leave_days','excused_days','sick_days','confirmed_absent_days','unresolved_days','late_occurrences','late_minutes','worked_minutes') or case when jsonb_typeof(value)='null' then false when jsonb_typeof(value)='number' then (value::text)::numeric<0 or (case when key like '%days' then (value::text)::numeric>days else (value::text)::numeric>days*1440 end) else true end) then raise exception 'Invalid attendance metric'; end if;
 insert into public.assessment_periods(company_id,month_start) values(p_company,p_month) on conflict(company_id,month_start) do nothing;
 select id into p from public.assessment_periods where company_id=p_company and month_start=p_month;
 select * into old_s from public.attendance_summaries where period_id=p and employment_id=p_employee and is_current for update;
 if old_s.id is null then if p_expected is not null and p_expected<>0 then raise exception 'Version conflict'; end if; v:=1;
 else if p_expected is distinct from old_s.version_no then raise exception 'Version conflict'; end if; v:=old_s.version_no+1; update public.attendance_summaries set is_current=false where id=old_s.id; end if;
 insert into public.attendance_summaries(company_id,period_id,employment_id,version_no,status,metrics,notes,created_by,verified_at,verified_by) values(p_company,p,p_employee,v,case when p_verified then 'verified' else 'draft' end,p_metrics,p_notes,auth.uid(),case when p_verified then now() end,case when p_verified then auth.uid() end) returning id into s;
 return s;
end $$;
revoke all on function public.create_attendance_device(uuid,text,text),public.map_fingerprint_id(uuid,uuid,text,uuid,date,date),public.preview_fingerprint_import(uuid,uuid,date,jsonb),public.commit_fingerprint_import(uuid,uuid),public.save_manual_attendance_summary(uuid,uuid,date,jsonb,text,boolean,int) from public,anon,authenticated;
grant execute on function public.create_attendance_device(uuid,text,text),public.map_fingerprint_id(uuid,uuid,text,uuid,date,date),public.preview_fingerprint_import(uuid,uuid,date,jsonb),public.commit_fingerprint_import(uuid,uuid),public.save_manual_attendance_summary(uuid,uuid,date,jsonb,text,boolean,int) to authenticated;
commit;
