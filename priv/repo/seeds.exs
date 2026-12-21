# Seed HRIS. Jalankan: mix run priv/repo/seeds.exs
#
# Hanya berisi data referensi yang sudah diputuskan (BRD/SRS v0.3):
# 3 shift produksi terkonfirmasi + template appraisal bawaan (Sprint 15). Idempoten — aman dijalankan berulang.
# Tidak ada data karyawan demo, dan tidak ada entri non-shift karena
# jamnya masih TBD (OI-02); HR membuatnya sendiri begitu jam diketahui.

Hris.Scheduling.seed_production_shifts!()
Hris.Appraisal.seed_default_template!()
