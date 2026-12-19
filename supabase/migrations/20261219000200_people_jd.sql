-- HRPH 0002: employee master, assignments and draft job descriptions.
begin;
create table private.people (
 id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(),
 created_by uuid references public.app_users(id)
);
alter table private.people enable row level security;
revoke all on private.people from public, anon, authenticated;
create table public.employments (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 person_id uuid not null references private.people(id), employee_code text not null check(length(trim(employee_code)) between 1 and 64),
 full_name text not null check(length(trim(full_name)) between 1 and 200), joined_on date not null, ended_on date,
 employment_type text, lifecycle text not null default 'active' check(lifecycle in ('active','ended','archived')),
 assessment_eligible boolean, notes text, created_by uuid references public.app_users(id),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(), lock_version int not null default 1,
 unique(company_id,id), unique(company_id,employee_code), check(ended_on is null or ended_on>=joined_on)
);
create unique index employment_code_ci on public.employments(company_id,lower(employee_code));
create table public.employee_assignments (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 employment_id uuid not null, company_position_id uuid not null, valid_from date not null, valid_to date,
 is_primary boolean not null default true, active boolean not null default true, assignment_note text,
 created_by uuid references public.app_users(id), created_at timestamptz not null default now(), updated_at timestamptz not null default now(), lock_version int not null default 1,
 unique(company_id,id), foreign key(company_id,employment_id) references public.employments(company_id,id),
 foreign key(company_id,company_position_id) references public.company_positions(company_id,id),
 check(valid_to is null or valid_to>valid_from)
);
create table public.job_descriptions (
 id uuid primary key default gen_random_uuid(), company_id uuid references public.companies(id),
 position_id uuid not null references public.positions(id), version_no int not null check(version_no>0),
 effective_from date, effective_to date, status text not null default 'draft' check(status in ('draft','published','retired')),
 purpose text, reports_to text, direct_reports text, coordination text,
 responsibilities jsonb not null default '[]' check(jsonb_typeof(responsibilities)='array'),
 authorities jsonb not null default '[]' check(jsonb_typeof(authorities)='array'),
 source_kpis jsonb not null default '[]' check(jsonb_typeof(source_kpis)='array'),
 source_filename text not null, source_pages text not null, review_note text,
 approved_by uuid references public.app_users(id), approved_at timestamptz,
 created_by uuid references public.app_users(id), created_at timestamptz not null default now(), updated_at timestamptz not null default now(), lock_version int not null default 1,
 foreign key(company_id,position_id) references public.company_positions(company_id,position_id),
 check(effective_to is null or (effective_from is not null and effective_to>effective_from)),
 check(status='draft' or (approved_by is not null and approved_at is not null and effective_from is not null))
);
create unique index jd_global_version on public.job_descriptions(position_id,version_no) where company_id is null;
create unique index jd_company_version on public.job_descriptions(company_id,position_id,version_no) where company_id is not null;
create index employment_company_lifecycle_idx on public.employments(company_id,lifecycle,full_name);
create index employment_person_idx on public.employments(company_id,person_id);
create index assignment_employment_date_idx on public.employee_assignments(company_id,employment_id,valid_from,valid_to);
create function private.bump_version() returns trigger language plpgsql set search_path='' as $$ begin new.updated_at=now(); new.lock_version=old.lock_version+1; return new; end $$;
create function private.validate_assignment() returns trigger language plpgsql set search_path='' as $$
declare e public.employments%rowtype;
begin
 select * into e from public.employments where id=new.employment_id and company_id=new.company_id for update;
 if not found then raise exception 'Invalid employment/company'; end if;
 if new.valid_from<e.joined_on or (e.ended_on is not null and (new.valid_to is null or new.valid_to>e.ended_on+1)) then raise exception 'Assignment outside employment dates'; end if;
 if new.active and not exists(select 1 from public.company_positions where id=new.company_position_id and company_id=new.company_id and enabled) then raise exception 'Position not enabled for company'; end if;
 if new.is_primary and new.active and exists(select 1 from public.employee_assignments a where a.employment_id=new.employment_id and a.company_id=new.company_id and a.id<>new.id and a.is_primary and a.active and daterange(a.valid_from,a.valid_to,'[)') && daterange(new.valid_from,new.valid_to,'[)')) then raise exception 'Overlapping primary assignment'; end if;
 return new;
end $$;
create trigger assignment_validate before insert or update on public.employee_assignments for each row execute function private.validate_assignment();
create function private.jd_draft_guard() returns trigger language plpgsql set search_path='' as $$ begin
 if tg_op='UPDATE' and old.status<>'draft' then raise exception 'Approved JD is immutable'; end if;
 if new.status<>'draft' or new.approved_by is not null or new.approved_at is not null then raise exception 'JD publication workflow not enabled'; end if;
 return new;
end $$;
create trigger jd_draft_only before insert or update on public.job_descriptions for each row execute function private.jd_draft_guard();
revoke all on function private.bump_version(), private.validate_assignment(), private.jd_draft_guard() from public, anon, authenticated;
do $$ declare t text; begin
 foreach t in array array['employments','employee_assignments','job_descriptions'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public, anon, authenticated',t);
  execute format('create trigger bump_version before update on public.%I for each row execute function private.bump_version()',t);
  execute format('create trigger audit_change after insert or update on public.%I for each row execute function private.log_core_change()',t);
 end loop;
end $$;
grant select(id,company_id,employee_code,full_name,joined_on,ended_on,employment_type,lifecycle,assessment_eligible,notes,created_by,created_at,updated_at,lock_version) on public.employments to authenticated;
grant select on public.employee_assignments,public.job_descriptions to authenticated;
create policy employments_read on public.employments for select to authenticated using(private.can_read_company(company_id));
create policy assignments_read on public.employee_assignments for select to authenticated using(private.can_read_company(company_id));
create policy jd_read on public.job_descriptions for select to authenticated using(case when company_id is null then private.has_app_access() else private.can_read_company(company_id) end);
create function public.enable_company_position(p_company uuid,p_position uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; begin
 if not private.is_owner() then raise exception 'Forbidden' using errcode='42501'; end if;
 if not exists(select 1 from public.companies where id=p_company and active) or not exists(select 1 from public.positions where id=p_position and active) then raise exception 'Invalid company or position'; end if;
 insert into public.company_positions(company_id,position_id,enabled) values(p_company,p_position,true)
 on conflict(company_id,position_id) do update set enabled=true returning id into v_id;
 return v_id;
end $$;
create function public.create_employee(p_company uuid,p_company_position uuid,p_code text,p_name text,p_joined date,p_type text default null,p_eligible boolean default null) returns uuid language plpgsql security definer set search_path='' as $$
declare v_person uuid; v_employee uuid; begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 if not exists(select 1 from public.companies where id=p_company and active) or not exists(select 1 from public.company_positions where id=p_company_position and company_id=p_company and enabled) then raise exception 'Invalid company or position'; end if;
 insert into private.people(created_by) values(auth.uid()) returning id into v_person;
 insert into public.employments(company_id,person_id,employee_code,full_name,joined_on,employment_type,assessment_eligible,created_by) values(p_company,v_person,upper(trim(p_code)),trim(p_name),p_joined,p_type,p_eligible,auth.uid()) returning id into v_employee;
 insert into public.employee_assignments(company_id,employment_id,company_position_id,valid_from,created_by) values(p_company,v_employee,p_company_position,p_joined,auth.uid());
 return v_employee;
end $$;
create function public.update_employee(p_company uuid,p_employee uuid,p_expected int,p_name text,p_type text,p_eligible boolean,p_notes text) returns int language plpgsql security definer set search_path='' as $$
declare v_version int; begin
 if not private.can_read_company(p_company) then raise exception 'Forbidden' using errcode='42501'; end if;
 update public.employments set full_name=trim(p_name),employment_type=p_type,assessment_eligible=p_eligible,notes=p_notes where id=p_employee and company_id=p_company and lock_version=p_expected and lifecycle='active' and exists(select 1 from public.companies where id=p_company and active) returning lock_version into v_version;
 if not found then raise exception 'Employee not found, inactive, or version conflict'; end if;
 return v_version;
end $$;
revoke all on function public.enable_company_position(uuid,uuid),public.create_employee(uuid,uuid,text,text,date,text,boolean),public.update_employee(uuid,uuid,int,text,text,boolean,text) from public, anon, authenticated;
grant execute on function public.enable_company_position(uuid,uuid),public.create_employee(uuid,uuid,text,text,date,text,boolean),public.update_employee(uuid,uuid,int,text,text,boolean,text) to authenticated;
commit;
