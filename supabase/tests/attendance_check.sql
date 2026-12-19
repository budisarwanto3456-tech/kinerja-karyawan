-- Synthetic attendance smoke test; never persists test employees or scans.
begin;
select set_config('request.jwt.claim.sub',(select id::text from public.app_users where global_role='owner_hr' and active limit 1),true);
set local role authenticated;
do $$ declare c uuid; c2 uuid; p uuid; cp uuid; e uuid; d uuid; b uuid; r jsonb; s uuid; rows jsonb:='[{"external_code":"T007","event_at":"2026-12-03T08:00:00+07:00","event_type":"in"},{"external_code":"T007","event_at":"2026-12-03T08:00:00+07:00","event_type":"in"}]'; begin
 select id into c from public.companies order by id limit 1; select id into c2 from public.companies where id<>c order by id limit 1; select id into p from public.positions order by code limit 1;
 cp:=public.enable_company_position(c,p); e:=public.create_employee(c,cp,'ATT-TEST-'||gen_random_uuid()::text,'TEST ONLY',date '2026-12-01',null,true);
 d:=public.create_attendance_device(c,'TEST-'||gen_random_uuid()::text,'TEST DEVICE');
 r:=public.preview_fingerprint_import(c,d,date '2026-12-01',rows); b:=(r->>'batch_id')::uuid;
 if (r->'totals'->>'unmapped')::int<>2 then raise exception 'Unmapped check failed: %',r; end if;
 begin perform public.commit_fingerprint_import(c,b); raise exception 'Unmapped import succeeded'; exception when raise_exception then if sqlerrm<>'Resolve invalid and unmapped rows before commit' then raise; end if; end;
 perform public.map_fingerprint_id(c,d,'T007',e,date '2026-12-01');
 begin perform public.map_fingerprint_id(c,d,'T007',e,date '2026-12-02'); raise exception 'Overlap accepted'; exception when raise_exception then if sqlerrm<>'Overlapping fingerprint mapping' then raise; end if; end;
 r:=public.preview_fingerprint_import(c,d,date '2026-12-01',rows); b:=(r->>'batch_id')::uuid;
 if (r->'totals'->>'valid')::int<>1 or (r->'totals'->>'duplicate')::int<>1 then raise exception 'Preview mismatch: %',r; end if;
 r:=public.commit_fingerprint_import(c,b); if (r->>'inserted')::int<>1 then raise exception 'Commit mismatch'; end if;
 r:=public.commit_fingerprint_import(c,b); if (select count(*) from public.attendance_raw_events where device_id=d)<>1 then raise exception 'Repeated commit duplicated event'; end if;
 r:=public.preview_fingerprint_import(c,d,date '2026-12-01',rows); if (r->'totals'->>'duplicate')::int<>2 then raise exception 'Repeated import duplicate mismatch'; end if;
 r:=public.commit_fingerprint_import(c,(r->>'batch_id')::uuid); if (r->>'inserted')::int<>0 then raise exception 'Duplicate inserted'; end if;
 s:=public.save_manual_attendance_summary(c,e,date '2026-12-01','{"present_days":20,"late_minutes":null}','verified manual',true,null);
 s:=public.save_manual_attendance_summary(c,e,date '2026-12-01','{"present_days":21,"late_minutes":0}','corrected',true,1);
 if (select count(*) from public.attendance_summaries where employment_id=e)<>2 or not exists(select 1 from public.attendance_summaries where id=s and version_no=2 and is_current) then raise exception 'Summary history mismatch'; end if;
 begin perform public.preview_fingerprint_import(c2,d,date '2026-12-01',rows); raise exception 'Cross-company preview succeeded'; exception when raise_exception then if sqlerrm<>'Invalid device/company' then raise; end if; end;
 perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000000',true);
 if (select count(*) from public.attendance_raw_events)<>0 or (select count(*) from public.attendance_summaries)<>0 then raise exception 'Unauthorized read'; end if;
end $$;
reset role;
rollback;
select 'PASS: unmapped blocked, overlap denied, dedup within/repeated import, editable summary history, cross-CV and unauthorized read denied' as result,(select count(*) from public.attendance_raw_events) as real_scans,(select count(*) from public.attendance_summaries) as real_summaries;