defmodule HrisWeb.Router do
  use HrisWeb, :router

  import HrisWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {HrisWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Berkas PWA publik tanpa sesi/CSRF: protect_from_forgery di pipeline
  # browser menolak GET /sw.js sebagai cross-origin JS (403 di live,
  # ketahuan UAT 16 Des 2026), sehingga service worker tidak pernah
  # terdaftar. Isinya statis tanpa data user, aman tanpa CSRF.
  pipeline :pwa do
    plug :accepts, ["html", "json"]
    plug :put_secure_browser_headers
  end

  scope "/", HrisWeb do
    pipe_through :browser

    get "/", PageController, :home
  end

  # PWA (FR-08): manifest/service worker/halaman offline, publik tanpa
  # data user; header cache diatur PwaController.
  scope "/", HrisWeb do
    pipe_through :pwa

    get "/manifest.webmanifest", PwaController, :manifest
    get "/sw.js", PwaController, :service_worker
    get "/offline", PwaController, :offline
  end

  # Health check Fly.io (Sprint 8): publik, tanpa login, tanpa data.
  scope "/", HrisWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:hris, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: HrisWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  scope "/", HrisWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{HrisWeb.UserAuth, :require_authenticated}] do
      # Shift Saya (FR-02): login wajib, karyawan hanya melihat jadwalnya
      # sendiri; semua peran boleh membuka halaman ini.
      live "/shift-saya", ShiftSayaLive, :index
      # Absensi Saya (FR-03/FR-04): login wajib, hanya absensi sendiri.
      live "/absensi-saya", AbsensiSayaLive, :index
      # Lembur Saya (FR-05): login wajib, hanya pengajuan sendiri.
      live "/lembur-saya", LemburSayaLive, :index
      # Antrean lembur tahap 1 (FR-05): login wajib; yang tampil hanya
      # bawahan langsung user login, ditegakkan relasi atasan di context.
      live "/atasan/lembur", Atasan.OvertimeLive.Index, :index
      # Cuti Saya (FR-06): login wajib, hanya saldo/pengajuan sendiri.
      live "/cuti-saya", CutiSayaLive, :index
      # Sisi karyawan lengkap (FR-08): login wajib, hanya data sendiri.
      live "/beranda-saya", BerandaSayaLive, :index
      live "/profil-saya", ProfilSayaLive, :index
      live "/slip-gaji-saya", SlipGajiSayaLive, :index
      # Antrean cuti tahap 1 (FR-06): login wajib; hanya bawahan
      # langsung user login, ditegakkan relasi atasan di context.
      live "/atasan/cuti", Atasan.LeaveLive.Index, :index
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    post "/users/update-password", UserSessionController, :update_password

    # Selfie check-in: controller terautentikasi, HR/pemilik saja
    # (diperiksa server-side di SelfieController, bukan static publik).
    get "/absensi/selfie/:id", SelfieController, :show
    # Surat dokter cuti sakit: controller terautentikasi, HR/pemilik saja.
    get "/cuti/surat-dokter/:id", DoctorNoteController, :show
  end

  ## HR area (FR-01 s.d. FR-07) — login required, and role must be "hr".
  ## Enforced server-side via on_mount :require_hr, not just hidden links.

  scope "/hr", HrisWeb.Hr do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_hr,
      on_mount: [{HrisWeb.UserAuth, :require_authenticated}, {HrisWeb.UserAuth, :require_hr}] do
      # Dashboard HR (Sprint 9): KPI data asli, require_hr server-side.
      live "/", DashboardLive.Index, :index
      live "/karyawan", EmployeeLive.Index, :index
      live "/karyawan/baru", EmployeeLive.Form, :new
      live "/karyawan/:id", EmployeeLive.Show, :show
      live "/karyawan/:id/edit", EmployeeLive.Form, :edit
      live "/departemen", DepartmentLive.Index, :index
      live "/jabatan", PositionLive.Index, :index
      live "/peran", RoleLive.Index, :index
      live "/shift", ShiftLive.Index, :index
      live "/jadwal", ScheduleLive.Index, :index
      live "/absensi", AttendanceLive.Index, :index
      live "/lembur", OvertimeLive.Index, :index
      live "/harian-21", DailyMonitoringLive.Index, :index
      live "/cuti", LeaveLive.Index, :index
      # Payroll (FR-07): HR saja, ditegakkan require_hr server-side.
      live "/penggajian", PayrollLive.Index, :index
      live "/penggajian/konfigurasi-gaji", PayrollLive.SalaryConfig, :index
      live "/penggajian/:id", PayrollLive.Show, :show
      # Impor karyawan CSV (Sprint 8): HR saja, require_hr server-side.
      live "/impor-karyawan", EmployeeImportLive.Index, :index
    end
  end

  # Unduhan template CSV impor: controller di area HR, ditegakkan plug
  # :require_hr_user server-side (bukan hanya link disembunyikan).
  scope "/hr", HrisWeb.Hr do
    pipe_through [:browser, :require_authenticated_user, :require_hr_user]

    get "/impor-karyawan/template", EmployeeImportController, :template
  end

  scope "/", HrisWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{HrisWeb.UserAuth, :mount_current_scope}] do
      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
