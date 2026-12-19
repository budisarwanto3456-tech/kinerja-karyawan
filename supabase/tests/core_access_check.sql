begin;
set local role authenticated;
do $$ begin
 if (select count(*) from public.companies) <> 0 or (select count(*) from public.positions) <> 0 then raise exception 'RLS failure: unprovisioned session sees records'; end if;
end $$;
reset role;
commit;
select c.relname as table_name, c.relrowsecurity as rls_enabled,
 has_table_privilege('anon',c.oid,'SELECT') as anon_read,
 has_table_privilege('authenticated',c.oid,'INSERT') as client_insert,
 has_table_privilege('authenticated',c.oid,'UPDATE') as client_update,
 has_table_privilege('authenticated',c.oid,'DELETE') as client_delete
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where (n.nspname='public' and c.relname in ('app_users','companies','company_memberships','job_groups','positions','company_positions')) or (n.nspname='private' and c.relname='audit_events')
order by c.relname;
