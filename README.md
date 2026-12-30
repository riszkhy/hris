# HRIS

Aplikasi HRIS untuk perusahaan manufaktur (~100 karyawan): data karyawan,
shift, absensi (check-in GPS + selfie), lembur, cuti & izin, payroll + slip
gaji. Menggantikan proses HR yang masih berjalan di Excel.

Status saat ini: **Sprint 7 selesai + persiapan Sprint 8 selesai**
(15 Des 2026) — MVP Prioritas 1 + payroll Prioritas 2, plus alat
impor karyawan CSV dan persiapan deploy (belum deploy, data riil
belum masuk). Yang sudah ada:
Phoenix LiveView + Tailwind, PostgreSQL + Ecto, Oban, autentikasi
`phx_gen_auth` (email + password, LiveView) dengan field `role`
(`hr` / `atasan` / `karyawan`, default `karyawan`), **FR-01 data
karyawan & peran** (context `Hris.Employees`, UI HR `/hr/karyawan`,
`/hr/departemen`, `/hr/jabatan`, `/hr/peran`), dan **FR-02 shift &
jadwal** (context `Hris.Scheduling`, UI HR `/hr/shift` dan `/hr/jadwal`,
sisi karyawan `/shift-saya`), dan **FR-03 check-in GPS + selfie &
FR-04 koreksi absensi** (context `Hris.Attendance`, sisi karyawan
`/absensi-saya`, rekap HR `/hr/absensi`), dan **FR-05 lembur &
pemantauan 21 hari Harian** (context `Hris.Overtime`, `/lembur-saya`,
antrean atasan `/atasan/lembur`, antrean HR `/hr/lembur`, panel
`/hr/harian-21`), **FR-06 cuti & izin** (context `Hris.Leave`,
`/cuti-saya`, antrean atasan `/atasan/cuti`, antrean HR `/hr/cuti`),
**FR-08 sisi karyawan & PWA** (Beranda/Profil/Absensi/Shift/
Cuti/Slip Gaji Saya, manifest + service worker), dan **FR-07
payroll & slip gaji** (context `Hris.Payroll`, HR `/hr/penggajian`,
konfigurasi gaji `/hr/penggajian/konfigurasi-gaji`, slip karyawan
`/slip-gaji-saya`), dan **impor karyawan CSV** (context
`Hris.Employees.Import`, HR `/hr/impor-karyawan`). Area HR hanya peran `hr`, ditegakkan
server-side via `on_mount :require_hr`.
Seed hanya 3 shift produksi terkonfirmasi (idempoten, tanpa data karyawan
demo). Rencana sprint: `../files/rencana-sprint-hris-2026-12-14.md`;
spesifikasi Sprint 2:
`../files/spesifikasi-sprint-2-shift-jadwal-hris-2026-12-14.md`;
spesifikasi Sprint 4:
`../files/spesifikasi-sprint-4-lembur-21hari-hris-2026-12-14.md`
(disetujui 15 Des 2026).

## Dokumen acuan

- BRD HRIS v0.3 (disetujui 14 Des 2026):
  `../files/brd-hris-v0.1-draft-2026-11-30.md`
- SRS HRIS v0.3 (disetujui 14 Des 2026) — kebutuhan FR-01..FR-08 di §5,
  tech stack FINAL di §9:
  `../files/srs-hris-v0.1-draft-2026-12-01.md`
- Catatan aturan bisnis: `../files/aturan-bisnis-hris-2026-11-28.md`

## Tech stack (FINAL, SRS §9)

| Lapisan | Keputusan |
|---|---|
| Web app | Phoenix LiveView + Tailwind CSS, Elixir |
| Database | PostgreSQL + Ecto |
| Job latar | Oban (antrean `default`; rollover saldo cuti 1 Jan + kedaluwarsa carryover 1 Jul + pengingat cut-off payroll tanggal 21 via plugin Cron zona Asia/Jakarta) |
| Check-in HP | Mobile web / PWA (Geolocation API + kamera HP; manifest + service worker Sprint 6) |
| Hosting | Fly.io (belum deploy; VPS alternatif) |
| Autentikasi | `phx_gen_auth` email + password; peran HR / Atasan / Karyawan (`users.role`) |
| Foto & berkas | Object storage S3-compatible (provider TBD OI-13; adapter S3 SigV4 siap, lokal hanya dev/test) |

Versi saat scaffold: Elixir 1.17.3, Erlang/OTP 25, Phoenix 1.8.18,
Phoenix LiveView 1.2.x, Ecto 3.15, Oban 2.24, PostgreSQL 16 (lokal).

Catatan peran: `role` tidak pernah di-cast dari form registrasi, jadi akun
baru tidak bisa mengangkat dirinya jadi `hr`. Penetapan peran adalah aksi
HR di `/hr/peran` (`Hris.Accounts.update_user_role/3`); HR tidak dapat
mengubah perannya sendiri.

Akun HR pertama: daftar lewat `/users/register`, lalu naikkan perannya
sekali lewat console (tidak ada kredensial bawaan/seed):

```bash
mix run -e 'user = Hris.Accounts.get_user_by_email("email-anda@contoh.id"); {:ok, _} = Hris.Repo.update(Hris.Accounts.User.role_changeset(user, %{"role" => "hr"}))'
```

## Rute shift & jadwal (FR-02)

| Rute | Isi |
|---|---|
| `/hr/shift` | Daftar shift (jam, istirahat, kerja efektif), tambah/edit, nonaktifkan (HR saja) |
| `/hr/jadwal` | Penugasan berjalan & mendatang, riwayat, peringatan "Belum ada shift", cari/filter departemen & shift (HR saja) |
| `/shift-saya` | Karyawan login melihat shift aktif/berikutnya dan riwayatnya sendiri |

Aturan jadwal: 3 shift produksi Pagi 07.00–15.00, Sore 15.00–23.00,
Malam 23.00–07.00 (menyeberang tengah malam), istirahat 1 jam, kerja
efektif 7 jam/shift — di-seed idempoten lewat `priv/repo/seeds.exs`
(`Hris.Scheduling.seed_production_shifts!/0`). Penugasan manual per
periode tanggal (`effective_from`–`effective_until`, kosong = sampai
diganti), tanpa rotasi otomatis. Periode tumpang tindih untuk karyawan
yang sama ditolak di changeset dan exclusion constraint PostgreSQL
`shift_assignments_no_overlap` (butuh extension `btree_gist`, dibuat
migrasi). Mengganti shift menutup penugasan lama sehari sebelum tanggal
mulai baru (`Hris.Scheduling.change_employee_shift/1`), riwayat tetap
ada. Shift terpakai tidak dihapus, hanya dinonaktifkan. Shift
`non_shift` boleh belum punya jam sampai OI-02 diputuskan dan tampil
"Jam TBD (OI-02)"; pola rotasi (OI-03) dan hari kerja/atribusi tanggal
shift malam (OI-04) tetap TBD.

## Rute HR (FR-01, hanya peran `hr`)

| Rute | Isi |
|---|---|
| `/hr/karyawan` | Daftar karyawan, pencarian nama/kode, filter status & departemen |
| `/hr/karyawan/baru`, `/hr/karyawan/:id`, `/hr/karyawan/:id/edit` | Tambah, detail, edit karyawan |
| `/hr/departemen`, `/hr/jabatan` | CRUD departemen dan jabatan |
| `/hr/peran` | Penetapan peran akun login oleh HR |

Validasi karyawan: status `tetap`/`kontrak`/`harian`; `probation_until`
hanya untuk calon Tetap/PKWTT; `contract_until` hanya untuk Kontrak;
atasan langsung tidak boleh diri sendiri; kode karyawan unik; satu akun
login hanya untuk satu karyawan. Ditegakkan di changeset dan check
constraint database.

## Rute absensi (FR-03/FR-04)

| Rute | Isi |
|---|---|
| `/absensi-saya` | Karyawan: status hari ini, Check-in Sekarang (GPS + selfie), Check-out Sekarang, riwayat sendiri, ajukan koreksi |
| `/hr/absensi` | HR: rekap per tanggal/karyawan (cari/filter departemen/status), lihat selfie, antrean koreksi setujui/tolak (HR saja) |
| `/absensi/selfie/:id` | Selfie check-in, hanya HR dan karyawan pemilik (controller terautentikasi, bukan static publik) |

Aturan absensi: check-in wajib GPS + selfie (jpg/png/webp, maks 5 MB,
divalidasi server); toleransi telat 10 menit dari jam mulai shift
(07.10 tepat waktu, 07.11 terlambat); check-out cukup tap tanpa
selfie dan tidak membuat lembur otomatis; satu check-in per karyawan
per tanggal atribusi shift; lupa check-in tidak otomatis alpha —
koreksi diajukan karyawan (tanggal, jam benar waktu Jakarta, alasan),
HR menyetujui (absensi dibuat/diubah, status telat dihitung ulang,
audit `corrected_by/at` + snapshot nilai lama) atau menolak dengan
alasan wajib.

Keputusan desain Sprint 3 (konfigurasi/TBD, bukan keputusan bisnis):

- **Zona waktu Asia/Jakarta** untuk tanggal absensi & hitungan telat;
  timestamp disimpan UTC. Jakarta tetap UTC+7 tanpa DST, konversi
  offset tetap terpusat di `Hris.Attendance`.
- **Atribusi tanggal shift malam (OI-04 TBD):** `attendance_date` =
  tanggal mulai shift. Check-in Malam 23.00 tgl 14 tercatat tgl 14;
  check-in/check-out lewat tengah malam tetap milik absensi tgl 14.
  Terpusat di `attendance_date_for/2` + `resolve_shift/2`, bisa
  diubah tanpa migrasi ulang bila keputusan final berbeda.
- **Koordinat/radius pabrik (OI-11 TBD):** dari env `FACTORY_LAT`,
  `FACTORY_LNG`, `FACTORY_RADIUS_M` (dibaca `config/runtime.exs`).
  Belum diisi = GPS dicatat status `not_configured`, check-in
  diizinkan, rekap HR menampilkan peringatan. Sudah diisi = jarak
  haversine divalidasi, di luar radius ditolak. Tidak ada koordinat
  karangan di kode/seed.
- **Selfie + surat dokter (OI-13: IDCloudHost IS3, disetujui
  19 Des 2026):** `Hris.Attendance.Storage` behaviour. Produksi:
  bucket privat terpisah (mis. `hris-selfie`, tanpa public-read,
  bukan bucket Singharsa) + Fly secrets pola Singharsa
  `R2_ENDPOINT`, `R2_BUCKET`, `R2_ACCESS_KEY_ID`,
  `R2_SECRET_ACCESS_KEY` (lengkap = adapter S3 otomatis, region
  default `auto`, endpoint bare-host dinormalisasi `https://`;
  nama lama `S3_*`/`SELFIE_STORAGE_ADAPTER=s3` tetap didukung
  sebagai override, opsional `S3_ADDRESSING_STYLE=path|virtual`
  default `path`) — adapter S3
  SigV4 via Req, tanpa dependensi AWS. Dipilih tapi belum
  dikonfigurasi = error jelas, tidak fallback ke disk lokal.
  Adapter lokal (`priv/uploads/selfies`, gitignored) hanya dev/test;
  **pagar pengaman:** produksi yang belum S3 terkonfigurasi
  menampilkan banner di Absensi HR + catatan di Absensi Saya dan log
  peringatan saat boot (file bisa hilang saat deploy), check-in tidak
  diblokir. Adapter belum diuji ke IS3 nyata — setelah secret
  terpasang wajib uji upload/baca/hapus + URL langsung objek 403
  sebelum diklaim jalan (langkahnya di `docs/deploy.md`).
- **Antrean offline tidak dibangun:** jawaban cek sinyal pabrik masih
  menunggu (UAT-11 bersyarat, OI-12).

## Rute lembur & pemantauan 21 hari (FR-05, FR-01e)

| Rute | Isi |
|---|---|
| `/lembur-saya` | Karyawan: ajukan lembur (tanggal/jam rencana WIB, alasan, mode tarif, jenis hari), lihat status + alasan penolakan sendiri |
| `/atasan/lembur` | Antrean tahap 1: hanya bawahan langsung user login (relasi atasan snapshot, ditegakkan server-side), setujui/tolak beralasan |
| `/hr/lembur` | Antrean tahap 2 HR + riwayat filter status/bulan/departemen + total disetujui per karyawan per bulan (HR saja) |
| `/hr/harian-21` | Panel hari hadir Harian bulan ini + 2 bulan sebelumnya dengan badge ambang (HR saja) |

Aturan lembur: hanya dari pengajuan sebelum dilaksanakan, approval
dua tahap `menunggu_atasan → menunggu_hr → disetujui | ditolak`;
penolakan di tahap mana pun mengakhiri pengajuan dengan alasan wajib
dan tidak sampai ke tahap berikutnya. Karyawan tanpa atasan langsung
langsung masuk antrean HR dengan penanda "Tanpa atasan". Atasan
di-snapshot saat pengajuan. Tidak bisa menyetujui/menolak pengajuan
sendiri di tahap mana pun (pengajuan HR sendiri butuh HR lain).
Pengajuan tumpang tindih waktu ditolak di context dan exclusion
constraint database (kecuali yang sudah ditolak). Durasi dihitung
dari datetime rencana, aman menyeberang tengah malam. Karyawan
Harian dipaksa mode `flat`. Check-out lewat jam shift tidak membuat
lembur; hanya lembur `disetujui` yang terhitung total bulan itu.

Keputusan desain Sprint 4 (konfigurasi/TBD, bukan keputusan bisnis):

- **Angka tarif/batas masih TBD (OI-05/OI-06/OI-09):** Sprint 4
  menyimpan jam + mode tarif + jenis hari, bukan rupiah; perhitungan
  uang di Sprint 7 membaca konfigurasi `config :hris, :overtime`
  (`rate_per_hour`, `flat_rate`, `daily_flat_per_hour`,
  `holiday_multiplier`, semuanya kosong). Jenis hari `libur` dipilih
  pengaju dan diverifikasi HR (kalender libur menunggu OI-04).
- **Batas akumulasi per bulan (OI-05):** env
  `OVERTIME_MONTHLY_CAP_MINUTES`. Kosong = belum dikonfigurasi,
  tidak ada yang ditegakkan dan UI menampilkannya eksplisit. Terisi
  = peringatan saat pengajuan yang membuat total bulan itu
  (disetujui + menunggu, bulan dari tanggal mulai lembur WIB)
  melewati batas, dan approval HR yang melewati batas ditolak keras.
- **Panel 21 hari:** dihitung langsung dari `attendances` (hari
  hadir = `attendance_date` berbeda per bulan kalender; koreksi
  disetujui ikut terhitung). Ambang ≥17 hari "mendekati batas",
  ≥21 "melewati batas bulan ini", ≥21 bulan ini + bulan sebelumnya
  "risiko konversi PKWTT" (PP 35/2021 Pasal 10). Batasan: status
  karyawan tidak punya riwayat perubahan, jadi hitungan memakai
  status Harian saat ini.

## Rute cuti & izin (FR-06) + cuti khusus (FR-21 Sprint 23)

| Rute | Isi |
|---|---|
| `/cuti-saya` | Karyawan: saldo, ajukan cuti tahunan/sakit/izin mendadak + cuti khusus, bukti menyusul, perpanjangan melahirkan/keguguran, pembatalan |
| `/atasan/cuti` | Antrean tahap 1 bawahan langsung; izin mendadak + berduka/pendampingan final di sini; tanpa alasan/bukti (privasi) |
| `/hr/cuti` | Antrean tahap 2 HR + riwayat + panel bukti menyusul + catat atas nama + konfigurasi cuti khusus (HR saja) |
| `/cuti/surat-dokter/:id` | Lampiran surat dokter, hanya HR dan karyawan pemilik (controller terautentikasi) |

Aturan cuti: jatah tahunan 12 hari/tahun; sisa dibawa ke tahun depan
maks 12 hari dan hangus lewat 6 bulan (dipakai sebelum akhir Juni,
`carryover_expires_on` 30 Juni); cuti biasa approval atasan → HR;
izin mendadak cukup atasan; cuti sakit wajib lampiran surat dokter
(jpg/png/webp/PDF, maks 5 MB, storage yang sama dengan selfie);
selama probation (hanya calon Tetap/PKWTT) pengajuan diblokir;
penolakan di tahap mana pun mengakhiri pengajuan dengan alasan;
tidak bisa menyetujui pengajuan sendiri; atasan di-snapshot saat
pengajuan; karyawan tanpa atasan langsung masuk antrean HR dengan
penanda (termasuk izin mendadak, diputuskan HR). Pengajuan tanggal
tumpang tindih ditolak di context dan exclusion constraint database
(kecuali yang sudah ditolak).

Model saldo (`leave_balances`, satu baris per karyawan per tahun):
`entitlement_days` 12, `carryover_days` maks 12 +
`carryover_expires_on`, pemakaian dipisah `carryover_used_days` dan
`used_days`. Carryover tahun berikutnya dihitung dari sisa jatah
tahun berjalan saja (bawaan yang hangus tidak dibawa lagi). Hanya
cuti tahunan yang memotong saldo, saat approval final dalam satu
transaksi dengan kunci baris saldo (bawaan dipakai lebih dulu untuk
hari sampai tanggal hangus, sisanya jatah tahun berjalan; rincian
dicatat di pengajuan). Saldo diperiksa saat pengajuan dan diperiksa
ulang saat approval final. Tidak ada alur pembatalan (SRS tidak
mewajibkan), jadi tidak ada pengembalian saldo. Job Oban
`Hris.Leave.Workers.Carryover`: rollover 1 Jan membuat baris saldo
tahun baru, kedaluwarsa 1 Jul melaporkan bawaan yang hangus
(kedaluwarsa ditegakkan dari tanggal di hitungan saldo).

Keputusan desain Sprint 5 (konfigurasi/TBD, bukan keputusan bisnis):

- **Durasi hari kalender:** hari kerja masih TBD (OI-04), hitungan
  terpusat di `Hris.Leave.leave_days/2` dan dilabeli di UI; saldo
  yang dipotong adalah saldo tahun tanggal mulai cuti.
- **Hak cuti tahunan Harian TBD (OI-09):** cuti tahunan/sakit/izin
  mendadak Harian diblokir dan tidak dibuatkan baris saldo, tetapi
  cuti khusus FR-21 tetap bisa diajukan Harian dan probation.

Cuti khusus FR-21 (Sprint 23): 10 jenis (melahirkan 90 hari default
UU 13/2003 Pasal 82, keguguran 45 hari, pendampingan persalinan/
keguguran 2 hari, menikah 3 hari, menikahkan/mengkhitankan/
membaptiskan anak 2 hari, berduka keluarga inti 2 hari, berduka
serumah 1 hari — Pasal 93 ayat (4)), konfigurasi per jenis di
`leave_type_configs` (seed idempoten, ubah beralasan + riwayat,
snapshot di pengajuan), tidak memotong saldo tahunan, durasi
melebihi konfigurasi ditolak kecuali perpanjangan melahirkan/
keguguran ber-surat dokter (tahap upah perpanjangan 100/100/75/75)
dan tambahan pendampingan persalinan s.d. +3 hari kesepakatan.
Perpanjangan/tahap upah UU 4/2024 (UU KIA) ditandai
**[konfirmasi HR/ahli]** di UI, bukan fakta kebijakan perusahaan.
Bukti wajib di depan untuk melahirkan/keguguran/perpanjangan, jenis
lain boleh menyusul (panel HR + pengingat >14 hari). Berduka/
pendampingan boleh diajukan sesudah kejadian maks 7 hari dan cukup
atasan (konfigurasi jalur). Alasan/bukti hanya karyawan + HR;
notifikasi kategori `cuti_khusus`, email tanpa jenis
keguguran/berduka. Penanda netral "Cuti khusus" di absensi/laporan,
peringatan slip periode cuti khusus (OI-74), peringatan keras
offboarding melahirkan/keguguran (lanjut wajib alasan). Tanpa
permission baru (tetap 43).
- **Syarat cuti selain probation TBD (OI-10):** tidak ada pro-rata
  yang dikarang; jatah 12 hari penuh setelah probation.

## Sisi karyawan & PWA (FR-08)

Enam menu karyawan (navigasi bawah di HP, header di desktop):
Beranda Saya, Profil Saya, Absensi Saya, Shift Saya, Cuti Saya,
Slip Gaji Saya. Lembur Saya tetap menu tambahan di header desktop.
Semua menu hanya menampilkan data karyawan yang login (lewat
`employees.user_id`, ditegakkan server-side; UAT-09). Akun yang
belum terhubung ke data karyawan melihat pesan jelas, bukan data
orang lain. `/` mengarahkan ke Beranda Saya bila sudah login, ke
halaman log in bila belum.

| Rute | Isi |
|---|---|
| `/beranda-saya` | Shift hari ini, status check-in + aksi cepat, saldo cuti, pengajuan lembur/cuti menunggu, kartu pasang PWA |
| `/profil-saya` | Data diri hanya baca (nama, kode, departemen, jabatan, status, tanggal masuk, atasan, probation/kontrak); tanpa field gaji, edit lewat HR |
| `/slip-gaji-saya` | Slip terbit milik karyawan saja + rincian BPJS karyawan vs perusahaan (FR-07) |
| `/manifest.webmanifest`, `/sw.js`, `/offline` | Berkas PWA publik tanpa data user (`HrisWeb.PwaController`, header `no-cache`) |

PWA: manifest nama HRIS, ikon 192/512/maskable + apple-touch-icon
(hijau gelap `#0b3d2e` aksen kuning, mengikuti design prototipe
v0.3), `start_url` `/beranda-saya`, tampilan standalone. Ikon +
`favicon.ico` tidak disimpan sebagai biner di repo; digenerate dari
`priv/scripts/generate_icons.exs` (Elixir stdlib saja) oleh
`mix setup`, alias `mix test`, dan Dockerfile — manual:
`elixir priv/scripts/generate_icons.exs`. Hasil generate di-gitignore,
jadi clone segar harus menjalankan salah satu dari ketiganya dulu
sebelum ikon ada. Pasang di
Android lewat prompt "Pasang HRIS" di Beranda Saya (bila browser
menawarkannya); di iPhone lewat Safari: Bagikan → "Tambah ke Layar
Utama" (instalasi iOS manual).

Strategi cache service worker sengaja sempit demi data pribadi:
precache hanya halaman offline + manifest + ikon; navigasi HTML
terauntentikasi network-first dan **tidak pernah** disimpan ke
cache (gagal jaringan → halaman offline); aset statis
`/assets/` + `/images/` stale-while-revalidate; request lain
langsung ke jaringan. **Check-in offline tidak didukung** — antrean
offline menunggu jawaban cek sinyal pabrik (OI-12, UAT-11
bersyarat), dan halaman offline menyatakannya apa adanya.

Catatan verifikasi: instalasi PWA serta check-in GPS/kamera di HP
Android dan iPhone sungguhan belum bisa diuji dari VM ini — perlu
cek manual di perangkat (termasuk prompt pasang Android dan
"Tambah ke Layar Utama" iOS).


## Payroll & slip gaji (FR-07, Prioritas 2)

| Rute | Isi |
|---|---|
| `/hr/penggajian` | Daftar periode payroll, buat run gajian tanggal 25, status konfigurasi tarif lembur, panel kelengkapan data pajak (HR saja) |
| `/hr/penggajian/konfigurasi-gaji` | Konfigurasi gaji per karyawan oleh HR (HR saja) |
| `/hr/penggajian/:id` | Generate ulang slip draf, daftar konfigurasi belum lengkap, rincian PPh 21 TER/rekonsiliasi, koreksi komponen + override PPh 21 beralasan dengan audit, penanda masa pajak terakhir, ekspor payroll + PPh 21, terbitkan slip (HR saja) |
| `/slip-gaji-saya` | Karyawan: slip terbit miliknya saja + rincian BPJS + rincian PPh 21 |

Aturan payroll: cut-off 21 bulan lalu – 20 bulan ini, gajian dan
slip terbit tanggal 25. Komponen pokok + tunjangan + uang makan +
uang transport (makan/transport per hari hadir dalam cut-off) +
lembur disetujui − BPJS karyawan − PPh 21. Karyawan Harian: upah
per hari hadir + makan/transport per hari hadir + lembur flat.
Hanya lembur `disetujui` yang tanggal mulainya (Jakarta) masuk
cut-off yang terhitung; cuti tidak memotong gaji pokok (tidak ada
aturan potongan yang dikarang), makan/transport otomatis mengikuti
hari hadir. Semua nominal rupiah bulat, pembulatan setengah ke
atas per komponen.

Konfigurasi gaji per karyawan (`employee_salary_configs`, diisi HR):
gaji pokok, tunjangan, tarif makan, tarif transport, upah harian
(Harian) — semua nullable. Kosong berarti belum diisi (bukan nol):
karyawan yang konfigurasi wajibnya belum lengkap tidak dibuatkan
slip dan dilaporkan di halaman run; isi 0 eksplisit bila komponen
memang tidak ada. Tidak ada angka bawaan/demo di kode atau seed.

Tarif lembur dari konfigurasi/env: `OVERTIME_RATE_PER_HOUR`
(per jam), `OVERTIME_FLAT_RATE` (flat per pengajuan),
`OVERTIME_DAILY_FLAT_PER_HOUR` (flat Harian per jam, OI-09),
`OVERTIME_HOLIDAY_MULTIPLIER` (kelipatan libur, OI-06, mis. `2.0`).
Yang belum dikonfigurasi membuat baris lembur terkait dikeluarkan
dari nominal, slip ditandai `incomplete` + peringatan, dan run
tidak bisa diterbitkan — tidak dibayar diam-diam dengan tarif dasar.

BPJS memakai tarif **referensi standar terkonfigurasi**
(`config :hris, :payroll`, satuan basis poin), bukan keputusan
perusahaan: Kesehatan karyawan 1% / perusahaan 4% (batas upah
Rp 12.000.000), JHT 2% / 3,7%, JP 1% / 2% (batas upah
Rp 10.547.400), JKM perusahaan 0,3%, JKK perusahaan 0,24% (kelas
risiko terendah; sesuaikan env `BPJS_JKK_EMPLOYER_BP`). Dasar upah:
pokok + tunjangan (tetap/kontrak) atau total upah harian periode
itu (Harian); lembur/makan/transport tidak masuk dasar. Slip
menampilkan porsi karyawan dan perusahaan terpisah; porsi
perusahaan tidak mengurangi gaji bersih. Harian default hanya
JKK + JKM porsi perusahaan; program lain hanya bila HR menandai
terdaftar (`bpjs_full_enrolled`). BPJS selama probation/kontrak
(OI-08 belum diputuskan) adalah toggle konfigurasi
`BPJS_FOR_PROBATION` / `BPJS_FOR_CONTRACT` (default referensi
`true`); dimatikan = BPJS nol dengan peringatan di slip.

PPh 21 **otomatis TER** sejak Sprint 19 (FR-17, lihat bagian
Sprint 19 di bawah): profil pajak per tahun wajib diisi HR
(kosong = slip incomplete, bukan default TK/0), bruto pajak =
bruto slip + iuran perusahaan JKK/JKM/Kesehatan, masa pajak =
bulan gajian, pegawai tetap Jan–Nov TER bulanan dan
Desember/bulan berhenti rekonsiliasi setahun, tidak tetap
dibayar bulanan TER sepanjang tahun. Koreksi komponen slip draf
tercatat audit per field (lama/baru/pelaku/alasan) dan
bruto/bersih dihitung ulang; koreksi komponen upah tidak
menghitung ulang BPJS (koreksi potongan BPJS karyawan secara
eksplisit bila perlu) tetapi menghitung ulang PPh 21 mesin,
kecuali override manual dipertahankan + peringatan. Mengubah
PPh 21 = override dan wajib alasan. Generate
ulang run draf menghapus slip draf beserta koreksinya. Run terbit
immutable: generate/koreksi/terbit ulang ditolak, slip draf tidak
pernah terlihat karyawan. Job Oban pengingat cut-off berjalan
tanggal 21 pukul 08.00 Asia/Jakarta (awal jendela koreksi 21–25),
mencatat run draf yang menunggu; belum mengirim notifikasi
eksternal.

## Impor karyawan CSV & persiapan deploy (Sprint 8)

| Rute | Isi |
|---|---|
| `/hr/impor-karyawan` | HR: unduh template, unggah CSV, pratinjau dry-run, pilih penanganan duplikat, impor, laporan hasil (HR saja) |
| `/hr/impor-karyawan/template` | Template CSV (header saja, tanpa baris contoh; HR saja, plug `require_hr_user`) |
| `/health` | Health check publik tanpa data untuk Fly.io (200 bila database menjawab, 503 bila tidak) |

Impor hanya menerima CSV (Excel disimpan ulang lewat Save As →
CSV UTF-8; tidak ada library xlsx). Header:
`employee_code,name,department,position,status,hire_date,probation_until,contract_until,supervisor_code,email`
(kolom opsional boleh tidak ada; kolom tak dikenal/header ganda
menolak seluruh file). Alur: unggah → pratinjau dry-run (tidak
menulis database; baris valid/duplikat/error + peringatan per baris)
→ duplikat dilewati (`skip`, data lama tidak diubah) atau diperbarui
(`update`; kolom opsional kosong tidak menghapus data lama) →
laporan dibuat/diperbarui/dilewati/gagal per baris. Status
tetap/kontrak/harian tidak peka huruf besar/kecil; tanggal
`yyyy-mm-dd` atau `dd/mm/yyyy`; departemen/jabatan dibuat otomatis
dari nama; `supervisor_code` diselesaikan pass kedua (atasan boleh
di baris sesudahnya; tidak ditemukan = peringatan, bukan kegagalan);
`email` hanya mengaitkan akun login yang sudah ada dan belum
terhubung (tanpa akun/sudah terhubung = peringatan; impor tidak
membuat akun). Parser CSV tangan menangani field berkuotasi, CRLF,
dan BOM Excel. Semantik lengkap di moduledoc
`Hris.Employees.Import`.

Deploy Fly.io (15 Des 2026): app `hris` (`hris.fly.dev`, region
`sin`) sudah dibuat, secret `SECRET_KEY_BASE` dan `DATABASE_URL`
(PostgreSQL eksternal, bukan Fly Postgres — keputusan Riszkhy)
sudah terpasang. Deploy pertama dari VM Muse gagal di builder
Fly (proxy VM memotong koneksi ke host builder), jadi jalur deploy
adalah GitHub Actions `.github/workflows/fly-deploy.yml`
(workflow_dispatch; butuh secret repo `FLY_API_TOKEN` dari
`fly tokens create deploy -a hris`) atau `fly deploy` dari mesin
Riszkhy. `Dockerfile` multi-stage Elixir release (belum pernah
di-build — VM ini tidak punya Docker; `mix release` MIX_ENV=prod
terverifikasi lokal termasuk boot, `bin/migrate`, dan
`GET /health` 200), `.dockerignore`, `fly.toml` final
(app `hris`, `release_command` migrasi, health check `/health`),
`Hris.Release.migrate/0` + `rel/overlays/bin/{server,migrate}`,
`Hris.DatabaseSSL` (URL database eksternal: `sslmode`/
`channel_binding` dibuang dari URL dan diterjemahkan jadi TLS;
`DATABASE_SSL=false|true|verify` menang atas petunjuk URL),
`.env.example` placeholder semua env produksi. Panduan deploy,
backup/restore, rollback, dan checklist go-live:
[`docs/deploy.md`](docs/deploy.md); checklist versi dokumen proyek:
`../files/go-live-hris-2026-12-15.md`. Dokumen UAT:
`../files/uat-hris-sprint8-2026-12-15.md`; outline pelatihan:
`../files/pelatihan-hr-hris-2026-12-15.md`.

Dua perbaikan ditemukan saat verifikasi release ini: dependensi
`tzdata` ditambah (plugin Cron Oban zona Asia/Jakarta membuat
aplikasi gagal boot di luar mode test tanpanya; autoupdate
dimatikan), dan Phoenix/LiveView diperbarui ke 1.8.19/1.2.17
(menutup advisory EEF-CVE-2026-147458 pada LiveView 1.2.16).

Sisa Sprint 8 yang menunggu Riszkhy/perusahaan: file Excel riil +
impor data sungguhan, UAT manual UAT-01..11 (termasuk HP/lokasi
pabrik sungguhan), deploy Fly.io pertama, pelatihan terlaksana,
dan semua nilai TBD di daftar bawah.

## Menjalankan lokal

Prasyarat: Elixir ~> 1.17, Erlang/OTP 27.3.4.21+ (produksi: Elixir 1.18.6 / OTP 27.3.4.21, terpatch CVE-2026-129343), PostgreSQL berjalan lokal
dengan user `postgres` / password `postgres` (sesuai `config/dev.exs` dan
`config/test.exs` bawaan Phoenix; sesuaikan bila perlu).

Di VM Muse saat ini Elixir dipasang persisten di
`~/workspace/toolchain/elixir-1.17.3-otp25/bin` (unduhan resmi
`elixir-otp-25.zip` v1.17.3 dari GitHub elixir-lang). Erlang/OTP 25 dan
PostgreSQL 16 berasal dari apt VM dan **efemeral** — hilang bila VM
diganti, harus dipasang ulang. Folder `~/workspace` persisten, jadi
Elixir-nya tetap ada, tapi tetap butuh Erlang/OTP yang kompatibel.

```bash
export PATH="$HOME/workspace/toolchain/elixir-1.17.3-otp25/bin:$PATH"
export ELIXIR_ERL_OPTIONS="+fnu" LANG=C.UTF-8

mix setup        # deps.get + ecto.setup + assets
mix phx.server   # http://localhost:4000
mix test
mix precommit    # compile --warnings-as-errors + format + test
```

Keanehan filesystem workspace VM ini: file hasil `mix deps.get` bergrup
`nogroup`, dan `File.cp` Erlang gagal `:eperm` saat menimpa file seperti
itu (kena di alias compile Phoenix). Bila `mix compile` gagal dengan
`File.CopyError ... not owner`, jalankan:

```bash
chown -R root:root deps _build
find deps _build -type d -exec chmod g-s {} +
```

lalu ulangi compile. Ini hanya soal artefak build lokal (`deps/`,
`_build/` tidak masuk git).

## Aturan bisnis yang masih TBD — jangan ditebak

Dari Open Issues BRD/SRS v0.3. Semua ini menunggu keputusan Riszkhy/
perusahaan dan tidak boleh diisi angka karangan di kode, seed, atau UI:

- Hari kerja (Senin–Sabtu penuh / Sabtu dipendekkan / Senin–Jumat) dan
  penghitungan shift malam menyeberang hari (OI-04)
- Jam karyawan non-shift, siapa saja yang non-shift, apakah check-in
  mereka sama (GPS + selfie) (OI-02)
- Pola rotasi shift (OI-03)
- Angka maks akumulasi lembur per bulan (OI-05; periodenya sudah
  diputuskan per bulan)
- Kelipatan tarif lembur hari libur/Minggu (OI-06; sudah diputuskan
  lebih tinggi dari hari biasa)
- Angka flat lembur karyawan harian per jam, dan hak cuti karyawan
  harian (OI-09)
- BPJS selama probation dan untuk karyawan kontrak (OI-08; BPJS harian
  sudah diputuskan wajib minimal JKK + JKM)
- Syarat dapat cuti selain probation (OI-10)
- Koordinat + radius area pabrik untuk validasi GPS, dan fallback GPS
  lemah (OI-11)
- Jawaban cek sinyal pabrik — menentukan perlu/tidaknya mode antrean
  offline check-in, batas kedaluwarsa antrean, validasi jam HP (OI-12)
- Provider object storage selfie/surat dokter: R2 vs IDCloudHost (OI-13)
- Data & migrasi Excel: isi/kolom/kualitas file Excel HR saat ini belum
  dibahas

Yang sudah diputuskan dan boleh dipakai: 3 shift produksi
07.00–15.00 / 15.00–23.00 / 23.00–07.00 + istirahat 1 jam, toleransi
telat 10 menit, lembur wajib persetujuan atasan → HR, cuti 12 hari/tahun
+ carryover maks 12 hari hangus lewat 6 bulan, probation 3 bulan hanya
calon Tetap/PKWTT, kontrak 1 tahun tanpa probation, gaji harian per hari
hadir, batas harian <21 hari/bulan, payroll pokok + tunjangan + makan +
transport (makan/transport per hari hadir), cut-off 21–20, gajian dan
slip tanggal 25, BPJS ikut standar, potongan lain hanya PPh 21.
Detail lengkapnya di BRD/SRS, bukan di README ini.

## Sprint 11 — Export/laporan (FR-09, disetujui Riszkhy 21 Des 2026)

Enam laporan dari layar sumber masing-masing (tombol "Unduh
Laporan" membawa filter layar saat itu): absensi
(`/hr/absensi`, filter kini rentang tanggal), lembur (pengajuan +
ringkasan total disetujui), cuti (pengajuan + saldo, query saldo
baca-saja — export tidak membuat baris saldo), payroll satu run
(rincian slip + baris TOTAL + dataset "Belum Ada Slip"; run draf
boleh di-export berlabel draf), data karyawan (tanpa gaji/email
akun), pemantauan Harian 21 hari. Format CSV + XLSX semua laporan
(dataset ganda: XLSX dua sheet, CSV dua berkas terpisah), PDF
arsip resmi (ringkas untuk lembur/cuti/payroll). Endpoint
`GET /hr/laporan/:report?format=csv|xlsx|pdf`.

Permission baru `reports.export` dan `reports.export_payroll`
(total 22), bawaan HR + System Admin saja (OI-16; atasan/karyawan
tidak). Migrasi menyisipkan dua permission itu ke role HR/System
Admin yang sudah ada di database live. Setiap unduhan tercatat di
`report_export_logs` sebelum berkas dikirim dan tampil di Setting
→ Audit ("Unduhan Laporan"). Batas rentang tanggal 366 hari dan
50.000 baris per berkas; sel teks diawali `= + - @` diberi awalan
`'` (pengaman formula injection CSV/XLSX); tanpa koordinat GPS,
kunci selfie/surat dokter, atau komponen gaji di laporan selain
payroll. Library murni Elixir tanpa binary eksternal:
`nimble_csv`, `elixlsx`, `pdf`.

## Sprint 12 — Notifikasi in-app + email (FR-10, disetujui Riszkhy 21 Des 2026)

Konteks `Hris.Notifications` + tiga tabel (`notifications`,
`notification_deliveries`, `notification_preferences`; dedupe key
unik per penerima). Peristiwa lembur L1–L6, cuti/izin C1–C9
(izin mendadak hanya atasan; tanpa atasan diputuskan HR), koreksi
absensi K1–K3, slip terbit P1 (tanpa nominal), cut-off payroll P2
ke pemegang `payroll.manage`, kontrak P3 + probation P7 rentang
30 hari ke HR (role `hr`/`system_admin`) + atasan langsung
(tautan atasan ke `/notifikasi`, tanpa halaman karyawan),
carryover P5 jarak 30+7 hari (karyawan + satu ringkasan HR,
saldo baca-saja), Harian 21 P6 sekali per tingkat per bulan.
Tipe `document_expiring` (P4) + template disiapkan, pemicunya
Sprint 13. **Peristiwa registrasi tidak dinotifikasi** (keputusan
Riszkhy 21 Des 2026; kategori `sistem` tetap ada di preferensi).
Penerima hanya akun aktif; pelaku/pemohon dilewati untuk kabar
antrean; atasan snapshot tanpa akun aktif dialihkan ke pemegang
permission tahap HR; karyawan tanpa akun dilewati terhitung.

UI: lonceng + badge belum dibaca di sidebar desktop (termasuk
collapse) dan header mobile, badge real-time PubSub per user di
semua `live_session` terautentikasi, halaman `/notifikasi`
(filter Semua/Belum dibaca, muat lagi, klik = tandai dibaca +
navigasi, tandai semua, preferensi email per kategori; in-app
tidak bisa dimatikan, tidak ada baris preferensi = email aktif).

Email teks polos Bahasa Indonesia subjek `[HRIS] …` tanpa nominal
gaji/alasan pengajuan, job Oban antrean `notifications: 5`
maks 5 percobaan unik per delivery. Mailer belum terkonfigurasi
(adapter Logger, secret Mailgun belum dipasang): delivery
`tertunda_prasyarat`, tidak diklaim terkirim, terlihat di Setting
→ Audit → "Email notifikasi" (hitungan 30 hari + 20 terakhir);
yang umurnya < 7 hari dijadwalkan ulang otomatis sesudah secret
dipasang. Alamat pengirim env `MAIL_FROM` (dipakai juga
`UserNotifier`). Pengingat terjadwal harian 08.00 Asia/Jakarta:
kontrak/probation, carryover, Harian 21, pengingat antrean
approval > 2×24 jam maks 3 kali, email tertunda, retensi
notifikasi sudah dibaca > 12 bulan (tanggal 1). Perubahan bisnis
+ notifikasi + delivery + enqueue email satu transaksi, broadcast
sesudah commit.

## Sprint 13 — Dokumen karyawan (FR-11, disetujui Riszkhy 21 Des 2026)

Arsip dokumen resmi per karyawan: jenis tetap di kode
KTP/KK/ijazah/kontrak/sertifikat/lainnya (`lainnya` wajib judul),
wajib per status KTP+KK semua, ijazah Tetap+Kontrak, kontrak wajib
Kontrak (OI-18; kelengkapan hanya sinyal bantu HR, dokumen berlaku
yang kedaluwarsa tetap terhitung ada). **Upload/ganti/hapus hanya
HR** (`documents.manage`), karyawan melihat dokumennya sendiri di
`/dokumen-saya` tanpa upload mandiri. Permission baru
`documents.view` + `documents.manage` (total 24), bawaan HR +
System Admin, migrasi menyisipkan ke role live (pola Sprint 11);
`documents.manage` mengimplikasikan boleh membaca.

Akses per dokumen satu fungsi `Hris.Documents.can_view?/2`
(OI-19): pemegang `documents.view`/`documents.manage` semua jenis,
pemilik dokumennya sendiri, atasan langsung hanya kontrak +
sertifikat bawahannya (`/atasan/dokumen`, murni baca), KTP/KK/
ijazah/lainnya HR + pemilik saja, URL langsung pihak tak berhak
403. Berkas di object storage private yang sama dengan
selfie/surat dokter (IS3 pola `R2_*`, kunci acak
`employee-documents/...`), hanya lewat controller terautentikasi
`GET /dokumen/:id` (inline / `?unduh=1` attachment nama asli
bersih, `cache-control: private, no-store`, `nosniff`), tidak ada
URL publik/presigned. Format jpg/png/webp/pdf maks **10 MB**
(OI-22) divalidasi server berlapis termasuk magic bytes.
**Upload diblokir di produksi** bila storage belum S3
terkonfigurasi (+ banner di halaman dokumen HR/Dokumen Saya);
dev/test lokal tetap jalan.

Versi: ganti membuat baris baru satu seri (`series_id`/`version`/
`is_current`, partial unique satu current per seri), versi lama
tetap bisa dibuka pihak berhak dan ditandai bukan berlaku;
menghapus versi current tidak menghidupkan versi lama. Hapus
manual hanya `documents.manage` dengan alasan wajib (OI-21):
tombstone metadata + objek storage dihapus, **tidak ada hapus
otomatis**, dokumen karyawan nonaktif tetap tersimpan; karyawan
berdokumen tidak bisa dihapus permanen (FK `restrict`,
nonaktifkan saja). Setiap lihat/unduh/upload/ganti/hapus tercatat
`document_access_logs` sebelum berkas dikirim dan tampil di
Setting → Audit → "Akses Dokumen".

UI: HR `/hr/karyawan/:id/dokumen` (daftar per jenis/seri,
kelengkapan, upload/ganti/hapus, tautan + badge kelengkapan di
detail karyawan), Dokumen Saya (menu sidebar "Saya" + tautan
Profil Saya; navigasi bawah HP tetap 6 menu), Dokumen Bawahan
atasan, panel dashboard HR "Dokumen Karyawan" (kedaluwarsa ≤30
hari + belum lengkap, hanya `documents.view`). Pengingat
kedaluwarsa P4 di worker harian yang sama: dokumen berlaku
karyawan aktif kedaluwarsa hari ini..+30 hari → pemegang
`documents.view` + atasan langsung khusus kontrak/sertifikat +
pemilik, sekali per dokumen per tanggal kedaluwarsa (dedupe
`document_expiring:{document_id}:{expires_on}`), email mengikuti
aturan Sprint 12. Kontrak dokumen dan `employees.contract_until`
tetap dua sumber terpisah (P3 membaca `contract_until`, P4
membaca dokumen; tidak disinkronkan otomatis).

## Sprint 14 — Rekrutmen (FR-12, disetujui Riszkhy 21 Des 2026)

Lowongan + pelamar + pipeline enam tahap (OI-24/OI-26):
**Lamar → Screening → Interview → Tes → Offer → Diterima**, Ditolak
dari tahap mana pun dengan kategori alasan tetap. Halaman publik
tanpa login `GET /lowongan`, `GET /lowongan/:id`,
`GET|POST /lowongan/:id/lamar` (controller POST multipart, bukan
LiveView publik) hanya menampilkan lowongan `dibuka` dalam rentang
tanggal Jakarta; draf/ditutup/selesai/lewat tanggal tutup = 404
konsisten dan submit berhenti walau status masih `dibuka`.
Anti-spam tanpa vendor: rate limiter atomik IP 5/jam, email
3/hari, IP+lowongan 3/jam (submit gagal validasi + honeypot tetap
terhitung, yang terblokir tidak dicatat), honeypot senyap seolah
sukses, token render form bertanda tangan waktu isi minimum
3 detik dan kedaluwarsa 2 jam, CSRF tetap. Tidak ada endpoint
status lamaran publik.

Lamaran publik: nama/email/telepon wajib, sumber otomatis
`halaman_publik`, surat lamaran opsional, **CV wajib** pdf/jpg/
png/webp maks **10 MB** divalidasi magic bytes (validator dokumen
Sprint 13), kunci storage acak `recruitment/cv/{applicant_id}/...`
di IS3 private yang sama, **unggahan diblokir di produksi** bila
storage belum S3. Consent wajib tercatat (`consent_at`, versi teks,
sumber publik/manual HR). Identitas pelamar per email ternormalisasi
dipakai ulang; satu lamaran aktif per pelamar per lowongan ditegakkan
partial unique index; sesudah ditolak boleh melamar lagi. HR juga
memasukkan pelamar manual (sumber tetap non-publik, CV opsional,
pernyataan persetujuan pelamar wajib).

HR `/hr/rekrutmen` (daftar + hitungan per tahap + kebutuhan
terpenuhi), `/hr/rekrutmen/:id` (pipeline kanban desktop, daftar
terfilter mobile, lamaran manual), `/hr/rekrutmen/lamaran/:id`
(detail, CV, riwayat tahap, interview, tes, offer, konversi, hapus
pelamar). Permission baru `recruitment.view` + `recruitment.manage`
(total **26**), bawaan HR + System Admin, migrasi menyisipkan ke
role live; manage mengimplikasikan baca, view murni baca. Maju satu
tahap (tidak melompat), mundur satu tahap beralasan, tolak
berkategori, hidupkan kembali ke tahap terakhir; lowongan `selesai`
baca-saja. Interview banyak per lamaran, satu baris per interviewer;
catatan + rekomendasi hanya pemiliknya (tidak bisa diubah orang
lain, termasuk manage). Interviewer tanpa izin rekrutmen hanya
melihat tugasnya di `/interview-saya` (nama + CV, catatan sendiri;
tanpa kontak lengkap, skor, nominal, catatan interviewer lain).
Skor tes 0–100 dicatat di tahap Tes, bukan penentu otomatis.

Offer (OI-27): nominal gaji ditawarkan dicatat tetapi **hanya
`recruitment.manage`** — query untuk view tidak men-select kolom
nominal, nominal tidak masuk laporan/notifikasi/kartu pipeline.
Offer baru menggantikan yang `diajukan`; diterima memindah lamaran
ke Diterima satu transaksi; ditolak tetap di Offer; lewat
`valid_until` ditandai kedaluwarsa worker harian + cek saat baca.
Konversi jadi karyawan satu transaksi: karyawan (probation Tetap
+3 bulan kalender, kontrak Kontrak +1 tahun kalender, bisa diubah/
dikosongkan form), CV disalin ke kunci dokumen karyawan baru jenis
`lainnya` "CV lamaran", tautan balik + riwayat selisih dari offer;
konversi kedua ditolak. Nominal offer **tidak** otomatis jadi
konfigurasi gaji payroll dan akun pengguna tidak dibuat otomatis
(registrasi + persetujuan System Admin, lalu dihubungkan di Setting).

Retensi (OI-28): **tanpa hapus otomatis**; hapus manual hanya
manage beralasan = tombstone (identitas/kontak/CV/catatan interview
dihapus, email di-hash sehingga bisa melamar lagi sebagai pelamar
baru, riwayat tahap anonim + audit dipertahankan); pelamar
terkonversi tidak bisa dihapus dari rekrutmen. CV hanya lewat
controller terautentikasi `GET /hr/rekrutmen/lamaran/:id/cv`
(`?unduh=1` attachment), otorisasi view/manage/interviewer
ditugaskan, audit `recruitment_access_logs` sebelum byte dikirim,
tampil Setting → Audit → "Akses CV Pelamar", `private, no-store`,
`nosniff`, tanpa URL publik/presigned.

Notifikasi kategori baru `rekrutmen` (preferensi email per user,
in-app tidak bisa dimatikan): lamaran baru, pindah tahap/tolak/
hidupkan, interview dijadwalkan/diubah/dibatalkan ke interviewer,
catatan interview, offer diputuskan/kedaluwarsa, konversi — pelaku
tidak dinotifikasi, email tanpa nominal/catatan/skor/alasan tolak.
Email konfirmasi pelamar terpisah bila mailer aktif; mailer belum
aktif = `tertunda_prasyarat` jujur, basi >7 hari tidak dikirim.
Panel dashboard HR "Rekrutmen" (gate view/manage): lowongan dibuka,
lamaran Lamar >7 hari, interview lewat jadwal tanpa catatan, offer
lewat masa berlaku. Laporan export `rekrutmen` (FR-09) butuh
`reports.export` **dan** `recruitment.view`, CSV/XLSX penuh + PDF
ringkas, tanpa email/telepon pelamar, nominal offer, dan catatan
interview. Service worker tidak meng-cache `/lowongan*`.
Status: implementasi + test selesai lokal 21 Des 2026; push/deploy
+ verifikasi live (termasuk lamaran publik uji + CV terbuka untuk
HR sebagai bukti IS3) menyusul oleh parent.

## Sprint 15 — Appraisal/Kinerja (FR-13, disetujui Riszkhy 21 Des 2026)

Siklus appraisal tahunan 1x/tahun (OI-29) untuk **semua karyawan
aktif semua status** — Tetap, Kontrak, Harian, termasuk probation:
HR membuka siklus dari template, peserta + penilai (atasan
langsung) ter-snapshot, goals disusun/disetujui, penilaian diri →
penilaian atasan → tinjauan HR → kalibrasi beralasan → hasil
diterbitkan per peserta/massal. Template bawaan manufaktur
ter-seed bootstrap idempoten (OI-30): 6 aspek kualitas 25%,
produktivitas 25%, kedisiplinan 15%, K3/SOP 15%, kerja sama 10%,
inisiatif 10%, skala 1-5 berlabel; satu template per siklus,
aspek disalin ke siklus dan terkunci sesudah berjalan. Goals
3-5 per peserta diajukan karyawan disetujui penilai (atau
sebaliknya diakui karyawan), terkunci sesudah disetujui, HR
membuka kembali beralasan, penetapan sepihak beralasan bila pihak
diam; bobot goals 40% vs aspek 60% per siklus saat draf. Nilai
diri tidak masuk nilai akhir; tanpa goals nilai akhir dari aspek
saja berpenanda; kategori hasil dari nilai resmi (≥4,50 Teladan
s.d. <1,50 Perlu perbaikan besar).

Tanpa atasan/tanpa akun penilai dialihkan HR berpenanda; peserta
tanpa akun tahap dirinya dilewati berpenanda (bisa diaktifkan
kembali bila akun terhubung sebelum batas diri). Keluar di tengah
siklus = tidak dinilai beralasan (bukan nol, alasan hanya HR).
Penilai pengganti ditunjuk HR beralasan dari karyawan berakun
(OI-34), akses penilai lama hilang seketika, tidak boleh menilai
diri sendiri. Kalibrasi menetapkan nilai akhir resmi 1,00-5,00
berkategori alasan + catatan yang terlihat karyawan sesudah
terbit; nilai asli atasan + terhitung tetap tersimpan. Hasil
terbit bisa dibuka kembali HR beralasan + notifikasi, karyawan
memberi tanggapan tertulis, riwayat antar siklus tampil di
Appraisal Saya, Appraisal Bawahan, dan detail karyawan HR.
Rekomendasi tindak lanjut kategori tetap + teks (OI-35) dicatat
saja — appraisal tidak mengubah gaji/status/kontrak otomatis dan
tidak mendaftarkan pelatihan. 360 di luar scope.

Permission baru `appraisal.view` + `appraisal.manage` +
`reports.export_appraisal` (total **29**), bawaan HR + System
Admin, migrasi menyisipkan ke role live pola Sprint 11/13/14;
atasan/karyawan lewat hubungan karyawan. Privasi nilai setara
gaji: satu fungsi otorisasi per peserta `Hris.Appraisal.access/2`
(draf goals hanya penulis, draf diri hanya karyawan, nilai atasan
tidak terlihat karyawan sebelum terbit, nilai akhir belum terbit
hanya HR), nilai tidak masuk dashboard/export umum/email. UI HR
`/hr/appraisal` + `/hr/appraisal/template` +
`/hr/appraisal/:id` + detail peserta, `/appraisal-saya`,
`/atasan/appraisal` + detail bawahan; menu sidebar sesuai
hubungan karyawan, bottom nav mobile tetap 6 menu. Panel
dashboard progres siklus gate `appraisal.view` tanpa nilai.
Notifikasi kategori baru `appraisal` (siklus dibuka, goals,
diri/atasan terkirim, hasil terbit/dibuka kembali, penilai
diganti, pengingat batas H-7/H-1/lewat di worker Reminders),
email tanpa nilai/komentar. Laporan appraisal hasil per peserta
+ distribusi kategori CSV/XLSX, PDF distribusi + ringkasan
progres saja, permission `reports.export_appraisal` tersendiri,
tanpa komentar/alasan/tanggapan, audit unduhan pola FR-09.
Status: implementasi + test selesai lokal 21 Des 2026; push/
deploy + verifikasi live menyusul oleh parent (siklus tahunan
riil dibuka HR saat perusahaan siap, bukan uji deploy).

## Sprint 16 — Pelatihan (FR-14, disetujui Riszkhy 21 Des 2026)

Katalog pelatihan kategori tetap 6 (Keselamatan & K3, Teknis
Produksi, Kualitas, Kepemimpinan, Administrasi, Lainnya),
penyelenggara internal/eksternal, bersertifikat + masa berlaku
bulan, aktif/nonaktif, tanpa seed katalog karangan. Sesi per
katalog dengan tanggal+jam Asia/Jakarta, tempat/media, pemateri
internal karyawan dan/atau eksternal nama bebas, kapasitas wajib,
status terjadwal → berjalan → selesai | dibatalkan beralasan;
kapasitas tidak bisa turun di bawah jumlah terdaftar. Peserta
didaftarkan HR (OI-32) tunggal/massal centang/massal satu
departemen dengan hasil per karyawan; kapasitas penuh masuk
daftar tunggu berurutan dan naik otomatis dalam transaksi
terkunci baris sesi saat kursi kosong (batal/kapasitas naik),
peserta nonaktif di daftar tunggu dilewati berpenanda. Bentrok
shift (termasuk malam lintas tengah malam; non-shift jam TBD
berpenanda), sesi lain, dan cuti disetujui diperingatkan tanpa
memblokir — konfirmasi HR tercatat, shift/absensi/cuti tidak
diubah. Kehadiran hadir/tidak (massal bisa), nilai opsional
0-100 hanya peserta hadir, selesai mensyaratkan hadir, belum
dicatat dibedakan dari tidak hadir, koreksi sesudah sesi selesai
wajib beralasan masuk riwayat peserta.

Sertifikat peserta selesai diunggah HR memakai validasi dokumen
Sprint 13 persis (jpg/png/webp/pdf maks 10 MB, magic bytes, IS3
private `R2_*`, upload diblokir produksi bila storage belum S3)
menjadi dokumen karyawan jenis sertifikat dengan `expires_on`
dari masa berlaku katalog, tautan peserta ↔ dokumen, unggah
ulang mengganti versi seri yang sama, penanda "Sertifikat belum
diarsipkan"; pengingat kedaluwarsa P4 dan akses atasan OI-19
bekerja tanpa jalur baru. Pelatihan wajib (OI-31) cakupan
departemen dan/atau jabatan atau semua karyawan aktif; patuh =
selesai + sertifikat terarsip belum kedaluwarsa (tanpa sertifikat:
penyelesaian dalam masa berlaku kepatuhan), panel kepatuhan HR
dengan tombol daftarkan ke sesi terdekat, ringkasan mingguan ke
`training.view` + atasan tanpa nama di email, tidak memblokir
proses lain. Biaya per peserta/total opsional hanya HR, tidak
masuk notifikasi/email/payroll. LMS e-learning di luar scope
(OI-33); tautan media sesi hanya teks tempat/media.

Permission baru `training.view` + `training.manage` (total
**31**), bawaan HR + System Admin, migrasi menyisipkan ke role
live pola Sprint 11/13/14/15; karyawan/atasan lewat hubungan
karyawan (Pelatihan Saya, Pelatihan Bawahan, tanpa biaya). UI HR
`/hr/pelatihan` + katalog/sesi/kepatuhan, menu sidebar sesuai
peran, bottom nav mobile tetap 6 menu (Pelatihan Saya lewat
sidebar desktop + tautan Profil Saya). Panel dashboard
"Pelatihan" gate `training.view`: sesi 30 hari ke depan, sesi
lewat jadwal belum ditutup, sertifikat belum terarsip, katalog
wajib belum patuh. Notifikasi kategori baru `pelatihan`
(terdaftar, daftar tunggu, naik, batal, sesi diubah/dibatalkan,
pengingat H-3/H-1, selesai, sertifikat, ringkasan kepatuhan),
email tanpa nilai/biaya/alasan, pelaku dilewati. Laporan
pelatihan sesi/peserta/kepatuhan CSV/XLSX, PDF sesi + ringkasan
kepatuhan, permission `reports.export` + `training.view`, audit
unduhan pola FR-09. Status: implementasi + test selesai lokal
21 Des 2026; push/deploy + verifikasi live menyusul oleh parent
(termasuk upload sertifikat uji nyata sebagai bukti IS3 jalur
sertifikat pelatihan).

## Sprint 17 — Onboarding Karyawan (FR-15, disetujui Riszkhy 23 Des 2026)

Checklist kesiapan karyawan baru satu daftar yang sama untuk HR,
atasan, dan karyawan. Template checklist disunting HR
(tambah/ubah/hapus/nonaktifkan tugas di `/hr/onboarding/template`)
dengan satu template bawaan manufaktur 12 tugas ter-seed idempoten
saat bootstrap (kontrak -3 hari khusus Tetap/Kontrak, dokumen
wajib, akun aktif, shift terassign, APD/seragam label "Gudang
APD", pengenalan K3, pengenalan departemen, buddy +1 hari,
terdaftar pelatihan wajib +7 hari, penjelasan aturan, evaluasi
minggu pertama, konfirmasi kesiapan +30 hari); suntingan HR tidak
ditimpa seed/deploy dan tidak mengubah onboarding berjalan karena
tugas tersalin snapshot saat dimulai (tenggat relatif tanggal
mulai kerja, saring per status karyawan). Satu onboarding berjalan
per karyawan ditegakkan partial unique index database; progres
persen dihitung saat dibaca, badge lewat tenggat dari tanggal
Jakarta.

Pemicu: konversi rekrutmen memulai onboarding otomatis dalam
transaksi yang sama (checkbox "Mulai onboarding" tercentang
default, bisa dimatikan; template kosong/gagal tidak menggagalkan
konversi — log + kabar ke HR, mulai manual menyusul). Karyawan
manual/impor tidak otomatis; HR memulai manual dari daftar
onboarding atau panel halaman karyawan. Offboarding terpisah
(OI-36), tidak dibangun di sprint ini; tidak ada role IT baru
(OI-38, tugas label bebas dicentang HR), buddy cukup penunjuk
akun opsional per tugas (OI-39).

Empat tugas otomatis dihitung dari data nyata setiap dibaca dan
tidak bisa dicentang manual: dokumen wajib lengkap
(`Documents.completeness/1`, rincian jenis kurang hanya ke pihak
berhak dokumen), akun aktif + password sementara diganti, shift
terassign mencakup hari ini/tanggal mulai, terdaftar pelatihan
wajib yang berlaku (tidak ada yang berlaku = terpenuhi
berpenanda). Data pendukung hilang sesudah terpenuhi tampil
kembali belum selesai berpenanda pernah terpenuhi; worker harian
mencatat pertama terpenuhi, menandai onboarding selesai, dan
membuka kembali yang datanya hilang. Tugas manual dicentang
penanggung jawabnya (HR/atasan snapshot/karyawan/label oleh HR,
penunjuk akun ikut boleh); lewati hanya HR beralasan, buka
kembali beralasan, batal/selesai manual HR beralasan, semua masuk
riwayat onboarding.

Permission baru `onboarding.view` + `onboarding.manage` (total
**33**), bawaan HR + System Admin, migrasi menyisipkan ke role
live pola Sprint 11/13/14/15/16; atasan/karyawan/penunjuk akun
lewat hubungan karyawan satu fungsi otorisasi. Layar HR
`/hr/onboarding` (daftar + filter + mulai manual), detail
`/hr/onboarding/:id`, template, panel halaman karyawan, panel
dashboard (berjalan, lewat tenggat, karyawan mulai 7 hari ke
depan belum dimulai onboardingnya), Onboarding Saya (menu hanya
bila berjalan, bottom nav tetap 6), Onboarding Bawahan.
Notifikasi kategori baru `onboarding` + pengingat tenggat
H-1/hari-H/lewat bucket worker Reminders + ringkasan mingguan HR,
email tanpa catatan/alasan. Laporan onboarding daftar + tugas
CSV/XLSX, PDF daftar ringkas, permission `reports.export` +
`onboarding.view`, audit unduhan, tanpa catatan/alasan. Status:
implementasi + test selesai lokal 23 Des 2026; push/deploy +
verifikasi live menyusul oleh parent (menu Onboarding HR,
template bawaan ter-seed, mulai onboarding karyawan uji lalu
batalkan beralasan — jangan onboarding karyawan riil sebagai uji
tanpa sepengetahuan HR).

## Sprint 18 — Offboarding Karyawan (FR-16, disetujui Riszkhy 23 Des 2026)

Checklist proses keluar satu daftar yang sama untuk HR, atasan,
dan karyawan (bila dikabari). Template disunting HR
(`/hr/offboarding/template`) dengan satu template bawaan
manufaktur 14 tugas ter-seed idempoten saat bootstrap (serah
terima pekerjaan/APD/kunci, shift berakhir, sisa cuti tercatat,
slip terakhir, penyelesaian hak, paklaring, BPJS, exit
interview -1 hari, akun + karyawan dinonaktifkan +1 hari,
pengalihan bawahan, konfirmasi penutupan); tugas tersalin
snapshot saat dimulai, tenggat relatif hari kerja terakhir
(`effective_on`), disaring status karyawan + jenis keluar
(resign/kontrak selesai/pensiun/PHK/meninggal, OI-41/OI-42).
Satu offboarding berjalan per karyawan (partial unique index);
pemicu manual HR saja, kontrak berakhir 30 hari hanya sinyal
panel dashboard. Jenis keluar terlihat pemegang
`offboarding.view` dan masuk laporan sebagai kategori turnover;
rincian alasan + catatan exit interview + tugas sensitif
(penyelesaian hak, exit interview) hanya `offboarding.manage`,
tidak tampil ke atasan/karyawan dan tidak masuk
notifikasi/email/panel/laporan. Jenis bisa diubah HR manage
beralasan (tercatat riwayat, tugas snapshot tidak disaring
ulang). Karyawan dikabari kecuali meninggal dan HR bisa
mematikan per kasus (OI-46); tanpa kabar menu/akses
Offboarding Saya tertutup.

Enam tugas otomatis dihitung dari data nyata setiap dibaca dan
tidak bisa dicentang manual: akun dinonaktifkan, karyawan
dinonaktifkan, penugasan shift berakhir (tombol HR menutup pada
hari terakhir, jadwal masa depan dihapus), snapshot sisa cuti
tercatat (dari `Leave.balance_summary/2`, pencatatan ulang
beralasan, Harian berpenanda TBD tanpa angka), slip terakhir
terbit (run terbit periode cut-off hari terakhir), paklaring
terarsip (jenis dokumen baru `paklaring`, OI-45, upload HR
saja, tidak terlihat atasan, tidak wajib). Data pendukung
hilang tampil kembali belum berpenanda; worker harian mencatat
terpenuhi, menandai selesai, membuka kembali. Peringatan
keterkaitan saat memulai + di detail (appraisal/pelatihan
berjalan, bawahan, antrean persetujuan, cuti/lembur disetujui
sesudah hari terakhir, onboarding berjalan) tidak memblokir.
Payroll hanya penanda periode/gajian/status slip; pesangon,
kompensasi PKWT, dan pembayaran sisa cuti tidak dihitung
sistem (nominal TBD/HR, tugas manual penyelesaian hak).
Penonaktifan akun/karyawan manual HR dari detail sesudah hari
terakhir (lebih awal wajib alasan, OI-43) lewat jalur Setting
yang sama (token sesi terhapus, guard akun sendiri + System
Admin aktif terakhir, audit); worker tidak menonaktifkan
otomatis, pembatalan tidak mengaktifkan kembali apa pun.
Mantan karyawan tidak punya akses sesudah akun nonaktif
(OI-44); salinan slip/paklaring diserahkan HR di luar sistem.

Permission baru `offboarding.view` + `offboarding.manage`
(total **35**), bawaan HR + System Admin, migrasi menyisipkan
ke role live pola Sprint 11-17 (rollback+up teruji, termasuk
jenis dokumen paklaring dan kolom `email_body` notifikasi);
atasan/karyawan/penunjuk akun lewat hubungan karyawan satu
fungsi otorisasi. Layar HR `/hr/offboarding` (strip ringkasan,
form mulai sejajar + pratinjau peringatan, filter
status/jenis/departemen/lewat tenggat/hari terakhir 30 hari,
kartu mobile, empty state — pola rapikan onboarding 859a350),
detail (peringatan, penanda payroll + snapshot cuti, tombol
tindakan HR, rincian sensitif khusus manage, riwayat tersaring
untuk atasan/karyawan), template, panel halaman karyawan,
panel dashboard (berjalan, lewat tenggat + akun belum
dinonaktifkan ditandai, hari terakhir 7 hari, kontrak berakhir
30 hari belum dimulai, tanpa jenis keluar), Offboarding Saya
(menu hanya bila berjalan + dikabari, bottom nav tetap 6),
Offboarding Bawahan. Notifikasi kategori baru `offboarding`
netral (nama hanya in-app, email tanpa nama/jenis/alasan lewat
`email_body`) + pengingat H-1/hari-H/lewat bucket worker
Reminders + ringkasan mingguan HR. Laporan offboarding daftar
+ tugas CSV/XLSX, PDF daftar ringkas, permission
`reports.export` + `offboarding.view`, audit unduhan, tanpa
rincian alasan/catatan/snapshot cuti. Status: implementasi +
test selesai lokal 23 Des 2026; push/deploy + verifikasi live
menyusul oleh parent (menu Offboarding HR, template ter-seed,
mulai offboarding karyawan uji lalu batalkan beralasan,
`/offboarding-saya` tanpa login ditolak — jangan offboarding/
nonaktifkan karyawan riil sebagai uji tanpa sepengetahuan HR).

## Sprint 19 — PPh 21 TER Otomatis (FR-17, disetujui Riszkhy 23 Des 2026)

PPh 21 slip terhitung otomatis menggantikan isian manual default
0. Tabel TER A (44 lapisan)/B (40)/C (41) + harian ditranskrip
dari Lampiran PP 58/2023 teks PDF resmi (JDIH Kemenkeu) dan
dicocokkan penuh dengan tabel pembanding 23 Des 2026 (verifikasi
ganda); mesin murni `Hris.Payroll.Tax` berversi `PP58-2023`
diuji contoh resmi DJP (TK/0 Rp8jt → A 1,5% = Rp120.000) dan
lampiran PMK 168/2023 (K/0 Rp10jt iuran Rp100rb: Jan–Nov
Rp200.000, Desember Rp515.000), batas 0% A/B/C, dan TER harian
(≤Rp450rb 0%; ≤Rp2,5jt 0,5%; di atasnya Pasal 17 × 50% bruto).

Profil pajak per karyawan per tahun pajak
(`employee_tax_profiles` + riwayat): status PTKP awal tahun
(kategori TER + nilai PTKP diturunkan kode), klasifikasi pajak
terpisah dari status HR (usulan Tetap/Kontrak = pegawai tetap,
Harian dibayar bulanan = tidak tetap bulanan; wajib dikonfirmasi
HR per karyawan), status NPWP/NIK **tanpa nomor penuh**
(valid/tidak ada/belum dicek + tanggal + pemeriksa), saldo awal
tahun berjalan beralasan + sumber, zakat tahunan via perusahaan.
Profil kosong = slip `incomplete` + peringatan "status PTKP
belum diisi" dan run tidak bisa diterbitkan — pajak tidak
ditebak, tidak ada default TK/0 massal. Profil terkunci sesudah
slip pertama tahun itu terbit kecuali koreksi HR beralasan
(hanya memengaruhi draf berikutnya). Data pajak di halaman
karyawan hanya pemegang permission baru `payroll.tax`
(35 → 36, bawaan HR + System Admin, migrasi menyisipkan ke role
live pola Sprint 11–18, rollback+up teruji di atas data lama);
panel kelengkapan data pajak di halaman Penggajian menagih
profil kosong/NPWP belum dicek/tanpa NPWP.

Hitungan: bruto pajak = bruto slip + iuran perusahaan
JKK/JKM/Kesehatan (JHT/JP perusahaan tidak masuk; iuran
JHT/JP karyawan baru pengurang masa terakhir), masa pajak =
bulan tanggal gajian 25 (bukan bulan cut-off). Pegawai tetap
Jan–Nov TER bulanan; Desember otomatis masa terakhir dan bulan
berhenti ditandai HR per slip draf (sistem mengingatkan bila
offboarding efektif pada periode itu) → rekonsiliasi setahun
dari slip terbit masa sebelumnya + saldo awal (biaya jabatan
5% maks Rp500rb × bulan bekerja, iuran JHT/JP karyawan, zakat,
PTKP, PKP dibulatkan ke bawah ribuan, tarif Pasal 17, dikurangi
sudah dipotong); negatif = **pengembalian PPh 21** penambah
bersih + pengingat tenggat akhir bulan berikutnya di layar run.
Tidak tetap dibayar bulanan TER sepanjang tahun termasuk
Desember tanpa rekonsiliasi; tidak tetap harian mesinnya
dibangun + ditest, pembayaran harian di luar run bulanan belum
didukung (slip incomplete berperingatan, bukan dihitung salah).
Snapshot rincian pajak tersimpan di slip (bruto pajak, hasil
mesin `pph21_calculated` vs final `pph21_amount`, metode,
kategori/tarif, override, rincian setahun) dan tampil di slip
karyawan + layar HR dengan bahasa awam; slip lama
`manual_lama` nominalnya tidak diubah/dihitung ulang dan
akumulasi Desember memakainya apa adanya (bruto pajak didekati
bruto + iuran perusahaan tersimpan, dinyatakan peringatan).
Koreksi PPh 21 = override **wajib alasan**; koreksi komponen
menghitung ulang pajak kecuali override dipertahankan +
peringatan "komponen berubah sesudah override". Tarif ×120%
tanpa NPWP/NIK valid di belakang flag konfigurasi
`PPH21_NO_NPWP_SURCHARGE_ENABLED` **mati secara default**
(menunggu konfirmasi konsultan pajak): slip hanya memberi
peringatan menonjol; NPWP belum dicek dihitung normal +
peringatan (tidak incomplete).

Laporan baru `pph21` (permission `reports.export_payroll`,
audit unduhan per dataset): rekap per masa pajak (dipotong dan
pengembalian terpisah, total untuk dicocokkan setoran),
tiga berkas XLSX siap converter Coretax BPMP (masa pegawai
tetap)/BPA1 (masa terakhir)/BP21 (tidak tetap) dengan kolom
identitas NPWP/NIK **dikosongkan** untuk dilengkapi HR dari
data perusahaan, dan rekap tahunan per karyawan; PDF rekap
masa ringkas. Label jujur di berkas: siap converter secara isi,
nama kolom **belum diverifikasi persis** template converter
resmi DJP — HR wajib mencocokkan template resmi Coretax sebelum
unggah; integrasi langsung Coretax/e-Bupot, THR/bonus/pesangon,
dan gross-up di luar scope. Status: implementasi + test selesai
lokal 23 Des 2026; push/deploy + verifikasi live menyusul oleh
parent (HR mengisi profil pajak semua karyawan aktif sebelum
run berikutnya digenerate — run akan incomplete sampai terisi;
jangan generate/publish run riil sebagai uji tanpa
sepengetahuan HR). Keputusan Riszkhy 23 Des 2026:
**implementasikan spesifikasi + semua default usulan** —
OI-47 masa pajak bulan gajian, OI-48 pajak ditanggung karyawan
(gross-up ditunda), OI-49 NPWP/NIK tanpa nomor penuh, OI-50
belum dicek hitung normal + peringatan dan ×120% flag mati
default, OI-51 slip manual lama apa adanya + saldo awal isian
HR, klasifikasi usulan dikonfirmasi HR per karyawan, ekspor
siap converter (bukan XML langsung).

## Sprint 20 — Tukar Shift (FR-18, disetujui Riszkhy 23 Des 2026)

Karyawan menukar shift resmi di sistem (spesifikasi
`../files/spesifikasi-sprint-20-tukar-shift-hris-2026-12-23.md`,
semua default usulan OI-52..OI-58 disetujui): dua bentuk satu
hari per pihak — **tukar shift tanggal sama** dan **tukar hari
tanggal beda** (pihak pengganti wajib kosong/libur pada tanggal
yang digantikan, §2.2; tanpa roster hari libur bentuk ini sering
ditolak jelas, bukan menggandakan beban) — lewat **tunjuk
rekan** atau **papan tawaran terbuka** maks 3 tawaran/karyawan,
klaim pertama yang sah mengunci tawaran atomik (kunci baris +
slot unik database `shift_swap_slots` partial unique
`(employee_id, date)` aktif). Alur rekan setuju -> atasan
penilai snapshot (dua atasan bila atasan kedua pihak beda,
urutan bebas; pengaju tanpa atasan/atasan adalah pihak sendiri
ke antrean HR `shift_swaps.manage`; persetujuan diri terblokir
semua tahap; HR tidak menyetujui menggantikan atasan di luar
slot HR). Batas terkonfigurasi `config :hris, :shift_swaps`:
ajukan paling lambat 24 jam sebelum shift paling awal, maks
60 hari, belum tuntas 12 jam sebelum shift kedaluwarsa (worker
Reminders harian + penjaga transisi), jeda istirahat < 8 jam
tolak keras dan 8–<11 jam peringatan konfirmasi atasan
tercatat. Departemen sama wajib, jabatan beda peringatan;
kontrak berakhir/offboarding/absensi/cuti disetujui/lembur
disetujui bentrok/tukar aktif lain tolak keras, cuti/lembur
menunggu + sesi pelatihan bentrok peringatan — diperiksa ulang
di setiap transisi dalam transaksinya; jadwal berubah dari
snapshot = kedaluwarsa berpenanda "jadwal berubah", tidak
menukar dari jadwal basi.

Persetujuan terakhir memecah penugasan periode kedua pihak
dalam satu transaksi (segmen sebelum / satu hari hasil tukar
berpenanda `shift_assignments.swap_request_id` + catatan
"Tukar shift #… dengan {nama}" / sesudah, termasuk celah tukar
hari dan periode terbuka), sehingga check-in (toleransi 10
menit dari shift hasil, atribusi tanggal mulai shift malam),
Shift Saya (penanda "hasil tukar dengan {nama}" + pintasan
Tukar Shift), jadwal HR, dan payroll (kehadiran nyata, tanpa
tunjangan/kompensasi baru) membaca jadwal yang sama. Pengaju
membatalkan sebelum disetujui; sesudah disetujui hanya HR
beralasan sebelum shift hasil mulai + belum ada absensi,
transaksi kebalikan mengembalikan shift asal (jadwal yang
sudah diubah HR sesudahnya tidak ditimpa diam-diam).

Permission baru `shift_swaps.view`/`shift_swaps.manage`
(36 → 38, migrasi menyisipkan ke role HR/System Admin live
pola Sprint 11–19, rollback+up teruji di atas role +
penugasan lama; rollback tidak menyentuh segmen hasil tukar).
Notifikasi kategori `tukar_shift` (preferensi email per
kategori, email tanpa alasan) per peristiwa + pengingat H-1
bucket Reminders; papan baru tidak disiarkan ke departemen.
Alasan tukar opsional maks 255 hanya pihak/atasan penilai/
pemegang view — tidak di papan, notifikasi, atau laporan.
Layar karyawan `/tukar-shift` (strip ringkasan, tab Pengajuan
Saya/Permintaan Masuk/Papan Tawaran/Ajukan + pratinjau
pemeriksaan), atasan `/atasan/tukar-shift`, HR
`/hr/tukar-shift` (filter, detail+riwayat, antrean slot HR,
batalkan) pola rapihan onboarding (kartu mobile, badge
nowrap, empty state, bottom nav karyawan tetap 6), panel
dashboard HR gate `shift_swaps.view` (menunggu atasan
> 2×24 jam, disetujui 7 hari ke depan). Laporan `tukar_shift`
daftar per pengajuan CSV/XLSX + PDF distribusi status per
departemen, permission ganda `reports.export` +
`shift_swaps.view`, audit unduhan, tanpa alasan apa pun.
Test UAT-35/UAT-36 + konkurensi klaim/slot (32 test baru,
`mix precommit` hijau 790 test dari baseline 758, assets
build hijau). Status:
implementasi selesai lokal 23 Des 2026; push/deploy +
verifikasi live menyusul oleh parent (jangan membuat tukar
karyawan riil sebagai uji).

## Sprint 21 — K3 Insiden (FR-19, disetujui Riszkhy 23 Des 2026)

Karyawan melaporkan insiden cedera/kerusakan, near-miss, kondisi
tidak aman, dan tindakan tidak aman dari HP (spesifikasi
`../files/spesifikasi-sprint-21-k3-insiden-hris-2026-12-23.md`,
semua default usulan OI-59..OI-66 disetujui): formulir pendek
`/lapor-k3` (jenis, waktu kejadian bisa mundur dan ditandai
terlambat, area, departemen bawaan pelapor, uraian, ada korban,
foto maks 5 validasi dokumen FR-11 persis — 10 MB, magic bytes,
IS3 private pola `R2_*`, upload diblokir produksi bila storage
belum S3), snapshot shift pelapor dari penugasan, anti duplikat
lunak area+jenis 2 jam (peringatan, tetap boleh simpan), rate
limit 10 laporan/jam/akun. **Pelapor anonim terhadap atasan,
tercatat sistem** (OI-59): identitas pelapor, rincian korban,
saksi, uraian, dan foto hanya `k3.manage` + investigator
ditunjuk; atasan melihat ringkasan + CAPA departemennya
(`/atasan/k3`), `k3.view` statistik + daftar ringkas, pelapor
Laporan Saya ringkas — satu fungsi otorisasi `Safety.access/2`
untuk UI, query, foto (controller terautentikasi + audit akses
sebelum byte dikirim), dan export. Korban kategori kasar saja
(bagian tubuh tetap, tindakan pertama, hari kerja hilang manual
HR OI-64, status kembali bekerja); **diagnosis/rekam medis
tidak dicatat**. HR/atasan melaporkan atas nama kejadian dengan
nama pelapor lapangan teks bebas.

Alur baru -> triase -> investigasi -> tindakan_korektif ->
verifikasi -> ditutup, ditolak/duplikat beralasan (duplikat
digabung penanda ke laporan utama, tidak dihapus). Triase
`k3.manage` menetapkan jenis final (berubah wajib beralasan
tercatat), keparahan per jenis (definisi operasional teks
konfigurasi HR di layar statistik, bawaan label + contoh
berlabel contoh — sistem tidak mengarang definisi medis),
investigator, penanda pelaporan eksternal
`tidak_perlu`/`perlu_belum`/`sudah` (sistem tidak menyatakan
tenggat hukum, tidak mengirim ke BPJS/Disnaker), tenggat
investigasi 7 hari keparahan berat / 14 hari lainnya, target
triase 1×24 jam (OI-62). Cedera sedang ke atas + potensial
berat wajib investigasi; ringan/kondisi jalur cepat beralasan.
Investigasi kronologi, akar masalah kategori (boleh banyak,
satu utama; `manusia` bukan menyalahkan korban), faktor
penyumbang, kesimpulan, tanda perlu pelatihan ulang. CAPA
korektif/preventif berpenanggung jawab (karyawan/akun/label
bebas), tenggat, bukti catatan dan/atau foto, **verifikasi
pihak bukan pelaksana** (tolak beralasan membuka lagi + kabar
penanggung jawab), batal beralasan, tutup hanya sesudah semua
CAPA terverifikasi atau pernyataan tidak perlu tindakan
beralasan, buka kembali beralasan, riwayat lengkap. Usulan
pelatihan ulang menunjuk katalog `keselamatan_k3` +
karyawan/departemen sasaran, tidak otomatis mendaftarkan
peserta (OI-32 tetap); tertandai `sudah_ditindaklanjuti` bila
sasaran terdaftar sesi katalog itu sesudah usulan atau manual
HR beralasan.

Permission `k3.report` (semua role bawaan) +
`k3.view`/`k3.manage` (HR + System Admin) 38 → 41, migrasi
menyisipkan ke role live pola Sprint 11–20, role custom tidak
berubah (HR bisa membuat role Ahli K3 sendiri), rollback+up
teruji di atas role lama. Notifikasi kategori `k3`: laporan
baru langsung ke `k3.manage` (OI-60), eskalasi
berat/fatal/potensial_berat netral ke semua `k3.view` +
`k3.manage` (OI-61), pelapor dikabari triase/tutup/tolak
ringkas, CAPA ditunjuk/verifikasi ditolak, pengingat bucket
Reminders (triase >1×24 jam, investigasi lewat tenggat, CAPA
H-3/H-1/lewat, lapor eksternal menua >3 hari); email tanpa
nama korban/rincian cedera/pelapor/foto. Layar karyawan
`/lapor-k3` (form + Laporan Saya + CAPA tugas saya), atasan
`/atasan/k3`, HR `/hr/k3` + detail + `/hr/k3/statistik` pola
rapihan onboarding (strip ringkasan, kartu mobile, badge
nowrap, empty state, bottom nav tetap 6), panel dashboard gate
`k3.view` (belum ditriase, keparahan berat terbuka, CAPA lewat
tenggat, **hari tanpa kecelakaan cedera berlabel berdasarkan
laporan tercatat**, bulan ini per jenis). Statistik tren 12
bulan per jenis, keparahan, departemen, akar masalah
terbanyak, rata-rata triase→tutup, hari kerja hilang, rasio
near-miss : insiden; tidak menilai karyawan perorangan.
Laporan `k3` daftar + CAPA CSV/XLSX + PDF ringkasan statistik,
permission ganda `reports.export` + `k3.view`, audit unduhan,
tanpa nama korban/bagian tubuh/pelapor/saksi/uraian bebas.
Test UAT-37/UAT-38 + privasi (28 test baru, `mix precommit`
hijau, assets build hijau). Status: implementasi selesai lokal
23 Des 2026; push/deploy + verifikasi live menyusul oleh
parent (jangan membuat laporan insiden riil palsu sebagai uji;
pakai near-miss berlabel uji lalu ditolak beralasan).

## Sprint 22 — P0 Payroll FR-20 (disetujui Riszkhy 27 Des 2026)

Spesifikasi `files/spesifikasi-sprint-22-p0-payroll-hris-2026-12-26.md`
+ default usulan, urutan P0-5 → P0-1. Permission 41 → 43:
`payroll.approve` + `payroll.rates`, migrasi hanya menyisipkan ke
System Admin live (TIDAK ke HR — admin memberi lewat matriks bila HR
mengisi tarif); role contoh `finance` dibuat migrasi tanpa pengguna
(`dashboard.view`, `payroll.view`, `payroll.approve`, tanpa export
payroll). **Sesudah deploy, sebelum run berikutnya diajukan: System
Admin menunjuk pemeriksa** (Setting → Pengguna → role Finance, atau
beri `payroll.approve` ke role orang kedua) dan memberi
`payroll.rates` ke HR bila HR mengisi tarif — tanpa pemeriksa run
terkunci di `menunggu_persetujuan`.

- **Maker-checker**: run `draft → menunggu_persetujuan → disetujui →
  published`; edit/generate/koreksi/penyesuaian terkunci sesudah
  diajukan; maker (pembuat/penyunting terakhir) tidak bisa menyetujui
  sendiri termasuk System Admin; penyetuju tidak menerbitkan (maker
  boleh); tolak/tarik beralasan kembali draf; snapshot total
  persetujuan harus sama saat terbit; perbandingan periode terbit
  lalu + perubahan bersih terbesar; karyawan aktif tanpa slip
  memblokir kecuali keputusan melewatkan beralasan; pemeriksa
  approve-only melihat snapshot tanpa rincian slip. Audit
  `salary_config_history` per field berubah.
- **Tarif lembur di aplikasi** (`/hr/penggajian/tarif-lembur`):
  versi efektif-tanggal + alasan wajib, versi database berlaku
  mengalahkan env, field kosong tidak mewarisi, 0 eksplisit ≠ kosong,
  snapshot tarif pada run + peringatan berubah sejak generate,
  pratinjau dampak pengajuan disetujui per periode. Angka tarif
  TIDAK dikarang — kosong tetap kosong sampai perusahaan mengisi.
- **Penyesuaian manual bernama**: kategori rapel/bonus_insentif/
  potongan_lain/koreksi_periode_lalu/lainnya, penambah/pengurang,
  kena/tidak pajak (default penambah ya, pengurang tidak), alasan
  wajib, riwayat + hapus lunak beralasan, bertahan generate ulang,
  masuk bruto/bersih/bruto pajak (dasar BPJS tetap), koreksi periode
  terbit via penyesuaian run berikutnya berjejak dua arah; koreksi
  komponen slip kini wajib alasan semua field.
- **Pajak**: saldo awal belum dikonfirmasi dibedakan dari
  terkonfirmasi nol (`opening_confirmed_at/by`); konfirmasi nol
  massal beralasan; impor CSV profil + saldo awal berpratinjau per
  baris (mode skip/update, alasan batch, kolom nomor NPWP/NIK
  ditolak seluruh berkas, profil berslip terbit tidak ditimpa);
  template unduhan gate `payroll.tax`; ringkasan kelengkapan
  bulanan tanpa nama di email.
- **Koreksi absensi massal**: antrean berfilter + strip ringkasan,
  centang maks 100, pratinjau dampak (shift, hasil status, penanda
  periode payroll terbit/draf tergenerate, koreksi sendiri),
  setujui/tolak massal hasil per baris, larangan menyetujui koreksi
  sendiri, badge umur + SLA 2×24 jam, ringkasan mingguan koreksi
  >6 hari. Panel dashboard HR: tarif kosong terdampak, kelengkapan
  pajak, run menunggu pemeriksa, antrean koreksi. Laporan payroll:
  kolom penyesuaian tanpa alasan + status/maker/pemeriksa.
  Notifikasi kategori `payroll`, email tanpa nominal.

Test 28 baru (konteks + LiveView, UAT-39 utuh, migrasi rollback+up
di atas run terbit lama): `mix precommit` hijau 846 tests (baseline
818), assets build hijau. Status: implementasi selesai lokal 27 Des
2026; push/deploy + penunjukan pemeriksa + verifikasi live menyusul
oleh parent/Riszkhy. OI-67–OI-71 (angka tarif, pemeriksa, saldo/NPWP
riil) tetap keputusan perusahaan, tidak dikarang.

## Sprint 23 — Rekap BPJS FR-23 (disetujui Riszkhy 28 Des 2026)

Spesifikasi `files/spesifikasi-sprint-23-p1-hris-2026-12-28.md`
§5 + default usulan. Tanpa permission baru (tetap 43): lihat
`payroll.view`/`payroll.manage`, tandai/batal terbayar
`payroll.manage`, ekspor `reports.export_payroll`. BPJS tetap
dihitung di slip seperti sebelumnya; FR-23 hanya rekap
pembayarannya, tidak menghitung ulang tarif dan tidak menyimpan
nomor kepesertaan (OI-77).

- **Rekap per run** (`/hr/penggajian/rekap-bpjs`, tautan dari
  daftar + halaman run): dibaca dari rincian `bpjs_*` slip —
  per karyawan per program (Kesehatan/JHT/JP/JKK/JKM) porsi
  karyawan/perusahaan, dasar upah, catatan BPJS nol/Harian
  JKK+JKM saja; ringkasan per lembaga (BPJS Kesehatan vs BPJS
  Ketenagakerjaan: peserta, porsi karyawan/perusahaan, total
  disetor) + total beban perusahaan di luar gaji. Run belum
  terbit hanya pratinjau berlabel dan tidak bisa ditandai
  terbayar.
- **Pemeriksaan selisih**: rincian per program dibandingkan
  total `bpjs_employee_total`/`bpjs_employer_total` slip +
  snapshot total persetujuan run; selisih (mis. koreksi total
  manual Sprint 22 tanpa rincian) peringatan merah per karyawan
  dan memblokir penandaan terbayar sampai dibereskan. Run lama
  tanpa snapshot persetujuan dinyatakan apa adanya.
- **Status terbayar manual** per lembaga (`bpjs_recaps`, angka
  tidak disalin — hanya status + snapshot total saat ditandai):
  tanggal bayar, pelaku, catatan bebas (nomor billing/VA),
  bukti bayar opsional privat (storage dokumen, jpg/png/webp/
  PDF maks 10 MB, produksi tanpa S3 diblokir, audit
  unggah/lihat/unduh sebelum berkas dikirim), batal beralasan +
  riwayat audit lengkap. Periode lama bisa ditandai retroaktif
  tanggal sebenarnya berlabel "dicatat susulan".
- **Laporan `bpjs`** (FR-09): CSV ringkasan/per karyawan, XLSX
  dua lembar (Ringkasan Lembaga + Per Karyawan), PDF ringkasan
  per lembaga; audit unduhan sebelum berkas dikirim; tombol di
  halaman run + halaman Rekap BPJS membawa periode yang dilihat;
  pratinjau belum terbit berlabel di berkas.
- **Panel dashboard** rekap terbit belum dibayar per lembaga +
  umur sejak payday (payroll.view/manage) dan pengingat
  terjadwal H+3/H+7 sesudah payday ke `payroll.manage`
  (kategori `payroll`, dedupe, tanpa nominal) — pengingat
  relatif tanggal gajian, **bukan** klaim tenggat hukum setor
  BPJS (tenggat perusahaan belum dikonfirmasi HR).

Test konteks + LiveView UAT-43 (total = slip per program/
lembaga, selisih terdeteksi + memblokir, terbayar + bukti +
batal beralasan, ekspor teraudit tanpa nomor kepesertaan,
pengingat H+3/H+7, migrasi rollback + up di atas run terbit
lama): `test/hris/bpjs_recap_test.exs` +
`test/hris_web/live/bpjs_recap_live_test.exs`.

## Sprint 23 — THR FR-22 (disetujui Riszkhy 28 Des 2026)

Spesifikasi `files/spesifikasi-sprint-23-p1-hris-2026-12-28.md`
§4 + default usulan (Permenaker 6/2016). Tanpa permission baru
(tetap 43): lihat `payroll.view`/`payroll.approve`, kelola
`payroll.manage`, setujui `payroll.approve`, terbitkan
`payroll.publish`, ekspor `reports.export_payroll`. Tanggal hari
raya diisi HR — sistem tidak mengarang kalender hari raya dan
tidak menyimpan agama karyawan.

- **Run THR terpisah** (`/hr/penggajian/thr`): hari raya daftar
  usulan (Idul Fitri, Idul Adha, Natal, Nyepi, Waisak, Imlek) +
  lainnya teks bebas, tahun, tanggal hari raya, tanggal bayar
  default H-7 (peringatan keras bila lewat H-7), pengali default
  1x, penerima semua/daftar terpilih + pengecualian per karyawan
  beralasan terlihat pemeriksa. Maker-checker persis Sprint 22
  (draf → menunggu → disetujui → terbit, maker ≠ checker,
  penyetuju tidak menerbitkan, edit terkunci, tolak beralasan,
  snapshot + perbandingan run THR terbit sebelumnya, peringatan
  karyawan sama dua run THR terbit setahun tidak memblokir).
  Pengingat H-30/H-14/H-7 belum terbit ke `payroll.manage` +
  `payroll.approve` (dedupe, kategori `thr`, tanpa nominal).
- **Hitungan**: masa kerja bulan penuh `hire_date` → tanggal hari
  raya; ≥12 bulan 1 × upah sebulan, 1–<12 bulan bulan/12,
  pembulatan ke bawah; <1 bulan tampil belum berhak. Tetap/
  Kontrak dasar `basic_salary + allowance` snapshot; Harian
  rata-rata bruto slip terbit (12 bulan terakhir / selama masa
  kerja, bulan tanpa slip 0 ditandai, tanpa slip incomplete +
  dasar manual beralasan). Koreksi nominal beralasan teraudit
  (hitungan vs final). Tambah manual nonaktif yang hubungan
  kerjanya berakhir sejak 30 hari sebelum hari raya beralasan +
  penanda dasar (Pasal 7; resign/PKWT **[konfirmasi HR/ahli]**).
  Status bayar manual per run + batal beralasan.
- **Pajak**: tidak dipotong di slip THR; payroll bulanan bulan
  tanggal bayar otomatis memuat baris bernama "THR {hari raya}"
  kena pajak ke bruto TER (`thr_payslip_id` unik anti dobel
  generate ulang, pengajuan terblokir bila THR terbit belum
  masuk). Payroll bulan itu terbit/terkunci duluan → masuk bulan
  berikut penanda koreksi masa pajak **[konfirmasi konsultan
  pajak]**; rekonsiliasi Desember mencakup THR. Tanpa profil
  pajak slip THR tetap terbit, panel kelengkapan pajak menandai
  penerimanya. Slip THR di Slip Saya + catatan pajak.
- **Laporan `thr`** (FR-09): CSV penerima/ringkasan/belum
  berhak+pengecualian, XLSX tiga lembar, PDF ringkasan; audit
  unduhan. Panel dashboard THR mendekati hari raya belum terbit.

Test konteks + LiveView UAT-42 (8/12 proporsional, penuh 14
bulan, belum berhak 20 hari, Harian rata-rata, maker-checker,
THR masuk bruto TER tidak dobel, payroll terbit duluan, Desember
rekonsiliasi, ekspor teraudit, migrasi rollback + up di atas data
lama): `test/hris/thr_test.exs` +
`test/hris_web/live/thr_live_test.exs`.

## Sprint 24 tahap 1 — Reimbursement FR-24 (disetujui Riszkhy 30 Des 2026)

Spesifikasi `files/spesifikasi-sprint-24-hris-2026-12-30.md`
FR-24 + default usulan. Permission baru `reimbursement.manage`
+ `loans.manage` (43 → 45; loans fondasi FR-25 tahap 2),
disisipkan migrasi ke System Admin + HR live + role contoh
Finance (resep bisa dicabut). Kasbon FR-25 belum dibangun di
tahap ini.

- **Kategori konfigurasi HR** (`/hr/reimbursement`): nama,
  aktif, batas per klaim/per bulan kosong = tanpa batas
  (OI-79 tidak dikarang), flag kena pajak default tidak
  (penggantian berbukti riil; kategori berbatasan kenikmatan
  **[konfirmasi HR/ahli]** OI-83), wajib atasan atau langsung
  HR. Seed label 6 kategori (Transport operasional, Konsumsi
  rapat/tamu, Alat & bahan kerja, Perjalanan dinas,
  Komunikasi, Lainnya) lewat bootstrap idempoten tanpa
  tanggal/Tzdata, hanya bila tabel kosong — suntingan/
  penghapusan HR tidak ditimpa/dibangkitkan. Kategori
  nonaktif tidak bisa dipilih; klaim lama membaca snapshot.
- **Klaim** (`/klaim-saya`, menu Beranda/Profil/sidebar,
  bottom nav tetap 6; atasan `/atasan/klaim`): kategori,
  tanggal pengeluaran tidak masa depan + backdate maks 60
  hari, nominal, keperluan, **bukti struk wajib** jalur
  dokumen FR-11 (10 MB, magic bytes, IS3 privat, upload
  terblokir di produksi bila storage bukan S3). Hash SHA-256
  anti dobel struk lintas pemilik (klaim ditolak/dibatalkan
  membebaskan hash); nominal+tanggal+kategori sama 30 hari =
  peringatan dobel penyetuju, bukan blokir. HR input atas
  nama karyawan tanpa akun ditandai `input_by_hr`, bukti
  tetap wajib. Status menunggu_atasan → menunggu_hr →
  disetujui → cair / ditolak beralasan / dibatalkan pengaju
  sebelum disetujui, riwayat siapa/kapan/alasan. Tanpa
  atasan langsung HR berpenanda "Tanpa atasan". Setujui
  sebagian beralasan; anti persetujuan klaim sendiri.
- **Cair dua jalur** (pilihan HR saat menyetujui, default
  via payroll): klaim disetujui otomatis baris penyesuaian
  kategori `reimbursement` penambah, `taxable` snapshot
  kategori, label slip "Reimbursement — kategori", pada
  generate run draf pertama yang memuat karyawan (unik
  `reimbursement_claim_id`: idempoten, bertahan generate
  ulang, tidak dobel antar-run; pengajuan run terblokir
  bila klaim disetujui karyawan ber-slip belum masuk).
  Cair hanya run terbit; run draf dihapus (tombol baru di
  halaman run) atau karyawan dikecualikan saat terbit →
  baris dilepas, klaim kembali disetujui menunggu run
  berikutnya. Transfer manual: tanggal + metode + bukti
  opsional, tidak masuk slip. Karyawan keluar sebelum cair
  tetap di panel belum cair.
- **Akses bukti** satu fungsi `Reimbursements.access/2`:
  pemilik, atasan penyetuju klaim, `reimbursement.manage`;
  controller `/klaim/:id/bukti` (+ bukti-transfer) audit
  sebelum byte, `private, no-store`, tanpa URL publik.
- **Notifikasi** kategori `reimbursement` + pengingat
  antrean >2×24 jam maks 3× pola FR-10, email tanpa nominal.
  **Laporan `reimbursement`** per periode/kategori/karyawan
  CSV/XLSX + PDF ringkasan, teraudit, izin
  `reports.export_payroll` + `reimbursement.manage`, tanpa
  keperluan detail/bukti. Panel dashboard hitungan antrean +
  belum cair tanpa nominal per orang.

Test konteks + LiveView + controller UAT-44 (atasan → HR
sebagian → baris slip tidak kena pajak → terbit cair, struk
sama ditolak, transfer manual tidak masuk slip, run
hapus/kecuali melepas klaim, migrasi rollback + up di atas
data lama): `test/hris/reimbursements_test.exs` +
`test/hris_web/live/reimbursement_live_test.exs` +
`test/hris_web/controllers/reimbursement_receipt_controller_test.exs`.
OI-79–OI-84 (kategori/batas riil, jalur cair + siapa
mencairkan, kebijakan kasbon, bunga, konfirmasi ahli,
HR vs Finance) tetap keputusan Riszkhy/perusahaan.

## Sprint 24 tahap 2 — Kasbon FR-25 (disetujui Riszkhy 30 Des 2026)

Spesifikasi `files/spesifikasi-sprint-24-hris-2026-12-30.md`
FR-25 + default usulan, di atas tahap 1. Permission
`loans.manage` sudah ada tahap 1 (total tetap 45, tidak ada
permission baru). Sprint 24 selesai lokal; belum push/deploy.

- **Konfigurasi batas HR** (`/hr/kasbon`): nominal maks, maks
  kelipatan gaji pokok, tenor maks, masa kerja minimum, maks
  kasbon aktif bersamaan — semua kosong default tampil
  **belum dikonfigurasi** (OI-81 tidak dikarang), terisi →
  pengajuan/persetujuan di atas batas ditolak. Kelipatan gaji
  pokok memakai `basic_salary`; gaji pokok kosong = ditolak
  jujur, bukan memakai upah harian karangan. Tanpa bunga
  (OI-82). Bootstrap baris konfigurasi kosong idempoten tanpa
  tanggal/Tzdata, suntingan HR tidak ditimpa.
- **Pengajuan** (menu gabung **Klaim & Kasbon Saya**
  `/klaim-saya`, bottom nav tetap 6): nominal, alasan wajib
  (hanya `loans.manage` + pemilik, **atasan tidak melihat dan
  tidak punya akses kasbon**), tenor bulan, usulan mulai
  potong periode gajian, simulasi jadwal rata sisa
  pembulatan cicilan terakhir tampil sebelum kirim.
  Harian/probation boleh default. HR input atas nama ditandai
  `input_by_hr`.
- **Persetujuan dua orang**: HR periksa → `loans.manage`
  kedua setujui cair (pemeriksa ≠ penyetuju, anti kasbon
  sendiri), ubah nominal/tenor disetujui beralasan jadwal
  hitung ulang, tolak beralasan, riwayat siapa/kapan/alasan.
- **Kesepakatan tertulis** (PP 36/2021 Pasal 63): ringkasan
  unduhan `/kasbon/:id/kesepakatan` (nominal, tenor, jadwal,
  klausul sisa saat hubungan kerja berakhir, batas 50%),
  karyawan menekan "Saya setuju dipotong" tercatat
  siapa/kapan, unggah tanda tangan opsional jalur dokumen
  FR-11 (validasi magic bytes, IS3 privat, audit sebelum
  byte; metadata tersimpan di kasbon agar akses sesempit
  `loans.manage` + pemilik). Mode wajib konfigurasi: aplikasi
  / tanda tangan / keduanya, default persetujuan aplikasi +
  arsip ringkasan; kecukupan elektronik
  **[konfirmasi HR/ahli]** OI-83.
- **Pencairan manual** tanggal + metode + bukti opsional;
  aktif hanya sesudah cair tercatat, sistem tidak mentransfer
  uang. Batal sebelum cair beralasan, tidak bisa hapus;
  sesudah cair hanya lunas atau dihapuskan berpersetujuan
  kedua beralasan.
- **Cicilan otomatis**: run draf memuat karyawan → baris
  penyesuaian kategori `cicilan_kasbon` pengurang,
  `taxable: false`, label "Cicilan kasbon (ke-n dari tenor)",
  idempoten bertahan generate ulang, satu cicilan tidak masuk
  dua run, sisa berkurang hanya run terbit, run
  batal/hapus/karyawan dikecualikan → cicilan kembali
  menunggu. Pengajuan run terblokir bila cicilan jatuh tempo
  belum masuk slip. Panel karyawan sisa/jadwal/riwayat
  potongan per slip.
- **Batas 50% PP 36/2021 Pasal 65 keras**: flag `pasal63`
  pada penyesuaian (default `potongan_lain` dianggap Pasal 63
  sampai HR menandai lain; cicilan kasbon selalu Pasal 63),
  jumlah potongan Pasal 63 slip (BPJS/PPh 21 tidak dihitung)
  vs 50% bruto komponen upah di luar reimbursement/THR
  **[konfirmasi ahli]** tampil di panel run + slip. Cicilan
  menyusut sampai batas, selisih bergeser periode berikut +
  peringatan slip/panel HR; run tidak bisa diajukan bila
  potongan Pasal 63 non-kasbon saja >50%. Jadwal memanjang →
  status `menunggak_jadwal` + notifikasi HR, tanpa
  denda/bunga.
- **Pelunasan dipercepat**: pembayaran luar slip tercatat
  bukti opsional (ditolak saat cicilan menunggu run draf
  agar tidak dobel potong) atau potong lebih besar run
  berikut; jadwal menyusut dari belakang, sisa nol lunas.
- **Offboarding**: sisa kasbon penanda merah panel detail +
  nominal (nominal hanya layar HR yang juga `loans.manage`),
  pilihan penyelesaian dicatat HR (potong terakhir maks 50%,
  tunai/transfer, jadwal lanjut, dihapuskan persetujuan
  kedua), **tidak** otomatis memotong pesangon/kompensasi.
- **Notifikasi** kategori `kasbon` + pengingat antrean,
  email tanpa nominal/alasan, atasan tidak pernah penerima.
  **Laporan `kasbon`** aktif+sisa, potongan per periode,
  menunggak CSV/XLSX + PDF aktif saja, ekspor teraudit izin
  `reports.export_payroll` + `loans.manage`, tanpa alasan.
  Panel dashboard hitungan antrean/aktif/menunggak/batas 50%
  tanpa nominal per orang.

Test konteks + LiveView + controller UAT-45 (ajukan →
periksa + setujui dua orang → kesepakatan → cair → cicilan 3
periode sisa berkurang saat terbit saja → batas 50% menyusut
+ bergeser + peringatan + menunggak → pelunasan dipercepat →
offboarding berpenanda, migrasi rollback + up di atas data
lama): `test/hris/loans_test.exs` +
`test/hris_web/live/loan_live_test.exs` +
`test/hris_web/controllers/loan_file_controller_test.exs`.
OI-81–OI-84 (kebijakan batas, bunga/biaya, konfirmasi ahli
kesepakatan elektronik + definisi pembayaran upah batas 50%,
pembagian HR vs Finance) tetap keputusan Riszkhy/perusahaan.
