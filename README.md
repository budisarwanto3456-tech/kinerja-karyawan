# HR Performance Hub
Prototype v0.1 — penilaian karyawan bulanan multi-company. User interface responsif telah disetujui untuk tahap berikutnya.

## Jalankan
Buka index.html di browser (atau gunakan server statis, misalnya `python -m http.server 8000` dari root direktori).

## Status
- HTML, CSS, JavaScript vanilla; snapshot prototype yang sudah diuji desktop.
- Seluruh nama, skor, KPI, bobot, dan absensi contoh adalah data simulasi. Jangan masukkan data karyawan sungguhan.
- Data demo disimpan ke localStorage perangkat, belum ada login aplikasi atau sinkronisasi Supabase.
- Tahap berikut: React + TypeScript dan Supabase sesuai PRD, migration, Auth, RLS dan validasi KPI disetujui HRD. Pertahankan pola UI yang disetujui.
- Jangan memasukkan secrets, service-role key, file fingerprint, data HR asli atau dokumen internal ke repository yang bersifat publik.
