-- Transactional smoke tests: all synthetic records rolled back.
begin;
select set_config('request.jwt.claim.sub',(select id::text from public.app_users where global_role='owner_hr' and active limit 1),true);
set local role authenticated;
do $$ declare c1 uuid; c2 uuid; p uuid; cp uuid; e uuid; ver int; code text:='TEST-'||gen_random_uuid()::text; begin
 select id into c1 from public.companies order by id limit 1;
 select id into c2 from public.companies where id<>c1 order by id limit 1;
 select id into p from public.positions order by positions.code limit 1;
 if c1 is null or c2 is null or p is null then raise exception 'Missing test prerequisites'; end if;
 cp:=public.enable_company_position(c1,p);
 e:=public.create_employee(c1,cp,code,'SYNTHETIC TEST ONLY',current_date,null,null);
 if not exists(select 1 from public.employee_assignments where employment_id=e and company_id=c1 and is_primary) then raise exception 'Assignment was not created'; end if;
 ver:=public.update_employee(c1,e,1,'SYNTHETIC TEST UPDATED',null,null,null);
 if ver<>2 then raise exception 'Version was not incremented'; end if;
 begin perform public.update_employee(c1,e,1,'STALE',null,null,null); raise exception 'Unexpected stale write'; exception when raise_exception then if sqlerrm<>'Employee not found, inactive, or version conflict' then raise; end if; end;
 begin perform public.create_employee(c2,cp,code,'CROSS-CV TEST',current_date,null,null); raise exception 'Unexpected cross-company write'; exception when raise_exception then if sqlerrm<>'Invalid company or position' then raise; end if; end;
 begin perform public.create_employee(c1,cp,lower(code),'DUPLICATE TEST',current_date,null,null); raise exception 'Unexpected duplicate'; exception when unique_violation then null; end;
 if has_column_privilege('authenticated','public.employments','person_id','SELECT') then raise exception 'Private identifier exposed'; end if;
 perform set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000000',true);
 if (select count(id) from public.employments)<>0 or (select count(*) from public.job_descriptions)<>0 then raise exception 'Unprovisioned account sees HR rows'; end if;
 begin perform public.create_employee(c1,cp,code,'UNAUTHORIZED TEST',current_date,null,null); raise exception 'Unauthorized RPC succeeded'; exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
select 'PASS: create, primary assignment, optimistic update, stale write, cross-company rejection, duplicate code, private identity, and unprovisioned denial' as test_result, (select count(*) from public.employments) as employee_count, (select count(*) from public.company_positions) as company_positions, (select count(*) from public.job_descriptions where status='draft') as jd_drafts;