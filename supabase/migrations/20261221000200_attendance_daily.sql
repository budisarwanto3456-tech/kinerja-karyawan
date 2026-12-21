-- Daily attendance: additive, does not modify historical monthly summaries or raw events.
begin;
create table public.attendance_daily (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null,
 employment_id uuid not null,
 work_date date not null,
 clock_in time(0),
 clock_out time(0),
 status text not null check (status in ('hadir','izin','sakit','cuti','alpa','libur','belum_direkonsiliasi')),
 notes text,
 scans jsonb not null default '[]'::jsonb check (jsonb_typeof(scans)='array'),
 source text not null check(source in ('machine','manual')),
 source_key text check(length(source_key)<=250),
 lock_version integer not null default 1 check(lock_version>0),
 updated_by uuid not null references public.app_users(id),
 updated_at timestamptz not null default now(),
 foreign key(company_id,employment_id) references public.employments(company_id,id),
 unique(company_id,employment_id,work_date),
 check(clock_in is null or clock_out is null or clock_in<=clock_out)
);
create index attendance_daily_date_idx on public.attendance_daily(company_id,work_date);
alter table public.attendance_daily enable row level security;
revoke all on public.attendance_daily from public,anon,authenticated;
grant select on public.attendance_daily to authenticated;
create policy attendance_daily_read on public.attendance_daily for select to authenticated using(private.can_read_company(company_id));
-- Atomic save with employment scope and optimistic version checks. No direct client writes.
create function public.save_attendance_daily(p_rows jsonb) returns integer
language plpgsql security definer set search_path='' as $$
declare r jsonb; c uuid; e uuid; d date; ci time(0); co time(0);
 st text; src text; n text; sk text; scan_values jsonb; ver integer; old public.attendance_daily%rowtype;
 saved integer:=0;
begin
 if auth.uid() is null or coalesce(jsonb_typeof(p_rows),'')<>'array' then raise exception 'Invalid attendance request'; end if;
 if jsonb_array_length(p_rows) not between 1 and 1000 or octet_length(p_rows::text)>2000000 then raise exception 'Maksimal 1000 hari / 2 MB'; end if;
 if exists(select 1 from jsonb_array_elements(p_rows) x group by x->>'company_id',x->>'employment_id',x->>'work_date' having count(*)>1) then raise exception 'Duplikat karyawan/tanggal'; end if;
 -- Sorted locking prevents parallel bulk imports acquiring the same employees in opposite order.
 for r in select value from jsonb_array_elements(p_rows) order by value->>'company_id',value->>'employment_id',value->>'work_date' loop
  if jsonb_typeof(r)<>'object' then raise exception 'Invalid row'; end if;
  c:=(r->>'company_id')::uuid; e:=(r->>'employment_id')::uuid; d:=(r->>'work_date')::date;
  if c is null or e is null or d is null or not coalesce(private.can_read_company(c),false) then raise exception 'Forbidden' using errcode='42501'; end if;
  perform 1 from public.employments where id=e and company_id=c and lifecycle<>'archived' and joined_on<=d and (ended_on is null or ended_on>=d) for update;
  if not found then raise exception 'Tanggal di luar masa kerja: %',d; end if;
  ci:=nullif(r->>'clock_in','')::time(0); co:=nullif(r->>'clock_out','')::time(0);
  st:=r->>'status'; src:=r->>'source'; sk:=nullif(r->>'source_key',''); n:=nullif(r->>'notes',''); ver:=(r->>'expected')::integer;
  scan_values:=coalesce(r->'scans','[]'::jsonb);
  if st is null or st not in ('hadir','izin','sakit','cuti','alpa','libur','belum_direkonsiliasi') or src is null or src not in ('machine','manual') or length(coalesce(n,''))>5000 or (ci is not null and co is not null and ci>co) then raise exception 'Data harian tidak valid: %',d; end if;
  if jsonb_typeof(scan_values)<>'array' then raise exception 'Invalid scans'; end if;
  if jsonb_array_length(scan_values)>300 or exists(select 1 from jsonb_array_elements(scan_values) x where jsonb_typeof(x)<>'string' or (x#>>'{}') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$') then raise exception 'Invalid scans'; end if;
  if src='machine' then
   if sk is null or length(sk)>250 then raise exception 'Invalid source identity'; end if;
   -- Recompute from scans at the database boundary, never trust machine status labels.
   select min((x#>>'{}')::time) filter(where (x#>>'{}')::time<=time '12:00'), max((x#>>'{}')::time) filter(where (x#>>'{}')::time>time '12:00') into ci,co from jsonb_array_elements(scan_values) x;
   if ci is null and co is null then raise exception 'Scan kosong'; end if;
   st:=case when ci is not null and co is not null then 'hadir' else 'belum_direkonsiliasi' end;
  end if;
  select * into old from public.attendance_daily where company_id=c and employment_id=e and work_date=d for update;
  if found then
   if old.lock_version is distinct from ver then raise exception 'Data berubah, muat ulang: %',d; end if;
   if src='machine' and old.source='manual' then raise exception 'Koreksi manual tidak boleh ditimpa: %',d; end if;
   if src='manual' then scan_values:=old.scans; sk:=old.source_key; end if;
   if src='machine' and exists(select 1 from jsonb_array_elements(old.scans) x where not scan_values @> jsonb_build_array(x)) then raise exception 'Scan sebelumnya tidak boleh hilang: %',d; end if;
   update public.attendance_daily set clock_in=ci,clock_out=co,status=st,source=src,source_key=sk,scans=scan_values,notes=n,lock_version=old.lock_version+1,updated_by=auth.uid(),updated_at=now() where id=old.id;
  else
   if ver is not null then raise exception 'Data berubah, muat ulang: %',d; end if;
   insert into public.attendance_daily(company_id,employment_id,work_date,clock_in,clock_out,status,source,source_key,scans,notes,updated_by) values(c,e,d,ci,co,st,src,case when src='machine' then sk else null end,scan_values,n,auth.uid());
  end if;
  saved:=saved+1;
 end loop;
 return saved;
end $$;
revoke all on function public.save_attendance_daily(jsonb) from public,anon,authenticated;
grant execute on function public.save_attendance_daily(jsonb) to authenticated;
-- Return only unambiguous identities in the caller's visible companies.
create function public.attendance_daily_identities() returns table(source_key text,employment_id uuid)
language sql stable security invoker set search_path='' as $$
 select d.source_key, min(d.employment_id::text)::uuid from public.attendance_daily d where d.source_key is not null group by d.source_key having count(distinct d.employment_id)=1;
$$;
revoke all on function public.attendance_daily_identities() from public,anon,authenticated;
grant execute on function public.attendance_daily_identities() to authenticated;
commit;
