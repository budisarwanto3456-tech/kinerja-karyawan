-- HRPH 0001: foundation only; approved KPI and grade policies intentionally absent.
begin;
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
create table public.app_users (
 id uuid primary key references auth.users(id) on delete restrict,
 display_name text not null check(length(trim(display_name))>0),
 global_role text not null default 'member' check(global_role in ('owner_hr','member')),
 active boolean not null default true, created_at timestamptz not null default now()
);
create table public.companies (
 id uuid primary key default gen_random_uuid(), code text not null unique,
 legal_name text not null, business_description text not null,
 timezone text not null default 'Asia/Jakarta', active boolean not null default true,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.company_memberships (
 company_id uuid not null references public.companies(id), user_id uuid not null references public.app_users(id),
 role text not null check(role in ('company_hr','company_viewer')), active boolean not null default true,
 created_at timestamptz not null default now(), primary key(company_id,user_id)
);
create table public.job_groups (
 id uuid primary key default gen_random_uuid(), code text not null unique, name text not null,
 active boolean not null default true, created_at timestamptz not null default now()
);
create table public.positions (
 id uuid primary key default gen_random_uuid(), job_group_id uuid not null references public.job_groups(id),
 code text not null unique, title text not null, active boolean not null default true,
 source_page text, source_status text not null default 'needs_review' check(source_status in ('available','needs_review')),
 created_at timestamptz not null default now()
);
create table public.company_positions (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 position_id uuid not null references public.positions(id), enabled boolean not null default false,
 local_title text, structural_parent_id uuid, technical_parent_id uuid,
 created_at timestamptz not null default now(), unique(company_id,id), unique(company_id,position_id),
 foreign key(company_id,structural_parent_id) references public.company_positions(company_id,id),
 foreign key(company_id,technical_parent_id) references public.company_positions(company_id,id),
 check(id is distinct from structural_parent_id and id is distinct from technical_parent_id)
);
create table private.audit_events (
 id uuid primary key default gen_random_uuid(), company_id uuid references public.companies(id),
 actor_user_id uuid references public.app_users(id), action text not null, resource_type text not null,
 resource_id uuid, request_id uuid not null default gen_random_uuid(), changed_at timestamptz not null default now(),
 reason text, before_meta jsonb, after_meta jsonb
);
create function private.is_owner() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.app_users where id=(select auth.uid()) and active and global_role='owner_hr');
$$;
create function private.can_read_company(p_company uuid) returns boolean language sql stable security definer set search_path='' as $$
 select p_company is not null and exists(select 1 from public.app_users u where u.id=(select auth.uid()) and u.active and (u.global_role='owner_hr' or exists(select 1 from public.company_memberships m where m.user_id=u.id and m.company_id=p_company and m.active and m.role='company_hr')));
$$;
create function private.has_app_access() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.app_users u where u.id=(select auth.uid()) and u.active and (u.global_role='owner_hr' or exists(select 1 from public.company_memberships m where m.user_id=u.id and m.active and m.role='company_hr')));
$$;
revoke all on function private.is_owner(), private.can_read_company(uuid), private.has_app_access() from public, anon, authenticated;
grant execute on function private.is_owner(), private.can_read_company(uuid), private.has_app_access() to authenticated;
revoke all on private.audit_events from public, anon, authenticated;
alter table private.audit_events enable row level security;
create function private.log_core_change() returns trigger language plpgsql security definer set search_path='' as $$
declare payload jsonb; c uuid; r uuid; a uuid;
begin
 if tg_op='DELETE' then payload=to_jsonb(old); else payload=to_jsonb(new); end if;
 r=(payload->>'id')::uuid; c=(payload->>'company_id')::uuid;
 if tg_table_name='companies' then c=r; end if;
 select id into a from public.app_users where id=auth.uid();
 insert into private.audit_events(company_id,actor_user_id,action,resource_type,resource_id) values(c,a,tg_op,tg_table_name,r);
 if tg_op='DELETE' then return old; end if; return new;
end; $$;
revoke all on function private.log_core_change() from public, anon, authenticated;
do $$ declare t text; begin
 foreach t in array array['app_users','companies','company_memberships','job_groups','positions','company_positions'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public, anon, authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('create trigger audit_change after insert or update on public.%I for each row execute function private.log_core_change()',t);
 end loop;
end $$;
create policy app_users_read on public.app_users for select to authenticated using (private.is_owner() or (id=(select auth.uid()) and active));
create policy companies_read on public.companies for select to authenticated using (private.can_read_company(id));
create policy memberships_read on public.company_memberships for select to authenticated using (private.is_owner() or (user_id=(select auth.uid()) and active and private.can_read_company(company_id)));
create policy job_groups_read on public.job_groups for select to authenticated using (private.has_app_access());
create policy positions_read on public.positions for select to authenticated using (private.has_app_access());
create policy company_positions_read on public.company_positions for select to authenticated using (private.can_read_company(company_id));
create index memberships_user_idx on public.company_memberships(user_id,company_id);
create index audit_company_time_idx on private.audit_events(company_id,changed_at desc);
commit;
