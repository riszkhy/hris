# Deploy HRIS ke Fly.io — persiapan Sprint 8 (belum deploy)

Dokumen ini persiapan teknis go-live. Aplikasi **belum** di-deploy:
nama app, domain, dan semua nilai perusahaan masih placeholder/TBD.
Jangan menjalankan langkah deploy sebelum checklist di bagian akhir
terisi dan Riszkhy menyetujui go-live.

Yang sudah disiapkan di repo (15 Des 2026):

- `Dockerfile` multi-stage (build Elixir 1.18.6/OTP 27.3.4.21 (terpatch CVE-2026-129343) → `mix release`,
  runtime Debian slim, user non-root `nobody`, `PHX_SERVER=true`,
  `PORT=4000`). **Belum pernah di-build** — VM pengembangan tidak
  punya Docker; build pertama terjadi saat `fly deploy` pertama dan
  harus diawasi. `mix release` sendiri sudah terverifikasi jalan
  lokal (MIX_ENV=prod, termasuk `mix assets.deploy`).
- `.dockerignore` (artefak build, test, docs, `.env*` tidak masuk image).
- `fly.toml` template: `primary_region = "sin"`, build dari
  Dockerfile, `release_command = "/app/bin/migrate"`,
  `[http_service]` port internal 4000 + `force_https`, health check
  HTTP `GET /health`.
- `GET /health` (`HrisWeb.HealthController`): publik, tanpa login,
  tanpa data; 200 `{"status":"ok"}` bila database menjawab,
  503 bila tidak. Dikecualikan dari `force_ssl` (`config/prod.exs`)
  supaya health check internal Fly (HTTP) tidak dijawab redirect.
- `Hris.Release.migrate/0` + `rel/overlays/bin/migrate` dan
  `rel/overlays/bin/server` (script standar release Phoenix).
- `.env.example`: daftar semua env produksi, placeholder saja.
- `Hris.DatabaseSSL`: database produksi eksternal (bukan Fly
  Postgres, keputusan Riszkhy 15 Des 2026). Parameter
  `?sslmode=`/`?channel_binding=` di `DATABASE_URL` provider dibuang
  dari URL (Ecto/Postgrex tidak memahaminya; `sslmode=require` saja
  tidak menyalakan TLS) dan diterjemahkan jadi opsi TLS Repo;
  env `DATABASE_SSL=false|true|verify` menang atas petunjuk URL,
  typo raise. Tanpa petunjuk URL dan tanpa env = tanpa TLS.

## Langkah deploy (saat go-live disetujui)

Prasyarat: akun Fly.io milik perusahaan/Riszkhy, `flyctl` terpasang
dan login (`fly auth login`), nama app dan domain diputuskan.

```bash
# 1. Buat app dari fly.toml template (ganti app = "..." dan PHX_HOST
#    di fly.toml dulu; jangan biarkan fly launch menimpa konfigurasi
#    yang sudah disiapkan tanpa memeriksa diff-nya).
fly launch --no-deploy --copy-config

# 2. Database PostgreSQL EKSTERNAL (keputusan Riszkhy: bukan Fly
#    Postgres). URL dari provider ditempel apa adanya sebagai secret;
#    sslmode/channel_binding di URL ditangani Hris.DatabaseSSL.
fly secrets set DATABASE_URL="<url-dari-provider>"

# 3. Secret wajib.
fly secrets set SECRET_KEY_BASE="$(mix phx.gen.secret)"
# TLS database: verify disarankan; true bila sertifikat provider
# tidak terverifikasi CA publik; kosong = ikuti sslmode di URL.
fly secrets set DATABASE_SSL=verify

# 4. Secret perusahaan (nilai dari checklist go-live di bawah).
fly secrets set \
  FACTORY_LAT=... FACTORY_LNG=... FACTORY_RADIUS_M=... \
  R2_ENDPOINT=... R2_BUCKET=hris-selfie \
  R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=... \
  OVERTIME_MONTHLY_CAP_MINUTES=... OVERTIME_RATE_PER_HOUR=... \
  OVERTIME_FLAT_RATE=... OVERTIME_DAILY_FLAT_PER_HOUR=... \
  OVERTIME_HOLIDAY_MULTIPLIER=... \
  BPJS_JKK_EMPLOYER_BP=... \
  MAILGUN_API_KEY=... MAILGUN_DOMAIN=... \
  MAIL_FROM="HRIS <no-reply@domain>"

# 5. Deploy. release_command menjalankan migrasi sebelum trafik pindah.
fly deploy

# 6. Verifikasi: health, log, halaman login.
curl https://<PHX_HOST>/health
fly logs
fly status
```

Setelah deploy pertama: buat akun HR pertama (daftar lewat
`/users/register`, naikkan peran sekali lewat console —
`fly ssh console -C "/app/bin/hris remote"`, perintahnya ada di
README), lalu impor karyawan lewat `/hr/impor-karyawan` (CSV dari
Excel, lihat halaman impor dan dokumen pelatihan).

Email notifikasi (FR-10 Sprint 12): tanpa `MAILGUN_API_KEY` +
`MAILGUN_DOMAIN`, mailer produksi memakai adapter Logger —
notifikasi in-app tetap jalan penuh, email tercatat
`tertunda_prasyarat` di Setting → Audit → "Email notifikasi"
(tidak diklaim terkirim) dan yang umurnya < 7 hari dijadwalkan
ulang otomatis sesudah secret dipasang + deploy ulang.
`MAIL_FROM` (mis. `HRIS <no-reply@domain>`) harus domain yang
terverifikasi di Mailgun; kosong = alamat bawaan. Pengingat
terjadwal notifikasi jalan harian 08.00 Asia/Jakarta (Oban cron);
pengajuan yang sudah menunggu sebelum deploy Sprint 12 tidak
menghasilkan kabar surut, tetapi pengingat antrean akan mengabari
yang umurnya > 2 hari pada jalan harian pertama.

Catatan: `auto_stop_machines = "off"` dan `min_machines_running = 1`
di `fly.toml` disengaja — Oban (rollover cuti, pengingat cut-off
payroll) harus jalan terus, aplikasi tidak boleh tidur. Skala awal
`shared-cpu-1x` 512 MB untuk ~100 karyawan; naikkan bila log
menunjukkan OOM/lambat.

## Backup & restore

Dua lapis, keduanya harus dibuktikan dengan uji restore sebelum
go-live (backup yang belum pernah di-restore bukan backup):

1. **Snapshot Fly Postgres** (otomatis harian, retensi terbatas):
   `fly postgres backup list -a <app>-db` untuk melihat;
   restore ke cluster baru:
   `fly postgres restore <snapshot-id> -a <app>-db-baru`.
2. **`pg_dump` terjadwal ke object storage** (di luar Fly, supaya
   tidak bergantung satu provider), mis. mingguan dari mesin
   operator/CI:

   ```bash
   fly proxy 5433:5432 -a <app>-db &
   pg_dump "postgres://postgres:<password>@localhost:5433/hris" \
     -Fc -f hris-$(date +%F).dump
   # unggah hris-*.dump ke bucket backup (bukan bucket selfie)
   ```

   Password database diambil dari `fly postgres`/`DATABASE_URL`
   secret, tidak ditulis di repo/dokumen.

**Latihan restore (drill) sebelum go-live dan berkala sesudahnya:**
restore dump terakhir ke database kosong lokal/staging
(`pg_restore -d hris_restore hris-*.dump`), jalankan aplikasi
menghadap database itu, periksa jumlah karyawan + satu slip gaji +
satu absensi. Catat tanggal drill dan hasilnya.

Selfie/surat dokter ada di object storage (S3-compatible): aktifkan
versioning bucket bila provider mendukungnya; backup database saja
tidak mengembalikan berkas yang terhapus.

## Rollback

- **Kode:** `fly releases` lalu `fly deploy --image <image-rilis-sebelumnya>`
  (atau `fly releases rollback` bila tersedia di flyctl versi itu).
- **Migrasi:** migrasi yang sudah jalan tidak otomatis mundur.
  `Hris.Release.rollback(Hris.Repo, <versi>)` ada untuk keadaan
  darurat lewat `fly ssh console`, tapi hanya aman bila migrasi
  tersebut memang bisa dibalik tanpa kehilangan data — periksa file
  migrasinya dulu. Utamakan perbaikan maju (fix-forward).
- **Data:** restore snapshot/dump (di atas) ke cluster baru, arahkan
  `DATABASE_URL` ke sana, deploy ulang. Ini kehilangan data sejak
  backup terakhir — keputusan bisnis, bukan keputusan teknis sepihak.

## Checklist go-live — yang harus disuplai Riszkhy/perusahaan

Tidak ada nilai di bawah ini yang boleh dikarang. Aplikasi jalan
tanpa sebagian di antaranya, tapi fitur terkait menampilkan status
"belum dikonfigurasi"/incomplete secara eksplisit sampai diisi.

- [ ] **File Excel karyawan riil** (bentuk kolom + kualitas data)
      untuk diimpor lewat `/hr/impor-karyawan` (Save As CSV UTF-8).
      Riwayat lama (absensi/cuti/payroll) ikut dimigrasi atau mulai
      bersih — keputusan terpisah, belum dibangun.
- [ ] **Koordinat + radius pabrik** (`FACTORY_LAT`, `FACTORY_LNG`,
      `FACTORY_RADIUS_M`, OI-11) + kebijakan GPS lemah.
- [ ] **Jawaban cek sinyal pabrik** (OI-12): menentukan perlu/tidaknya
      antrean offline check-in (UAT-11 bersyarat, belum dibangun).
- [ ] **Object storage IDCloudHost IS3** selfie/surat dokter (OI-13,
      provider diputuskan 19 Des 2026). Langkah Riszkhy sendiri
      (nilai secret tidak lewat chat): (1) buat bucket privat
      terpisah, mis. `hris-selfie`, TANPA ACL public-read — selfie
      dan surat dokter hanya disajikan controller terautentikasi;
      (2) buat access key/secret IS3 untuk bucket itu; (3) pasang
      Fly secrets pola Singharsa `R2_ENDPOINT`, `R2_BUCKET`
      (bucket privat terpisah mis. `hris-selfie`, bukan bucket
      Singharsa; nilai endpoint/key sama dengan Singharsa boleh),
      `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` — lengkap = adapter
      S3 otomatis, region default `auto`, endpoint bare-host
      dinormalisasi `https://`; (4) deploy run baru. Sesudahnya
      wajib uji nyata sebelum diklaim jalan: upload selfie uji →
      baca balik lewat aplikasi → hapus, URL langsung objek harus
      403, banner penyimpanan di Absensi HR hilang, log boot bersih.
      Bila path-style ditolak IS3, ganti `S3_ADDRESSING_STYLE=virtual`
      lalu uji ulang. Sampai secret terpasang, produksi menampilkan
      banner peringatan + log boot dan file bisa hilang saat deploy.
- [ ] **Angka lembur**: batas akumulasi per bulan
      (`OVERTIME_MONTHLY_CAP_MINUTES`, OI-05), tarif per jam, tarif
      flat, flat Harian per jam (OI-09), kelipatan hari libur
      (`OVERTIME_HOLIDAY_MULTIPLIER`, OI-06).
- [ ] **Angka gaji riil per karyawan**: gaji pokok, tunjangan, tarif
      makan/transport per hari hadir, upah harian — diisi HR di
      `/hr/penggajian/konfigurasi-gaji` (kosong = slip tidak dibuat
      dan dilaporkan, bukan diisi angka contoh).
- [ ] **Kelas risiko BPJS JKK perusahaan** (`BPJS_JKK_EMPLOYER_BP`)
      + keputusan BPJS probation/kontrak (OI-08:
      `BPJS_FOR_PROBATION`, `BPJS_FOR_CONTRACT`).
- [ ] **Penanganan PPh 21**: saat ini manual per slip oleh HR
      (mesin TER tidak dibangun) — siapa mengisi, dari hitungan apa.
- [ ] **Akun Fly.io + nama app + domain** (`app` dan `PHX_HOST` di
      `fly.toml`), termasuk siapa pemilik billing-nya.
- [ ] **Akun HR pertama** (email) + daftar akun atasan/karyawan yang
      perlu dikaitkan saat impor (kolom `email` hanya mengaitkan akun
      yang sudah terdaftar).
- [ ] Keputusan TBD lain yang memengaruhi operasi harian: hari kerja
      & shift malam (OI-04), jam non-shift (OI-02), pola rotasi
      (OI-03), hak cuti Harian (OI-09), syarat cuti selain probation
      (OI-10). Sistem berjalan dengan asumsi terdokumentasi di README
      sampai diputuskan.
- [ ] **UAT manual** UAT-01..11 ditandatangani (dokumen UAT di
      `../files/uat-hris-sprint8-2026-12-15.md`), termasuk cek HP
      sungguhan (PWA, GPS, kamera).
- [ ] **Pelatihan HR/atasan/karyawan** terlaksana (outline di
      `../files/pelatihan-hr-hris-2026-12-15.md`).
- [ ] **Uji restore backup** pertama selesai dan tercatat.
