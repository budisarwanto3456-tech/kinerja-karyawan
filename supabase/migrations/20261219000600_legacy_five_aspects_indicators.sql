-- HRPH 0006: samakan indikator legacy ke contoh HRD (screenshot 2026-12-19).
-- Bobot 5 aspek sudah benar di versi 2: Kedisiplinan 30, Kinerja 40,
-- Kualitas Kerja 15, Sikap & Kerja Sama 10, Inisiatif 5.
-- Script ini membuat versi 3 dari versi 2 untuk 20 template:
--   * indikator Kinerja/KPI per departemen/jabatan DIPERTAHANKAN apa adanya
--     (setiap bagian memang berbeda),
--   * nama indikator Kualitas Kerja & Inisiatif disamakan ke contoh HRD,
--   * nama aspek "Kualitas" menjadi "Kualitas Kerja",
--   * active=true dan weight=1 dipastikan terisi (bobot indikator sama rata).
-- Versi 2 tidak diubah, jadi riwayat penilaian lama tetap aman.
begin;

do $$
begin
  if exists (select 1 from public.kpi_template_versions
             where version_no >= 3 and legacy_config is not null) then
    raise exception 'Versi 3 legacy sudah ada, script dibatalkan';
  end if;
  if (select count(*) from public.kpi_template_versions
      where version_no = 2 and status = 'published' and legacy_config is not null) <> 20 then
    raise exception 'Versi 2 legacy tidak berjumlah 20, script dibatalkan';
  end if;
end $$;

create temp table hrph_v3_map (old_id uuid primary key, new_id uuid not null) on commit drop;

with src as (
  select * from public.kpi_template_versions
  where version_no = 2 and status = 'published' and legacy_config is not null
), ins as (
  insert into public.kpi_template_versions
    (template_id, version_no, effective_from, status, source_note, approved_by, legacy_config)
  select template_id, 3, effective_from, 'published',
         'Legacy 5 aspek 30/40/15/10/5, indikator sesuai contoh HRD 2026-12-19',
         approved_by, legacy_config
  from src
  returning id, template_id
)
insert into hrph_v3_map (old_id, new_id)
select src.id, ins.id from src join ins using (template_id);

-- Perbarui legacy_config versi 3 (aspek & indikator), KPI per bagian tidak disentuh.
update public.kpi_template_versions v
set legacy_config = jsonb_set(
  v.legacy_config,
  '{aspects}',
  (
    select jsonb_agg(
      jsonb_set(
        case when a ->> 'id' = 'quality'
             then jsonb_set(a, '{name}', '"Kualitas Kerja"'::jsonb)
             else a end,
        '{indicators}',
        (
          select jsonb_agg(
            jsonb_set(
              jsonb_set(i, '{active}', 'true'::jsonb),
              '{weight}',
              coalesce(nullif(i -> 'weight', 'null'::jsonb), '1'::jsonb)
            ) || case
                   when a ->> 'id' = 'quality' then jsonb_build_object('name',
                     (array['Ketelitian','Kesesuaian standar','Minim kesalahan',
                            'Kerapian hasil','Akurasi dokumentasi'])[ord])
                   when a ->> 'id' = 'initiative' then jsonb_build_object('name',
                     (array['Usulan perbaikan','Kontribusi ide','Pemecahan masalah',
                            'Efisiensi proses','Pengembangan kemampuan'])[ord])
                   else '{}'::jsonb
                 end
            order by ord)
          from jsonb_array_elements(a -> 'indicators') with ordinality as t(i, ord)
        )
      )
      order by aord)
    from jsonb_array_elements(v.legacy_config -> 'aspects') with ordinality as s(a, aord)
  )
)
where v.id in (select new_id from hrph_v3_map);

-- Salin baris indikator versi 2 ke versi 3, label Kualitas/Inisiatif disamakan.
insert into public.kpi_indicators
  (version_id, indicator_code, label, category, method, weight_bp, display_order, default_target)
select m.new_id, k.indicator_code,
  case k.indicator_code
    when 'quality_0' then 'Ketelitian'
    when 'quality_1' then 'Kesesuaian standar'
    when 'quality_2' then 'Minim kesalahan'
    when 'quality_3' then 'Kerapian hasil'
    when 'quality_4' then 'Akurasi dokumentasi'
    when 'initiative_0' then 'Usulan perbaikan'
    when 'initiative_1' then 'Kontribusi ide'
    when 'initiative_2' then 'Pemecahan masalah'
    when 'initiative_3' then 'Efisiensi proses'
    when 'initiative_4' then 'Pengembangan kemampuan'
    else k.label
  end,
  k.category, k.method, k.weight_bp, k.display_order, k.default_target
from public.kpi_indicators k
join hrph_v3_map m on m.old_id = k.version_id;

commit;

-- Verifikasi (read-only)
select version_no, effective_from, count(*) as versions,
       count(*) filter (where legacy_config is not null) as legacy_versions
from public.kpi_template_versions
where status = 'published'
group by version_no, effective_from
order by version_no;
