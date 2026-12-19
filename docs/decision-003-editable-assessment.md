# Decision 003 — Manual KPI and editable monthly assessments

Date: 2026-12-19.

The HRD owner approved the existing prototype manual scoring configuration and requested that assessment results remain editable without a separate lock/finalization approval.

- General baseline: Pencapaian tugas 30%, Kualitas hasil kerja 25%, Kepatuhan prosedur 20%, Ketepatan waktu 15%, Kolaborasi tim 10%.
- Input: manual scores 0–100, weighted sum, rounded to two decimal places. Total weight must equal 100%.
- Seed: general template version for each active catalog position, effective December 2026. Company-specific templates may be saved separately and override the general version by effective month.
- Job-specific numeric targets and grade thresholds are not defined; grade columns remain empty. JD drafts are not interpreted as additional scored indicators.
- Status draft/completed tracks completeness, not edit permissions. An authorized HRD may amend completed results directly; each change retains the previous result and detail snapshot in the private assessment revision table. Saved assessment template versions remain pinned to avoid silent historical reinterpretation.
- Optimistic version checks prevent conflicting writes across devices, not ordinary edits. The database validates input completeness/range and access before writes.
- This supersedes the prior PRD lock/finalization workflow. Prototype source is adjusted, but its local demo data is not production data and it is not yet connected to Supabase.
- Supabase SQL Editor migrations were applied manually; native GitHub deployment integration has not been enabled. Do not re-run the initial migrations on the already configured database.
