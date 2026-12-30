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

  # Lowongan publik (FR-12 Sprint 14, OI-24): tanpa login, hanya
  # lowongan dibuka dalam rentang tanggal; form lamaran controller
  # POST multipart dengan anti-spam (rate limit + honeypot + waktu
  # isi) dan CSRF pipeline browser. Tidak ada endpoint status
  # lamaran/CV publik.
  scope "/", HrisWeb do
    pipe_through :browser

    get "/lowongan", PublicRecruitmentController, :index
    get "/lowongan/:id", PublicRecruitmentController, :show
    get "/lowongan/:id/lamar", PublicRecruitmentController, :new
    post "/lowongan/:id/lamar", PublicRecruitmentController, :create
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
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.NotificationHooks, :default}
      ] do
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
      # Notifikasi (FR-10 Sprint 12): login wajib, hanya milik sendiri.
      live "/notifikasi", NotificationLive.Index, :index
      # Dokumen Saya (FR-11 Sprint 13): login wajib, hanya dokumen
      # milik sendiri, tanpa upload (upload HR saja).
      live "/dokumen-saya", DokumenSayaLive, :index
      # Dokumen bawahan (FR-11 Sprint 13): login wajib; hanya
      # kontrak + sertifikat bawahan langsung, murni baca (OI-19).
      live "/atasan/dokumen", Atasan.DocumentLive.Index, :index
      # Interview Saya (FR-12 Sprint 14): login wajib; hanya interview
      # yang ditugaskan ke user login, ditegakkan relasi interviewer.
      live "/interview-saya", InterviewSayaLive, :index
      # Appraisal Saya (FR-13 Sprint 15): login wajib, hanya peserta
      # milik akun login, ditegakkan access/2 konteks.
      live "/appraisal-saya", AppraisalSayaLive, :index
      # Pelatihan Saya (FR-14 Sprint 16): login wajib, hanya peserta
      # milik akun login, ditegakkan query konteks.
      live "/pelatihan-saya", PelatihanSayaLive, :index
      # Pelatihan Bawahan (FR-14 Sprint 16): login wajib; hanya
      # peserta bawahan langsung, murni baca, tanpa biaya.
      live "/atasan/pelatihan", Atasan.TrainingLive.Index, :index
      # Onboarding Saya (FR-15 Sprint 17): login wajib, hanya
      # onboarding berjalan diri sendiri + tugas yang ditunjuk.
      live "/onboarding-saya", OnboardingSayaLive, :index
      # Onboarding Bawahan (FR-15 Sprint 17): login wajib; hanya
      # bawahan snapshot yang onboardingnya berjalan.
      live "/atasan/onboarding", Atasan.OnboardingLive.Index, :index
      # Offboarding Saya (FR-16 Sprint 18): login wajib, hanya
      # offboarding berjalan diri sendiri yang dikabari (bukan
      # meninggal) + tugas non-sensitif yang ditunjuk.
      live "/offboarding-saya", OffboardingSayaLive, :index
      # Offboarding Bawahan (FR-16 Sprint 18): login wajib; hanya
      # bawahan snapshot yang offboardingnya berjalan, tanpa
      # jenis/rincian alasan/tugas sensitif.
      live "/atasan/offboarding", Atasan.OffboardingLive.Index, :index
      # Tukar Shift (FR-18 Sprint 20): login wajib; karyawan hanya
      # pengajuan/permintaan/papan departemennya, atasan hanya
      # antrean penilaiannya, ditegakkan konteks ShiftSwaps.
      live "/tukar-shift", TukarShiftLive, :index
      live "/atasan/tukar-shift", Atasan.ShiftSwapLive.Index, :index
      # K3 (FR-19 Sprint 21): login wajib; melapor butuh k3.report
      # (diperiksa konteks), Laporan Saya + CAPA tugas sendiri,
      # atasan ringkasan departemen tanpa pelapor/korban.
      live "/lapor-k3", LaporK3Live, :index
      live "/atasan/k3", Atasan.K3Live.Index, :index
      # Klaim & Kasbon (FR-24/25 Sprint 24): login wajib;
      # karyawan hanya klaim + kasbon sendiri, atasan hanya
      # antrean klaim bawahan snapshot (kasbon atasan tidak ada
      # akses), ditegakkan relasi di konteks.
      live "/klaim-saya", KlaimSayaLive, :index
      live "/atasan/klaim", Atasan.ReimbursementLive.Index, :index
      # Appraisal Bawahan (FR-13 Sprint 15): login wajib; hanya
      # peserta yang dinilai user login + hasil terbit bawahan
      # langsung, ditegakkan access/2 konteks.
      live "/atasan/appraisal", Atasan.AppraisalLive.Index, :index
      live "/atasan/appraisal/:participant_id", Atasan.AppraisalLive.Show, :show
      live "/users/ganti-password", UserLive.ChangePassword, :edit
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    post "/users/update-password", UserSessionController, :update_password

    # Selfie check-in: controller terautentikasi, HR/pemilik saja
    # (diperiksa server-side di SelfieController, bukan static publik).
    get "/absensi/selfie/:id", SelfieController, :show
    # Surat dokter cuti sakit: controller terautentikasi, HR/pemilik saja.
    get "/cuti/surat-dokter/:id", DoctorNoteController, :show
    # Dokumen karyawan (FR-11 Sprint 13): controller terautentikasi,
    # otorisasi per dokumen can_view?/2 (OI-19) + audit sebelum kirim.
    get "/dokumen/:id", DocumentController, :show
    # Lampiran K3 (FR-19 Sprint 21): controller terautentikasi,
    # foto hanya k3.manage + investigator + audit sebelum kirim.
    get "/k3/lampiran/:id", K3AttachmentController, :show
    # Bukti klaim reimbursement (FR-24): controller terautentikasi,
    # otorisasi access/2 (pemilik/atasan penyetuju/manage) + audit
    # sebelum kirim.
    get "/klaim/:id/bukti", ReimbursementReceiptController, :receipt
    get "/klaim/:id/bukti-transfer", ReimbursementReceiptController, :proof
    # Berkas kasbon (FR-25): controller terautentikasi, otorisasi
    # access/2 (pemilik/loans.manage, atasan tidak pernah) +
    # audit sebelum kirim.
    get "/kasbon/:id/kesepakatan", LoanFileController, :agreement
    get "/kasbon/:id/tanda-tangan", LoanFileController, :signature
    get "/kasbon/:id/bukti-cair", LoanFileController, :disbursement_proof
    get "/kasbon/:id/bukti-bayar/:repayment_id", LoanFileController, :repayment_proof
    # CV pelamar (FR-12 Sprint 14): controller terautentikasi,
    # recruitment.view/manage atau interviewer ditugaskan; audit
    # sebelum kirim. Di scope login (bukan izin HR) agar interviewer
    # tanpa izin rekrutmen tetap bisa membuka CV tugasnya.
    get "/hr/rekrutmen/lamaran/:id/cv", Hr.RecruitmentCvController, :show
  end

  ## Area modul HR (Sprint 10 RBAC): setiap halaman di live_session
  ## sendiri dengan izin modulnya, ditegakkan server-side on_mount
  ## {:require_permission, ...}. System Admin selalu lolos; HR dan
  ## role custom sesuai matriks izinnya.

  scope "/hr", HrisWeb.Hr do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_dashboard,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "dashboard.view"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/", DashboardLive.Index, :index
    end

    live_session :require_employees_create,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "employees.create"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/karyawan/baru", EmployeeLive.Form, :new
    end

    live_session :require_employees_update,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "employees.update"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/karyawan/:id/edit", EmployeeLive.Form, :edit
    end

    live_session :require_employees_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "employees.view"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/karyawan", EmployeeLive.Index, :index
      live "/karyawan/:id", EmployeeLive.Show, :show
    end

    live_session :require_departments,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "departments.manage"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/departemen", DepartmentLive.Index, :index
      live "/jabatan", PositionLive.Index, :index
    end

    live_session :require_shifts,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "shifts.manage"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/shift", ShiftLive.Index, :index
    end

    live_session :require_schedules,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "schedules.manage"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/jadwal", ScheduleLive.Index, :index
    end

    live_session :require_attendance_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "attendance.view"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/absensi", AttendanceLive.Index, :index
    end

    live_session :require_overtime_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "overtime.view"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/lembur", OvertimeLive.Index, :index
    end

    live_session :require_daily21,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "daily21.view"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/harian-21", DailyMonitoringLive.Index, :index
    end

    live_session :require_leave_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "leave.view"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/cuti", LeaveLive.Index, :index
    end

    live_session :require_salary_config,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "salary_config.manage"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/penggajian/konfigurasi-gaji", PayrollLive.SalaryConfig, :index
    end

    # Sprint 23 FR-23: Rekap BPJS payroll.view ATAU payroll.manage
    # (rincian per karyawan setara slip; pemeriksa approve-only
    # tidak masuk). Sebelum /penggajian/:id agar "rekap-bpjs"
    # tidak tertangkap sebagai id run.
    live_session :require_bpjs_recap_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["payroll.view", "payroll.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/penggajian/rekap-bpjs", BpjsRecapLive.Index, :index
    end

    # Sprint 22 FR-20: payroll.view ATAU payroll.approve (pemeriksa
    # tanpa payroll.view hanya melihat snapshot total + perbandingan
    # di detail run, rincian slip tetap gate payroll.view di layar).
    live_session :require_payroll_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["payroll.view", "payroll.approve"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/penggajian", PayrollLive.Index, :index
      live "/penggajian/tarif-lembur", PayrollLive.OvertimeRates, :index
      # Sprint 23 FR-22: THR sebelum /penggajian/:id agar "thr"
      # tidak tertangkap sebagai id run payroll.
      live "/penggajian/thr", ThrLive.Index, :index
      live "/penggajian/thr/:id", ThrLive.Show, :show
      live "/penggajian/:id", PayrollLive.Show, :show
    end

    # Dokumen karyawan per karyawan (FR-11 Sprint 13): documents.view
    # atau documents.manage (manage mengimplikasikan baca); pemegang
    # izin dokumen tanpa employees.view tetap bisa membuka langsung.
    live_session :require_documents_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["documents.view", "documents.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/karyawan/:id/dokumen", EmployeeDocumentLive.Index, :index
    end

    # Rekrutmen (FR-12 Sprint 14): recruitment.view atau
    # recruitment.manage (manage mengimplikasikan baca); mutasi
    # diperiksa manage di context.
    live_session :require_recruitment_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["recruitment.view", "recruitment.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/rekrutmen", RecruitmentLive.Index, :index
      live "/rekrutmen/:id", RecruitmentLive.Show, :show
      live "/rekrutmen/lamaran/:id", RecruitmentLive.ApplicationShow, :show
    end

    # Appraisal HR (FR-13 Sprint 15): appraisal.view atau
    # appraisal.manage (manage mengimplikasikan baca); mutasi
    # diperiksa manage di context. Nilai hanya di layar ini +
    # laporan reports.export_appraisal.
    live_session :require_appraisal_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["appraisal.view", "appraisal.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/appraisal", AppraisalLive.Index, :index
      live "/appraisal/template", AppraisalLive.Templates, :index
      live "/appraisal/:id", AppraisalLive.Show, :show
      live "/appraisal/:id/peserta/:participant_id", AppraisalLive.ParticipantShow, :show
    end

    # Pelatihan HR (FR-14 Sprint 16): training.view atau
    # training.manage (manage mengimplikasikan baca); mutasi
    # diperiksa manage di context. Biaya hanya di layar ini +
    # laporan reports.export + training.view.
    live_session :require_training_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["training.view", "training.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/pelatihan", TrainingLive.Index, :index
      live "/pelatihan/kepatuhan", TrainingLive.Compliance, :index
      live "/pelatihan/katalog/baru", TrainingLive.CatalogForm, :new
      live "/pelatihan/katalog/:id", TrainingLive.CatalogShow, :show
      live "/pelatihan/katalog/:id/edit", TrainingLive.CatalogForm, :edit
      live "/pelatihan/sesi/baru", TrainingLive.SessionForm, :new
      live "/pelatihan/sesi/:id", TrainingLive.SessionShow, :show
      live "/pelatihan/sesi/:id/edit", TrainingLive.SessionForm, :edit
    end

    # Onboarding HR (FR-15 Sprint 17): onboarding.view atau
    # onboarding.manage (manage mengimplikasikan baca); template
    # khusus manage diperiksa di mount, mutasi di context.
    live_session :require_onboarding_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["onboarding.view", "onboarding.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/onboarding", OnboardingLive.Index, :index
      live "/onboarding/template", OnboardingLive.Templates, :index
    end

    # Detail onboarding: otorisasi matriks §7.3 di mount
    # (view/manage, diri sendiri, atasan snapshot, penunjuk akun)
    # supaya penunjuk/buddy tanpa permission modul tetap bisa
    # membuka tugasnya; tanpa hak ditolak server-side. Didefinisikan
    # sesudah /onboarding/template agar "template" tidak tertangkap
    # sebagai :id.
    live_session :onboarding_detail,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/onboarding/:id", OnboardingLive.Show, :show
    end

    # Offboarding HR (FR-16 Sprint 18): offboarding.view atau
    # offboarding.manage (manage mengimplikasikan baca + rincian
    # alasan); template khusus manage diperiksa di mount, mutasi
    # di context.
    live_session :require_offboarding_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["offboarding.view", "offboarding.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/offboarding", OffboardingLive.Index, :index
      live "/offboarding/template", OffboardingLive.Templates, :index
    end

    # Detail offboarding: otorisasi matriks §10.3 di mount
    # (view/manage, diri sendiri yang dikabari, atasan snapshot,
    # penunjuk akun) supaya atasan/penunjuk tanpa permission
    # modul tetap bisa membuka tugasnya; tanpa hak ditolak
    # server-side. Sesudah /offboarding/template agar "template"
    # tidak tertangkap sebagai :id.
    live_session :offboarding_detail,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/offboarding/:id", OffboardingLive.Show, :show
    end

    # Tukar Shift HR (FR-18 Sprint 20): shift_swaps.view atau
    # shift_swaps.manage (manage mengimplikasikan baca + batalkan
    # + nilai slot HR tanpa atasan); mutasi di context.
    live_session :require_shift_swaps_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["shift_swaps.view", "shift_swaps.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/tukar-shift", ShiftSwapLive.Index, :index
    end

    # K3 HR (FR-19 Sprint 21): k3.view atau k3.manage (manage
    # mengimplikasikan baca + rincian); statistik sebelum :id agar
    # "statistik" tidak tertangkap sebagai id; mutasi di context.
    live_session :require_k3_view,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, ["k3.view", "k3.manage"]}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/k3", K3Live.Index, :index
      live "/k3/statistik", K3Live.Statistics, :index
      live "/k3/:id", K3Live.Show, :show
    end

    # Reimbursement HR (FR-24 Sprint 24): reimbursement.manage.
    live_session :require_reimbursement_manage,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "reimbursement.manage"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/reimbursement", ReimbursementLive.Index, :index
    end

    # Kasbon HR/Finance (FR-25 Sprint 24): loans.manage.
    live_session :require_loans_manage,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "loans.manage"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/kasbon", LoanLive.Index, :index
    end

    live_session :require_employees_import,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, {:require_permission, "employees.import"}},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/impor-karyawan", EmployeeImportLive.Index, :index
    end

    # Rute lama /hr/peran -> Setting Pengguna (Sprint 10).
    live_session :peran_redirect,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/peran", RoleLive.Index, :index
    end
  end

  # Unduhan template CSV impor: controller, plug izin server-side.
  # Unduhan laporan (Sprint 11): controller, permission export
  # diperiksa per laporan di controller (payroll terpisah).
  scope "/hr", HrisWeb.Hr do
    pipe_through [:browser, :require_authenticated_user]

    get "/impor-karyawan/template", EmployeeImportController, :template
    get "/penggajian/template-impor-pajak", TaxImportController, :template
    # Bukti bayar rekap BPJS privat (FR-23): izin payroll.view/
    # manage + audit sebelum kirim di controller.
    get "/penggajian/rekap-bpjs/bukti/:id", BpjsProofController, :show
    get "/laporan/:report", ReportExportController, :download
  end

  ## Setting (Sprint 10): khusus System Admin, handle semua menu.
  scope "/", HrisWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_system_admin,
      on_mount: [
        {HrisWeb.UserAuth, :require_authenticated},
        {HrisWeb.UserAuth, :require_system_admin},
        {HrisWeb.NotificationHooks, :default}
      ] do
      live "/setting", SettingLive.Index, :pengguna
      live "/setting/pengguna", SettingLive.Index, :pengguna
      live "/setting/peran", SettingLive.Index, :peran
      live "/setting/audit", SettingLive.Index, :audit
    end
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
