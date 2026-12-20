-- V09. Additive, transactional migration. Existing KPI, rosters, attendance and RLS retain their IDs.
begin;
alter table public.employments add column if not exists work_email text check (length(work_email)<=254), add column if not exists work_phone text check (length(work_phone)<=40);
grant select(work_email,work_phone) on public.employments to authenticated;

create table public.employee_mutations (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id), destination_company_id uuid not null references public.companies(id),
 source_employment_id uuid not null, destination_employment_id uuid not null, old_assignment_id uuid, new_assignment_id uuid not null,
 effective_on date not null, reason text not null check(length(trim(reason)) between 1 and 1000), created_by uuid references public.app_users(id), created_at timestamptz not null default now(),
 foreign key (company_id,source_employment_id) references public.employments(company_id,id),
 foreign key (destination_company_id,destination_employment_id) references public.employments(company_id,id),
 foreign key (company_id,old_assignment_id) references public.employee_assignments(company_id,id),
 foreign key (destination_company_id,new_assignment_id) references public.employee_assignments(company_id,id)
);
alter table public.employee_mutations enable row level security;
revoke all on public.employee_mutations from public,anon,authenticated;
grant select on public.employee_mutations to authenticated;
create policy mutation_read on public.employee_mutations for select to authenticated using (private.can_read_company(company_id) and private.can_read_company(destination_company_id));
create trigger audit_change after insert on public.employee_mutations for each row execute function private.log_core_change();

create function public.hr_update_employee_detail(p_company uuid,p_employee uuid,p_expected int,p_code text,p_name text,p_joined date,p_type text,p_eligible boolean,p_notes text,p_email text,p_phone text) returns integer language plpgsql security definer set search_path='' as $$
declare e public.employments%rowtype; v int;
begin
 if not private.can_read_company(p_company) then raise exception 'Akses ditolak' using errcode='42501'; end if;
 select * into e from public.employments where id=p_employee and company_id=p_company for update;
 if not found or e.lifecycle<>'active' or e.lock_version is distinct from p_expected then raise exception 'Karyawan tidak aktif atau data sudah berubah. Muat ulang.'; end if;
 if p_joined is null or p_joined>(now() at time zone 'Asia/Jakarta')::date or exists(select 1 from public.employee_assignments a where a.employment_id=e.id and a.valid_from<p_joined) or exists(select 1 from public.attendance_id_mappings a where a.employment_id=e.id and a.valid_from<p_joined) then raise exception 'Tanggal masuk tidak boleh melampaui riwayat penempatan atau absensi.'; end if;
 if nullif(trim(p_code),'') is null or nullif(trim(p_name),'') is null or length(p_code)>64 or length(p_name)>200 or length(coalesce(p_email,''))>254 or length(coalesce(p_phone,''))>40 then raise exception 'Detail karyawan tidak valid.'; end if;
 if nullif(trim(p_email),'') is not null and trim(p_email) !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'Email kerja tidak valid.'; end if;
 update public.employments set employee_code=upper(trim(p_code)),full_name=trim(p_name),joined_on=p_joined,employment_type=nullif(trim(p_type),''),assessment_eligible=p_eligible,notes=nullif(trim(p_notes),''),work_email=nullif(trim(p_email),''),work_phone=nullif(trim(p_phone),'') where id=e.id returning lock_version into v;
 return v;
end $$;
revoke all on function public.hr_update_employee_detail(uuid,uuid,int,text,text,date,text,boolean,text,text,text) from public,anon,authenticated;
grant execute on function public.hr_update_employee_detail(uuid,uuid,int,text,text,date,text,boolean,text,text,text) to authenticated;

create function public.hr_move_employee(p_company uuid,p_employee uuid,p_expected int,p_destination uuid,p_position uuid,p_code text,p_effective date,p_reason text) returns uuid language plpgsql security definer set search_path='' as $$
declare e public.employments%rowtype; olda public.employee_assignments%rowtype; cp uuid; dest uuid; newa uuid; nowday date := (now() at time zone 'Asia/Jakarta')::date;
begin
 if not private.can_read_company(p_company) or not private.can_read_company(p_destination) or (p_company<>p_destination and not private.is_owner()) then raise exception 'Akses mutasi ditolak' using errcode='42501'; end if;
 select * into e from public.employments where id=p_employee and company_id=p_company for update;
 if not found or e.lifecycle<>'active' or e.lock_version is distinct from p_expected then raise exception 'Karyawan tidak aktif atau data sudah berubah. Muat ulang.'; end if;
 if p_effective is null or p_effective>nowday or p_effective<e.joined_on or p_effective<date_trunc('month',nowday)::date then raise exception 'Pilih tanggal efektif pada bulan berjalan, tidak melewati hari ini.'; end if;
 if nullif(trim(p_reason),'') is null or length(p_reason)>1000 then raise exception 'Isi alasan mutasi (maksimal 1000 karakter).'; end if;
 if not exists(select 1 from public.companies where id=p_destination and active) or not exists(select 1 from public.positions where id=p_position and active) then raise exception 'Perusahaan atau jabatan tidak aktif.'; end if;
 select * into olda from public.employee_assignments where employment_id=e.id and company_id=p_company and is_primary and active and valid_from<=p_effective and (valid_to is null or valid_to>p_effective) for update;
 if exists(select 1 from public.employee_assignments where employment_id=e.id and active and (p_destination<>p_company or is_primary) and valid_from>=p_effective) then raise exception 'Ada penempatan mulai pada/setelah tanggal tersebut. Pilih tanggal setelah tanggal mulai penempatan.'; end if;
 if p_destination=p_company and olda.id is not null and exists(select 1 from public.company_positions where id=olda.company_position_id and position_id=p_position) then raise exception 'Jabatan tujuan sama dengan jabatan saat ini.'; end if;
 if exists(select 1 from public.assessment_roster r join public.assessment_periods pp on pp.id=r.period_id and pp.company_id=r.company_id join public.employee_assignments a on a.id=r.assignment_id and a.company_id=r.company_id where a.employment_id=e.id and (p_company<>p_destination or a.is_primary) and pp.month_start>date_trunc('month',p_effective)::date) then raise exception 'Ada roster periode berikutnya. Tinjau dahulu sebelum mutasi.'; end if;
 select id into cp from public.company_positions where company_id=p_destination and position_id=p_position and enabled;
 if cp is null then
  if not private.is_owner() then raise exception 'Jabatan belum diaktifkan di perusahaan tujuan.'; end if;
  cp:=public.enable_company_position(p_destination,p_position);
 end if;
 if p_company<>p_destination then
  if nullif(trim(p_code),'') is null or length(p_code)>64 then raise exception 'Masukkan kode karyawan baru di perusahaan tujuan.'; end if;
  if exists(select 1 from public.employments where company_id=p_destination and person_id=e.person_id and lifecycle='active') then raise exception 'Karyawan sudah memiliki hubungan kerja aktif di perusahaan tujuan.'; end if;
  if exists(select 1 from public.attendance_id_mappings where employment_id=e.id and (valid_to is null or valid_to>p_effective) and valid_from>=p_effective) then raise exception 'Ada mapping fingerprint mulai pada/setelah tanggal mutasi. Tinjau mapping lebih dahulu.'; end if;
  update public.employee_assignments set valid_to=p_effective where employment_id=e.id and active and valid_from<p_effective and (valid_to is null or valid_to>p_effective);
  update public.attendance_id_mappings set valid_to=p_effective where employment_id=e.id and valid_from<p_effective and (valid_to is null or valid_to>p_effective);
  update public.employments set lifecycle='ended',ended_on=p_effective-1 where id=e.id;
  insert into public.employments(company_id,person_id,employee_code,full_name,joined_on,employment_type,assessment_eligible,notes,work_email,work_phone,created_by) values(p_destination,e.person_id,upper(trim(p_code)),e.full_name,p_effective,e.employment_type,e.assessment_eligible,e.notes,e.work_email,e.work_phone,auth.uid()) returning id into dest;
 else
  dest:=e.id;
  update public.employee_assignments set valid_to=p_effective where id=olda.id;
  -- Bump employment version to serialize simultaneous mutations/profile changes.
  update public.employments set full_name=full_name where id=e.id;
 end if;
 insert into public.employee_assignments(company_id,employment_id,company_position_id,valid_from,assignment_note,created_by) values(p_destination,dest,cp,p_effective,trim(p_reason),auth.uid()) returning id into newa;
 insert into public.employee_mutations(company_id,destination_company_id,source_employment_id,destination_employment_id,old_assignment_id,new_assignment_id,effective_on,reason,created_by) values(p_company,p_destination,e.id,dest,olda.id,newa,p_effective,trim(p_reason),auth.uid());
 return dest;
end $$;
revoke all on function public.hr_move_employee(uuid,uuid,int,uuid,uuid,text,date,text) from public,anon,authenticated;
grant execute on function public.hr_move_employee(uuid,uuid,int,uuid,uuid,text,date,text) to authenticated;

create table public.overtime_rates (
 id uuid primary key default gen_random_uuid(),company_id uuid not null references public.companies(id),name text not null check(length(trim(name)) between 1 and 100),
 unit text not null check(unit in ('hour','piece','task')),rate_value numeric(16,2) not null check(rate_value>=0 and rate_value<=1000000000),active boolean not null default true,
 created_by uuid references public.app_users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),lock_version int not null default 1,unique(company_id,id)
);
create unique index overtime_rates_name_ci on public.overtime_rates(company_id,lower(name));
create table public.overtime_entries (
 id uuid primary key default gen_random_uuid(),company_id uuid not null,employment_id uuid not null,rate_id uuid,work_date date not null,
 description text not null check(length(trim(description)) between 1 and 200),unit text not null check(unit in ('hour','piece','task')),
 quantity numeric(15,4) not null check(quantity>0 and quantity<=1000000 and (unit='hour' or quantity=trunc(quantity))),
 rate_value numeric(16,2) not null check(rate_value>=0 and rate_value<=1000000000),
 amount numeric(24,2) generated always as (round(quantity*rate_value,2)) stored,
 status text not null default 'draft' check(status in ('draft','verified','canceled')),notes text check(length(notes)<=2000),
 created_by uuid references public.app_users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),lock_version int not null default 1,
 foreign key(company_id,employment_id) references public.employments(company_id,id),foreign key(company_id,rate_id) references public.overtime_rates(company_id,id)
);
create index overtime_entries_period on public.overtime_entries(company_id,work_date,employment_id);
alter table public.overtime_rates enable row level security;
alter table public.overtime_entries enable row level security;
revoke all on public.overtime_rates,public.overtime_entries from public,anon,authenticated;
grant select on public.overtime_rates,public.overtime_entries to authenticated;
create policy rate_read on public.overtime_rates for select to authenticated using(private.can_read_company(company_id));
create policy entry_read on public.overtime_entries for select to authenticated using(private.can_read_company(company_id));
create trigger bump_version before update on public.overtime_rates for each row execute function private.bump_version();
create trigger bump_version before update on public.overtime_entries for each row execute function private.bump_version();
create trigger audit_change after insert or update on public.overtime_rates for each row execute function private.log_core_change();
create trigger audit_change after insert or update on public.overtime_entries for each row execute function private.log_core_change();

create function public.hr_save_overtime_rate(p_company uuid,p_id uuid,p_expected int,p_name text,p_unit text,p_rate numeric,p_active boolean) returns uuid language plpgsql security definer set search_path='' as $$
declare r uuid;
begin
 if not private.can_read_company(p_company) then raise exception 'Akses ditolak' using errcode='42501'; end if;
 if p_rate is null or p_rate<0 or p_rate>1000000000 or p_rate<>round(p_rate,2) or p_active is null or nullif(trim(p_name),'') is null or p_unit not in ('hour','piece','task') then raise exception 'Tarif tidak valid.'; end if;
 if p_id is null then
  insert into public.overtime_rates(company_id,name,unit,rate_value,active,created_by) values(p_company,trim(p_name),p_unit,p_rate,p_active,auth.uid()) returning id into r;
 else
  update public.overtime_rates set name=trim(p_name),unit=p_unit,rate_value=p_rate,active=p_active where company_id=p_company and id=p_id and lock_version=p_expected returning id into r;
  if r is null then raise exception 'Tarif berubah. Muat ulang.'; end if;
 end if;
 return r;
end $$;
revoke all on function public.hr_save_overtime_rate(uuid,uuid,int,text,text,numeric,boolean) from public,anon,authenticated;
grant execute on function public.hr_save_overtime_rate(uuid,uuid,int,text,text,numeric,boolean) to authenticated;

create function public.hr_save_overtime_entry(p_company uuid,p_id uuid,p_expected int,p_employee uuid,p_rate_id uuid,p_date date,p_description text,p_unit text,p_quantity numeric,p_rate numeric,p_status text,p_notes text) returns uuid language plpgsql security definer set search_path='' as $$
declare r uuid; e public.employments%rowtype; olde public.overtime_entries%rowtype;
begin
 if not private.can_read_company(p_company) then raise exception 'Akses ditolak' using errcode='42501'; end if;
 select * into e from public.employments where id=p_employee and company_id=p_company for update;
 if not found then raise exception 'Karyawan tidak ditemukan di perusahaan.'; end if;
 if p_id is not null then
  select * into olde from public.overtime_entries where id=p_id and company_id=p_company and lock_version=p_expected for update;
  if not found then raise exception 'Rekap berubah. Muat ulang.'; end if;
 end if;
 if p_date is null or p_date>(now() at time zone 'Asia/Jakarta')::date or p_date<e.joined_on or (e.ended_on is not null and p_date>e.ended_on) or e.lifecycle='archived' then
  -- Historical records may be canceled after a later HR mutation without changing their original work date.
  if not (p_id is not null and p_status='canceled' and p_date=olde.work_date and p_employee=olde.employment_id) then raise exception 'Tanggal lembur di luar masa kerja.'; end if;
 end if;
 if p_unit not in ('hour','piece','task') or p_quantity is null or p_quantity<=0 or p_quantity>1000000 or p_quantity<>round(p_quantity,4) or (p_unit<>'hour' and p_quantity<>trunc(p_quantity)) or p_rate is null or p_rate<0 or p_rate>1000000000 or p_rate<>round(p_rate,2) or p_status not in ('draft','verified','canceled') or nullif(trim(p_description),'') is null then raise exception 'Data lembur tidak valid.'; end if;
 if p_rate_id is not null and not exists(select 1 from public.overtime_rates where company_id=p_company and id=p_rate_id and unit=p_unit and active) and not (p_id is not null and p_rate_id is not distinct from olde.rate_id and p_unit=olde.unit) then raise exception 'Tarif preset tidak sesuai.'; end if;
 if p_id is null then
  insert into public.overtime_entries(company_id,employment_id,rate_id,work_date,description,unit,quantity,rate_value,status,notes,created_by) values(p_company,p_employee,p_rate_id,p_date,trim(p_description),p_unit,p_quantity,p_rate,p_status,nullif(trim(p_notes),''),auth.uid()) returning id into r;
 else
  update public.overtime_entries set employment_id=p_employee,rate_id=p_rate_id,work_date=p_date,description=trim(p_description),unit=p_unit,quantity=p_quantity,rate_value=p_rate,status=p_status,notes=nullif(trim(p_notes),'') where id=olde.id returning id into r;
 end if;
 return r;
end $$;
revoke all on function public.hr_save_overtime_entry(uuid,uuid,int,uuid,uuid,date,text,text,numeric,numeric,text,text) from public,anon,authenticated;
grant execute on function public.hr_save_overtime_entry(uuid,uuid,int,uuid,uuid,date,text,text,numeric,numeric,text,text) to authenticated;
notify pgrst,'reload schema';
commit;
