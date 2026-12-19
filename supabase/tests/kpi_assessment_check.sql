-- Smoke test; all fabricated data and revisions are rolled back.
begin;
select set_config('request.jwt.claim.sub',(select id::text from public.app_users where global_role='owner_hr' and active limit 1),true);
set local role authenticated;
do $$ declare c uuid; c2 uuid; p uuid; cp uuid; e uuid; a uuid; rid uuid; ver int; val numeric; s jsonb:='{"TASK":80,"QUALITY":90,"COMPLIANCE":70,"TIMELINESS":85,"TEAMWORK":95}'; begin
 select id into c from public.companies order by id limit 1;
 select id into c2 from public.companies where id<>c order by id limit 1;
 select id into p from public.positions order by code limit 1;
 cp:=public.enable_company_position(c,p);
 e:=public.create_employee(c,cp,'KPI-TEST-'||gen_random_uuid()::text,'TEST ONLY',date '2026-12-01',null,true);
 select id into a from public.employee_assignments where employment_id=e;
 rid:=public.save_monthly_assessment(c,a,date '2026-12-01',s,'test',null,true);
 select final_score,lock_version into val,ver from public.assessments where id=rid;
 if val is distinct from 82.75::numeric then raise exception 'Weighted score mismatch: %',val; end if;
 perform public.save_monthly_assessment(c,a,date '2026-12-01',jsonb_set(s,'{TASK}','100'),'amended',ver,true);
 select final_score,lock_version into val,ver from public.assessments where id=rid;
 if val is distinct from 88.75::numeric then raise exception 'Editable result mismatch: %',val; end if;
 if not exists(select 1 from public.v_performance_by_company where company_id=c and month_start=date '2026-12-01' and completed_count=1 and avg_score=88.75) then raise exception 'Dashboard aggregate mismatch'; end if;
 begin perform public.save_monthly_assessment(c,a,date '2026-12-01',s,'stale',ver-1,true); raise exception 'Stale write succeeded'; exception when raise_exception then if sqlerrm<>'Version conflict' then raise; end if; end;
 begin perform public.save_monthly_assessment(c,a,date '2026-12-01','{"TASK":80}'::jsonb,'incomplete',ver,true); raise exception 'Incomplete score accepted'; exception when raise_exception then if sqlerrm<>'All indicators required to mark complete' then raise; end if; end;
 begin perform public.save_monthly_assessment(c2,a,date '2026-12-01',s,'cross-company',null,true); raise exception 'Cross-company write succeeded'; exception when raise_exception then if sqlerrm<>'Assignment not found' then raise; end if; end;
 begin perform public.save_manual_kpi_template(c,p,'Bad weights',date '2026-12-01','[{"code":"X","label":"X","weight_bp":100}]'); raise exception 'Invalid weights accepted'; exception when raise_exception then if sqlerrm<>'Weights must total 10000 basis points' then raise; end if; end;
 perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000000',true);
 if (select count(*) from public.assessments)<>0 or (select count(*) from public.kpi_indicators)<>0 then raise exception 'Unauthorized read'; end if;
end $$;
reset role;
do $$ begin if (select count(*) from private.assessment_revisions where previous_result->>'final_note'='test')<>1 then raise exception 'Revision history missing'; end if; end $$;
rollback;
select 'PASS: 82.75 -> 88.75; completed score editable; history saved; stale, incomplete, cross-CV and invalid weights denied' as test_result,(select count(*) from public.assessments) as actual_assessments,(select count(*) from public.kpi_templates) as templates;