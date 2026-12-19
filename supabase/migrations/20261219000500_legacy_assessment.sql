-- HRPH 0005 (REKONSTRUKSI dari database live, 2026-12-19):
-- Migration dasar penilaian legacy lima aspek (rating 1-5 + N/A).
--
-- PENTING:
-- * Di database live hr-performance-hub migration ini SUDAH terpasang.
--   Jangan jalankan ulang di sana.
-- * File ini direkonstruksi dari definisi live (kolom, constraint, dan
--   pg_get_functiondef diekspor persis 2026-12-19 malam) karena versi
--   aslinya tidak pernah masuk repo.
-- * Schema live sudah berkembang melampaui migration 0001-0004 di repo
--   (mis. company_memberships, company_positions, kpi_templates.archived,
--   positions.active, private.* helper). Fungsi di bawah mengasumsikan
--   schema live tersebut; untuk database baru, schema dasar itu harus
--   direkonstruksi terlebih dahulu.
-- * Konfigurasi template legacy (20 jabatan, KPI per departemen) adalah
--   data, bukan DDL, dan tidak disertakan. Perbaikan nama indikator ke
--   contoh HRD ada di migration 0006 (versi 3).
-- * private.score_legacy merenormalisasi bobot indikator N/A dan aspek
--   yang seluruhnya N/A, sama seperti perhitungan di aplikasi.

begin;

alter table public.kpi_template_versions
  add column if not exists legacy_config jsonb;
alter table public.assessments
  add column if not exists legacy_metadata jsonb;
alter table public.assessments
  add column if not exists legacy_aspect_scores jsonb;
alter table public.assessment_details
  add column if not exists legacy_rating integer;
alter table public.assessment_details
  add column if not exists not_applicable boolean not null default false;

do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'assessment_details_legacy_rating_check') then
    alter table public.assessment_details
      add constraint assessment_details_legacy_rating_check
      check (legacy_rating >= 1 and legacy_rating <= 5);
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'legacy_rating_na') then
    alter table public.assessment_details
      add constraint legacy_rating_na
      check (not not_applicable or legacy_rating is null);
  end if;
end $$;

-- Definisi persis dari database live (pg_get_functiondef, 2026-12-19).

CREATE OR REPLACE FUNCTION private.can_read_company(p_company uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select p_company is not null and exists(select 1 from public.app_users u where u.id=(select auth.uid()) and u.active and (u.global_role='owner_hr' or exists(select 1 from public.company_memberships m where m.user_id=u.id and m.company_id=p_company and m.active and m.role='company_hr')));
$function$;

CREATE OR REPLACE FUNCTION private.score_legacy(cfg jsonb, scores jsonb, complete boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
declare a jsonb; i jsonb; val jsonb; r numeric; w numeric; sw numeric; ss numeric; aspect_val numeric; weighted numeric:=0; denom numeric:=0; result numeric; breakdown jsonb:='{}';
begin
 for a in select value from jsonb_array_elements(cfg->'aspects') loop
  sw:=0; ss:=0;
  for i in select value from jsonb_array_elements(a->'indicators') where (value->>'active')::boolean loop
   val:=scores->(i->>'id');
   if val is null or jsonb_typeof(val)='null' then if complete then raise exception 'Lengkapi indikator atau pilih N/A'; end if; continue; end if;
   if val='"na"'::jsonb then continue; end if;
   if jsonb_typeof(val)<>'number' then raise exception 'Skor harus 1 sampai 5 atau N/A'; end if;
   r:=(val::text)::numeric; if r<>trunc(r) or r not between 1 and 5 then raise exception 'Skor harus bilangan bulat 1 sampai 5'; end if;
   w:=(i->>'weight')::numeric; ss:=ss+r*20*w; sw:=sw+w;
  end loop;
  aspect_val:=case when sw>0 then ss/sw end; breakdown:=breakdown||jsonb_build_object(a->>'id',aspect_val);
  w:=(a->>'weight')::numeric; if sw>0 and w>0 then weighted:=weighted+aspect_val*w; denom:=denom+w; end if;
 end loop;
 if complete and denom=0 then raise exception 'Minimal satu aspek berbobot memiliki nilai'; end if;
 result:=case when denom>0 then round(weighted/denom,2) end;
 return jsonb_build_object('total',result,'aspects',breakdown,'grade',case when result is null then null when result>=90 then 'A' when result>=80 then 'B' when result>=70 then 'C' when result>=60 then 'D' else 'E' end);
end $function$;

CREATE OR REPLACE FUNCTION public.save_legacy_kpi_template(p_company uuid, p_position uuid, p_name text, p_month date, p_config jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v uuid; t uuid; a jsonb; i jsonb; n int; j int:=0; aw numeric; total numeric:=0; iw numeric; indicators int:=0; ids text[]:='{}'; groups text[]:='{}'; active_count int;
begin
 if (p_company is null and not private.is_owner()) or (p_company is not null and not private.can_read_company(p_company)) then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_month is null or extract(day from p_month)<>1 or nullif(trim(p_name),'') is null or not exists(select 1 from public.positions where id=p_position and active) then raise exception 'Invalid template'; end if;
 if p_company is not null and not exists(select 1 from public.company_positions where company_id=p_company and position_id=p_position and enabled) then raise exception 'Position not enabled in company'; end if;
 if jsonb_typeof(p_config->'aspects') is distinct from 'array' or jsonb_array_length(p_config->'aspects')<>5 or octet_length(p_config::text)>120000 then raise exception 'Invalid aspect configuration'; end if;
 for a in select value from jsonb_array_elements(p_config->'aspects') loop
  if coalesce(a->>'id','') not in ('discipline','performance','quality','attitude','initiative') or (a->>'id')=any(groups) or nullif(trim(a->>'name'),'') is null or jsonb_typeof(a->'weight') is distinct from 'number' or jsonb_typeof(a->'indicators') is distinct from 'array' then raise exception 'Invalid aspect'; end if;
  groups:=array_append(groups,a->>'id'); aw:=(a->>'weight')::numeric; if aw not between 0 and 100 then raise exception 'Invalid aspect weight'; end if; total:=total+aw; active_count:=0;
  for i in select value from jsonb_array_elements(a->'indicators') loop
   if coalesce(i->>'id','') !~ '^[A-Za-z0-9_-]{1,64}$' or (i->>'id')=any(ids) or nullif(trim(i->>'name'),'') is null or jsonb_typeof(i->'active') is distinct from 'boolean' or jsonb_typeof(i->'weight') is distinct from 'number' then raise exception 'Invalid indicator'; end if;
   ids:=array_append(ids,i->>'id'); iw:=(i->>'weight')::numeric; if iw<=0 or iw>10000 then raise exception 'Invalid indicator weight'; end if;
   indicators:=indicators+1; if (i->>'active')::boolean then active_count:=active_count+1; end if;
  end loop;
  if active_count=0 then raise exception 'Setiap aspek perlu indikator aktif'; end if;
 end loop;
 if abs(total-100)>.001 or indicators>150 then raise exception 'Total bobot harus 100 persen, maksimal 150 indikator'; end if;
 if p_company is null then insert into public.kpi_templates(position_id,name) values(p_position,trim(p_name)) on conflict(position_id) where company_id is null do nothing;
 else insert into public.kpi_templates(company_id,position_id,name) values(p_company,p_position,trim(p_name)) on conflict(company_id,position_id) where company_id is not null do nothing; end if;
 select id into t from public.kpi_templates where company_id is not distinct from p_company and position_id=p_position and not archived for update;
 if t is null then raise exception 'Template unavailable'; end if;
 select coalesce(max(version_no),0)+1 into n from public.kpi_template_versions where template_id=t;
 insert into public.kpi_template_versions(template_id,version_no,effective_from,approved_by,source_note,legacy_config) values(t,n,p_month,auth.uid(),'Legacy HRCore 1–5/N/A approved by HRD',p_config) returning id into v;
 for a in select value from jsonb_array_elements(p_config->'aspects') loop
  for i in select value from jsonb_array_elements(a->'indicators') where (value->>'active')::boolean loop
   j:=j+1; insert into public.kpi_indicators(version_id,indicator_code,label,category,weight_bp,display_order) values(v,i->>'id',trim(i->>'name'),a->>'id',1,j);
  end loop;
 end loop;
 return v;
end $function$;

CREATE OR REPLACE FUNCTION public.save_monthly_assessment(p_company uuid, p_assignment uuid, p_month date, p_scores jsonb, p_note text, p_expected integer DEFAULT NULL::integer, p_complete boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a public.employee_assignments%rowtype; e public.employments%rowtype; old_result public.assessments%rowtype; p uuid; r uuid; v uuid; result uuid; pos uuid; score_value numeric; n int; total int; cfg jsonb; scored jsonb; meta jsonb; grade_id uuid;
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
 select legacy_config into cfg from public.kpi_template_versions where id=v;
 if cfg is null then
  select count(*),sum(weight_bp) into n,total from public.kpi_indicators where version_id=v;
  if n=0 or total<>10000 then raise exception 'Invalid template weights'; end if;
  if exists(select 1 from jsonb_each(p_scores) j where not exists(select 1 from public.kpi_indicators k where k.version_id=v and k.indicator_code=j.key)) then raise exception 'Unknown indicator'; end if;
  if exists(select 1 from jsonb_each(p_scores) j where case when jsonb_typeof(j.value)='null' then false when jsonb_typeof(j.value)='number' then (j.value::text)::numeric not between 0 and 100 else true end) then raise exception 'Score must be numeric 0 to 100'; end if;
  if p_complete and exists(select 1 from public.kpi_indicators k where version_id=v and coalesce(jsonb_typeof(p_scores->k.indicator_code),'null')='null') then raise exception 'All indicators required to mark complete'; end if;
 else
  meta:=coalesce(p_scores->'_meta','{}'::jsonb);
  if jsonb_typeof(meta)<>'object' or octet_length(meta::text)>16000 or exists(select 1 from jsonb_each(meta) where key not in ('supervisor','confirmedAt','supervisorNote','observation','recommendation','support') or jsonb_typeof(value)<>'string') then raise exception 'Invalid evaluation metadata'; end if;
  if p_complete and (coalesce(trim(meta->>'supervisor'),'')='' or coalesce(trim(meta->>'confirmedAt'),'')='' or coalesce(trim(meta->>'supervisorNote'),'')='') then raise exception 'Isi nama pengawas, tanggal dan keterangan konfirmasi'; end if;
  if coalesce(meta->>'confirmedAt','')<>'' and (meta->>'confirmedAt') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Invalid confirmation date'; end if;
  if exists(select 1 from jsonb_each(p_scores - '_meta') j where not exists(select 1 from public.kpi_indicators k where k.version_id=v and k.indicator_code=j.key)) then raise exception 'Unknown indicator'; end if;
  scored:=private.score_legacy(cfg,p_scores-'_meta',p_complete);
 end if;
 if result is null then
  insert into public.assessment_periods(company_id,month_start) values(p_company,p_month) on conflict(company_id,month_start) do nothing;
  select id into p from public.assessment_periods where company_id=p_company and month_start=p_month;
  insert into public.assessment_roster(company_id,period_id,assignment_id) values(p_company,p,p_assignment) on conflict(period_id,assignment_id) do nothing;
  select id into r from public.assessment_roster where period_id=p and assignment_id=p_assignment;
  insert into public.assessments(company_id,roster_id,template_version_id,identity_snapshot,updated_by) values(p_company,r,v,jsonb_build_object('employee_code',e.employee_code,'full_name',e.full_name,'position_id',pos),auth.uid()) returning id into result;
 else
  insert into private.assessment_revisions(company_id,assessment_id,previous_version,previous_result,previous_details,changed_by) values(p_company,result,old_result.lock_version,to_jsonb(old_result),(select coalesce(jsonb_agg(to_jsonb(d)),'[]') from public.assessment_details d where assessment_id=result),auth.uid());
 end if;
 if cfg is null then
  insert into public.assessment_details(company_id,assessment_id,template_version_id,indicator_id,indicator_code,label,weight_bp,manual_score)
  select p_company,result,v,k.id,k.indicator_code,k.label,k.weight_bp,case when jsonb_typeof(p_scores->k.indicator_code)='number' then (p_scores->>k.indicator_code)::numeric else null end from public.kpi_indicators k where version_id=v
  on conflict(assessment_id,indicator_id) do update set manual_score=excluded.manual_score;
  if p_complete then select round(sum(manual_score*weight_bp)/10000,2) into score_value from public.assessment_details where assessment_id=result; else score_value:=null; end if;
  update public.assessments set status=case when p_complete then 'completed' else 'draft' end,final_score=score_value,final_note=p_note,updated_by=auth.uid() where id=result;
 else
  insert into public.assessment_details(company_id,assessment_id,template_version_id,indicator_id,indicator_code,label,weight_bp,manual_score,legacy_rating,not_applicable)
  select p_company,result,v,k.id,k.indicator_code,k.label,k.weight_bp,
   case when jsonb_typeof(p_scores->k.indicator_code)='number' then (p_scores->>k.indicator_code)::numeric*20 else null end,
   case when jsonb_typeof(p_scores->k.indicator_code)='number' then ((p_scores->>k.indicator_code)::numeric)::int else null end,
   coalesce(p_scores->>k.indicator_code='na',false)
  from public.kpi_indicators k where version_id=v
  on conflict(assessment_id,indicator_id) do update set manual_score=excluded.manual_score,legacy_rating=excluded.legacy_rating,not_applicable=excluded.not_applicable;
  if p_complete then
    score_value:=(scored->>'total')::numeric;
    select gv.id into grade_id from public.grade_versions gv join public.grade_schemes gs on gs.id=gv.scheme_id where gs.company_id is null and gs.name='Kategori evaluasi legacy' and not gs.archived and gv.status='published' and gv.effective_from<=p_month order by gv.effective_from desc,gv.version_no desc limit 1;
  else score_value:=null; end if;
  update public.assessments set status=case when p_complete then 'completed' else 'draft' end,final_score=score_value,final_note=p_note,updated_by=auth.uid(),legacy_metadata=meta,legacy_aspect_scores=scored->'aspects',grade_version_id=case when p_complete then grade_id end,grade_label=case when p_complete then scored->>'grade' end where id=result;
 end if;
 return result;
end $function$;
revoke all on function public.save_legacy_kpi_template(uuid, uuid, text, date, jsonb)
  from public, anon;
grant execute on function public.save_legacy_kpi_template(uuid, uuid, text, date, jsonb)
  to authenticated;
revoke all on function public.save_monthly_assessment(uuid, uuid, date, jsonb, text, integer, boolean)
  from public, anon;
grant execute on function public.save_monthly_assessment(uuid, uuid, date, jsonb, text, integer, boolean)
  to authenticated;

commit;
