-- Approved baseline from prototype; general indicators, not job-specific numeric targets.
begin;
select set_config('request.jwt.claim.sub',(select id::text from public.app_users where global_role='owner_hr' and active limit 1),true);
set local role authenticated;
select public.save_manual_kpi_template(null,p.id,'KPI Umum - '||p.title,date '2026-12-01','[
{"code":"TASK","label":"Pencapaian tugas","weight_bp":3000},
{"code":"QUALITY","label":"Kualitas hasil kerja","weight_bp":2500},
{"code":"COMPLIANCE","label":"Kepatuhan prosedur","weight_bp":2000},
{"code":"TIMELINESS","label":"Ketepatan waktu","weight_bp":1500},
{"code":"TEAMWORK","label":"Kolaborasi tim","weight_bp":1000}
]'::jsonb) from public.positions p where p.active and not exists(select 1 from public.kpi_templates t where t.position_id=p.id and t.company_id is null);
reset role;
commit;
select (select count(*) from public.kpi_templates where company_id is null) as general_templates,(select count(*) from public.kpi_template_versions where status='published') as published_versions,(select count(*) from public.kpi_indicators) as indicators,(select count(*) from public.grade_bands) as grade_bands,(select count(*) from public.assessments) as real_assessments;