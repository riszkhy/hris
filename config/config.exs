# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :hris, :scopes,
  user: [
    default: true,
    module: Hris.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: Hris.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

# Rate limiting login/registrasi (audit keamanan 19 Des 2026)
config :hris, Hris.RateLimiter, enabled: true

config :hris,
  ecto_repos: [Hris.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :hris, HrisWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: HrisWeb.ErrorHTML, json: HrisWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Hris.PubSub,
  live_view: [signing_salt: "stM6kiVP"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :hris, Hris.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  hris: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  hris: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Database zona waktu (tzdata) untuk jadwal Cron Oban Asia/Jakarta di
# bawah. Autoupdate dimatikan: data zona waktu ikut release, aplikasi
# produksi tidak mengunduh apa pun saat boot.
config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase
config :tzdata, :autoupdate, :disabled

# Configure Oban for background jobs (payroll cut-off reminders,
# leave carryover expiry, overtime cap checks — SRS §8/§9).
# Cuti (FR-06): rollover saldo 1 Jan dan kedaluwarsa bawaan 1 Jul.
# Payroll (FR-07): pengingat cut-off tiap tanggal 21 pukul 08.00
# (awal jendela koreksi 21–25). Semua zona waktu Asia/Jakarta.
# Notifikasi (FR-10 Sprint 12): antrean `notifications` terpisah
# supaya email tidak mengantre di belakang job lain; pengingat
# terjadwal harian 08.00 (kontrak/probation/carryover/Harian 21/
# antrean approval/email tertunda/retensi).
config :hris, Oban,
  repo: Hris.Repo,
  queues: [default: 10, notifications: 5],
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       {"0 1 1 1 *", Hris.Leave.Workers.Carryover, args: %{"action" => "rollover"}},
       {"0 1 1 7 *", Hris.Leave.Workers.Carryover, args: %{"action" => "expire"}},
       {"0 8 21 * *", Hris.Payroll.Workers.CutoffReminder},
       {"0 8 * * *", Hris.Notifications.Workers.Reminders}
     ],
     timezone: "Asia/Jakarta"}
  ]

# Tukar shift (FR-18 Sprint 20, default OI-53/OI-56 disetujui
# 23 Des 2026): ajukan maks 24 jam sebelum shift paling awal,
# paling jauh 60 hari, belum tuntas 12 jam sebelum shift
# kedaluwarsa, jeda istirahat < 8 jam tolak keras dan 8-<11 jam
# peringatan konfirmasi atasan, maks 3 tawaran terbuka/karyawan.
config :hris, :shift_swaps,
  submit_lead_hours: 24,
  max_ahead_days: 60,
  expire_lead_hours: 12,
  rest_hard_hours: 8,
  rest_warn_hours: 11,
  max_open_offers: 3

# Absensi (FR-03): koordinat/radius pabrik masih TBD (OI-11) — diisi
# dari env FACTORY_LAT/FACTORY_LNG/FACTORY_RADIUS_M di runtime.exs.
# Tanpa konfigurasi, GPS dicatat dengan status not_configured.
config :hris, :factory, lat: nil, lng: nil, radius_m: nil

# Selfie check-in (FR-03): produksi object storage S3-compatible
# (provider TBD OI-13); adapter lokal hanya dev/test. Dipilih lewat
# env R2_* (pola Singharsa; S3_* lama tetap didukung) di runtime.exs.
config :hris, :selfie_storage,
  adapter: Hris.Attendance.Storage.Local,
  local_dir: "priv/uploads/selfies"

# Lembur (FR-05): angka batas akumulasi/tarif/kelipatan masih TBD
# (OI-05/OI-06/OI-09) — konfigurasi kosong tidak menegakkan apa-apa.
# Batas akumulasi + tarif diisi dari env di runtime.exs
# (OVERTIME_MONTHLY_CAP_MINUTES, OVERTIME_RATE_PER_HOUR,
# OVERTIME_FLAT_RATE, OVERTIME_DAILY_FLAT_PER_HOUR,
# OVERTIME_HOLIDAY_MULTIPLIER); dibaca payroll Sprint 7.
config :hris, :overtime,
  monthly_cap_minutes: nil,
  rate_per_hour: nil,
  flat_rate: nil,
  daily_flat_per_hour: nil,
  holiday_multiplier: nil

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

# Payroll (FR-07): tarif BPJS referensi standar (basis poin, 100 = 1%)
# — terkonfigurasi, BUKAN keputusan perusahaan. JKK 0,24% adalah
# kelas risiko terendah; sesuaikan dengan kelas risiko perusahaan
# (env BPJS_JKK_EMPLOYER_BP). Batas upah Kesehatan Rp 12.000.000,
# JP Rp 10.547.400 (referensi, perbarui bila berubah).
# Toggle BPJS probation/kontrak (OI-08 belum diputuskan): default
# referensi true, dapat dimatikan lewat env BPJS_FOR_PROBATION /
# BPJS_FOR_CONTRACT di runtime.exs.
config :hris, :payroll,
  bpjs: %{
    kesehatan_employee_bp: 100,
    kesehatan_employer_bp: 400,
    kesehatan_wage_cap: 12_000_000,
    jht_employee_bp: 200,
    jht_employer_bp: 370,
    jp_employee_bp: 100,
    jp_employer_bp: 200,
    jp_wage_cap: 10_547_400,
    jkk_employer_bp: 24,
    jkm_employer_bp: 30
  },
  bpjs_for_probation: true,
  bpjs_for_contract: true,
  # Sprint 19 FR-17 §5.5: tarif PPh 21 x120% tanpa NPWP/NIK valid
  # mati secara default sampai konfirmasi konsultan pajak; slip
  # hanya memberi peringatan. Env PPH21_NO_NPWP_SURCHARGE_ENABLED.
  pph21_no_npwp_surcharge_enabled: false
