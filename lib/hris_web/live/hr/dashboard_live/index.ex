defmodule HrisWeb.Hr.DashboardLive.Index do
  @moduledoc """
  Dashboard HR (Sprint 9): kartu KPI dari data asli lewat
  `Hris.Dashboard.summary/1`. Rute /hr butuh izin dashboard.view
  yang sama dengan halaman HR lain, jadi karyawan/atasan ditolak
  server-side.
  """
  use HrisWeb, :live_view

  alias Hris.Dashboard
  alias Hris.Documents

  @impl true
  def mount(_params, _session, socket) do
    summary = Dashboard.summary()
    user = socket.assigns.current_scope.user

    # Panel dokumen (Sprint 13) hanya pemegang documents.view:
    # dashboard berizin dashboard.view, panel tidak membocorkan
    # nama karyawan ke pemegang dashboard tanpa izin dokumen.
    documents_panel =
      if Hris.Authorization.can?(user, "documents.view") do
        %{
          expiring: Documents.expiring(summary.today, 30),
          incomplete: Documents.incomplete_employees()
        }
      end

    # Panel rekrutmen (Sprint 14) hanya pemegang recruitment.view
    # atau recruitment.manage.
    recruitment_panel =
      if Hris.Recruitment.can_view?(user) or Hris.Recruitment.can_manage?(user) do
        Hris.Recruitment.dashboard_panel()
      end

    # Panel appraisal (Sprint 15) hanya pemegang appraisal.view/
    # manage dan hanya bila ada siklus berjalan/kalibrasi; progres
    # hitungan saja, tanpa nilai di dashboard.
    appraisal_panel =
      if Hris.Appraisal.can_view?(user) do
        Hris.Appraisal.dashboard_panel(summary.today)
      end

    # Panel pelatihan (Sprint 16) hanya pemegang training.view/
    # manage; tanpa biaya dan tanpa nilai.
    training_panel =
      if Hris.Training.can_view?(user) do
        Hris.Training.dashboard_panel(summary.today)
      end

    # Panel onboarding (Sprint 17) hanya pemegang onboarding.view/
    # manage; nama + progres + tautan pola antrean HR lain.
    onboarding_panel =
      if Hris.Onboarding.can_view?(user) do
        Hris.Onboarding.dashboard_panel(summary.today)
      end

    # Panel offboarding (Sprint 18) hanya pemegang
    # offboarding.view/manage; tanpa jenis keluar di panel,
    # akun belum dinonaktifkan ditandai.
    offboarding_panel =
      if Hris.Offboarding.can_view?(user) do
        Hris.Offboarding.dashboard_panel(summary.today)
      end

    # Panel tukar shift (Sprint 20) hanya pemegang
    # shift_swaps.view/manage: menunggu atasan > 2x24 jam +
    # disetujui 7 hari ke depan.
    shift_swap_panel =
      if Hris.ShiftSwaps.can_view_permission?(user) do
        Hris.ShiftSwaps.dashboard_panel(summary.today)
      end

    # Panel K3 (Sprint 21) hanya pemegang k3.view/manage: belum
    # ditriase, keparahan berat terbuka, CAPA lewat tenggat, hari
    # tanpa kecelakaan berdasarkan laporan tercatat.
    k3_panel =
      if Hris.Safety.can_view?(user) do
        Hris.Safety.dashboard_panel(summary.today)
      end

    # Panel payroll P0 (Sprint 22 FR-20): tarif kosong terdampak +
    # run menunggu persetujuan (payroll.view), kelengkapan pajak
    # ringkas tanpa nama (payroll.tax), koreksi melewati SLA
    # (attendance.view).
    payroll_panel =
      if Hris.Authorization.can?(user, "payroll.view") or
           Hris.Authorization.can?(user, "payroll.approve") do
        Hris.Payroll.dashboard_panel(summary.today)
      end

    # Panel cuti khusus (Sprint 23 FR-21): bukti menyusul, hanya
    # pemegang leave.view (jenis persis hanya untuk HR cuti).
    leave_panel =
      if Hris.Authorization.can?(user, "leave.view") do
        %{pending_evidence: Hris.Leave.list_pending_evidence()}
      end

    # Panel rekap BPJS (Sprint 23 FR-23): run terbit belum dibayar
    # per lembaga + umur sejak payday, hanya payroll.view/manage
    # (memuat total iuran).
    bpjs_panel =
      if Hris.Bpjs.can_view?(user) do
        Hris.Bpjs.dashboard_panel(summary.today)
      end

    # Panel THR (Sprint 23 FR-22): mendekati hari raya belum
    # terbit + menunggu persetujuan + terbit belum terbayar,
    # hanya payroll.view/approve/manage (tanpa nominal per karyawan).
    thr_panel =
      if Hris.Thr.can_view?(user) do
        Hris.Thr.dashboard_panel(summary.today)
      end

    # Panel reimbursement (Sprint 24 FR-24): hitungan antrean +
    # belum cair, hanya reimbursement.manage, tanpa nominal.
    reimbursement_panel =
      if Hris.Reimbursements.can_manage?(user) do
        Hris.Reimbursements.dashboard_panel()
      end

    # Panel kasbon (Sprint 24 FR-25): hitungan antrean/aktif/
    # menunggak/batas 50%, hanya loans.manage, tanpa nominal
    # per orang.
    loan_panel =
      if Hris.Loans.can_manage?(user) do
        Hris.Loans.dashboard_panel()
      end

    tax_panel? = Hris.Authorization.can?(user, "payroll.tax")

    correction_panel =
      if Hris.Authorization.can?(user, "attendance.view") do
        Hris.Attendance.correction_queue_summary()
      end

    {:ok,
     socket
     |> assign(:summary, summary)
     |> assign(:documents_panel, documents_panel)
     |> assign(:recruitment_panel, recruitment_panel)
     |> assign(:appraisal_panel, appraisal_panel)
     |> assign(:training_panel, training_panel)
     |> assign(:onboarding_panel, onboarding_panel)
     |> assign(:offboarding_panel, offboarding_panel)
     |> assign(:shift_swap_panel, shift_swap_panel)
     |> assign(:k3_panel, k3_panel)
     |> assign(:payroll_panel, payroll_panel)
     |> assign(:bpjs_panel, bpjs_panel)
     |> assign(:thr_panel, thr_panel)
     |> assign(:leave_panel, leave_panel)
     |> assign(:reimbursement_panel, reimbursement_panel)
     |> assign(:loan_panel, loan_panel)
     |> assign(:tax_panel?, tax_panel?)
     |> assign(:correction_panel, correction_panel)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr">
      <.header>
        Dashboard HR
        <:subtitle>
          Ringkasan hari ini ({Calendar.strftime(@summary.today, "%d %b %Y")}, WIB)
        </:subtitle>
      </.header>

      <div class="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <.kpi_card
          id="kpi-karyawan-aktif"
          label="Karyawan aktif"
          value={@summary.active_employees}
          icon="hero-users"
          navigate={~p"/hr/karyawan"}
        />
        <.kpi_card
          id="kpi-hadir-hari-ini"
          label="Hadir hari ini"
          value={@summary.present_today}
          icon="hero-clipboard-document-check"
          navigate={~p"/hr/absensi"}
        />
        <.kpi_card
          id="kpi-terlambat-hari-ini"
          label="Terlambat hari ini"
          value={@summary.late_today}
          icon="hero-clock"
          navigate={~p"/hr/absensi"}
        />
        <.kpi_card
          id="kpi-antrean-persetujuan"
          label="Antrean persetujuan"
          value={@summary.pending_total}
          icon="hero-inbox-arrow-down"
          navigate={~p"/hr/lembur"}
        />
      </div>

      <div class="grid gap-4 lg:grid-cols-2">
        <section id="dashboard-antrean" class="rounded-box bg-base-200/60 p-4">
          <h2 class="pb-2 font-semibold">Menunggu keputusan HR</h2>
          <ul class="space-y-1 text-sm">
            <li>
              <.link
                navigate={~p"/hr/lembur"}
                class="flex min-h-11 items-center justify-between hover:underline"
              >
                <span>Lembur menunggu HR</span>
                <span class="badge badge-warning">{@summary.pending_overtime}</span>
              </.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/cuti"}
                class="flex min-h-11 items-center justify-between hover:underline"
              >
                <span>Cuti menunggu HR</span>
                <span class="badge badge-warning">{@summary.pending_leave}</span>
              </.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/absensi"}
                class="flex min-h-11 items-center justify-between hover:underline"
              >
                <span>Koreksi absensi diajukan</span>
                <span class="badge badge-warning">{@summary.pending_corrections}</span>
              </.link>
            </li>
          </ul>
        </section>

        <section id="dashboard-harian-21" class="rounded-box bg-base-200/60 p-4">
          <h2 class="pb-2 font-semibold">Pemantauan Harian 21 hari</h2>
          <ul class="space-y-1 text-sm">
            <li class="flex min-h-11 items-center justify-between">
              <span>Mendekati batas (≥17 hari)</span>
              <span class="badge badge-warning badge-outline">{@summary.daily_approaching}</span>
            </li>
            <li class="flex min-h-11 items-center justify-between">
              <span>Melewati batas / risiko konversi PKWTT</span>
              <span class="badge badge-error">{@summary.daily_over}</span>
            </li>
          </ul>
          <.link navigate={~p"/hr/harian-21"} class="btn btn-primary btn-soft mt-2 min-h-11">
            Buka panel Harian 21
          </.link>
        </section>
      </div>

      <section
        :if={@documents_panel}
        id="dashboard-dokumen"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">Dokumen Karyawan</h2>
        <div class="grid gap-4 lg:grid-cols-2">
          <div>
            <h3 class="text-sm font-medium">
              Mau kedaluwarsa ≤30 hari
              <span class="badge badge-warning">{length(@documents_panel.expiring)}</span>
            </h3>
            <p
              :if={@documents_panel.expiring == []}
              id="dashboard-dokumen-kedaluwarsa-kosong"
              class="mt-1 text-sm"
            >
              Tidak ada dokumen kedaluwarsa dalam 30 hari.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={document <- Enum.take(@documents_panel.expiring, 5)}>
                <.link
                  navigate={~p"/hr/karyawan/#{document.employee_id}/dokumen"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium">{document.employee.name}</span>
                  <span>{Documents.document_label(document)}</span>
                  <span class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                    {Calendar.strftime(document.expires_on, "%d/%m/%Y")} · {Date.diff(
                      document.expires_on,
                      @summary.today
                    )} hari lagi
                  </span>
                </.link>
              </li>
            </ul>
          </div>
          <div>
            <h3 class="text-sm font-medium">
              Dokumen wajib belum lengkap
              <span class="badge badge-warning">{length(@documents_panel.incomplete)}</span>
            </h3>
            <p
              :if={@documents_panel.incomplete == []}
              id="dashboard-dokumen-lengkap"
              class="mt-1 text-sm"
            >
              Semua dokumen wajib lengkap.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={entry <- Enum.take(@documents_panel.incomplete, 5)}>
                <.link
                  navigate={~p"/hr/karyawan/#{entry.employee.id}/dokumen"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium">{entry.employee.name}</span>
                  <span>
                    kurang {Enum.map_join(entry.missing, ", ", &Documents.kind_label/1)}
                  </span>
                </.link>
              </li>
            </ul>
          </div>
        </div>
      </section>
      <section
        :if={@recruitment_panel}
        id="dashboard-rekrutmen"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">Rekrutmen</h2>
        <ul class="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
          <li>
            <.link
              navigate={~p"/hr/rekrutmen"}
              class="flex min-h-11 items-center gap-2 hover:underline"
            >
              <span class="badge badge-primary">{@recruitment_panel.open_openings}</span>
              lowongan dibuka
            </.link>
          </li>
          <li>
            <.link
              navigate={~p"/hr/rekrutmen"}
              class="flex min-h-11 items-center gap-2 hover:underline"
            >
              <span class="badge badge-warning">{@recruitment_panel.stale_lamar}</span>
              lamaran tahap Lamar &gt;7 hari
            </.link>
          </li>
          <li>
            <.link
              navigate={~p"/hr/rekrutmen"}
              class="flex min-h-11 items-center gap-2 hover:underline"
            >
              <span class="badge badge-warning">{@recruitment_panel.overdue_interviews}</span>
              interview lewat jadwal tanpa catatan
            </.link>
          </li>
          <li>
            <.link
              navigate={~p"/hr/rekrutmen"}
              class="flex min-h-11 items-center gap-2 hover:underline"
            >
              <span class="badge badge-warning">{@recruitment_panel.expired_offers}</span>
              offer lewat masa berlaku
            </.link>
          </li>
        </ul>
      </section>
      <section
        :if={@appraisal_panel}
        id="dashboard-appraisal"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">
          Appraisal — {@appraisal_panel.cycle.name}
          <span class="badge badge-sm">{Hris.Appraisal.Cycle.status_label(
            @appraisal_panel.cycle.status
          )}</span>
        </h2>
        <ul class="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
          <li>
            <.link
              navigate={~p"/hr/appraisal/#{@appraisal_panel.cycle.id}"}
              class="flex min-h-11 items-center gap-2 hover:underline"
            >
              <span class="badge badge-primary">{@appraisal_panel.progress.total}</span> peserta
            </.link>
          </li>
          <li class="flex min-h-11 items-center gap-2">
            <span class="badge badge-info">{@appraisal_panel.progress.goals_approved}</span>
            goals disetujui ({@appraisal_panel.progress.percent.(:goals_approved)}%)
          </li>
          <li class="flex min-h-11 items-center gap-2">
            <span class="badge badge-info">{@appraisal_panel.progress.supervisor_done}</span>
            penilaian atasan terkirim ({@appraisal_panel.progress.percent.(:supervisor_done)}%)
          </li>
          <li class="flex min-h-11 items-center gap-2">
            <span class="badge badge-success">{@appraisal_panel.progress.published}</span>
            hasil terbit ({@appraisal_panel.progress.percent.(:published)}%)
          </li>
          <li :if={@appraisal_panel.progress.overdue > 0} class="flex min-h-11 items-center gap-2">
            <span class="badge badge-error">{@appraisal_panel.progress.overdue}</span>
            peserta lewat batas tahap
          </li>
        </ul>
      </section>

      <section
        :if={@training_panel}
        id="dashboard-pelatihan"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">
          <.link navigate={~p"/hr/pelatihan"} class="hover:underline">Pelatihan</.link>
        </h2>
        <div class="grid gap-4 lg:grid-cols-2">
          <div>
            <h3 class="text-sm font-medium">Sesi 30 hari ke depan</h3>
            <p :if={@training_panel.upcoming == []} class="mt-1 text-sm">
              Tidak ada sesi terjadwal 30 hari ke depan.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={session <- @training_panel.upcoming}>
                <.link
                  navigate={~p"/hr/pelatihan/sesi/#{session.id}"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium">{session.catalog.title}</span>
                  <span>{Hris.Training.session_when_label(session)}</span>
                  <span class="badge badge-primary">
                    {Map.get(@training_panel.upcoming_counts, session.id, %{seat: 0}).seat} terdaftar
                  </span>
                  <span
                    :if={
                      Map.get(@training_panel.upcoming_counts, session.id, %{waitlist: 0}).waitlist >
                        0
                    }
                    class="badge badge-warning"
                  >
                    {Map.get(@training_panel.upcoming_counts, session.id).waitlist} daftar tunggu
                  </span>
                </.link>
              </li>
            </ul>
          </div>
          <ul class="space-y-1 text-sm">
            <li :if={@training_panel.overdue_count > 0}>
              <.link
                navigate={~p"/hr/pelatihan"}
                class="flex min-h-11 items-center gap-2 hover:underline"
              >
                <span class="badge badge-error">{@training_panel.overdue_count}</span>
                sesi lewat jadwal, belum ditutup
              </.link>
            </li>
            <li :if={@training_panel.unarchived_count > 0}>
              <.link
                navigate={~p"/hr/pelatihan"}
                class="flex min-h-11 items-center gap-2 hover:underline"
              >
                <span class="badge badge-warning">{@training_panel.unarchived_count}</span>
                sertifikat selesai belum diarsipkan
              </.link>
            </li>
            <li :for={entry <- @training_panel.mandatory}>
              <.link
                navigate={~p"/hr/pelatihan/kepatuhan"}
                class="flex min-h-11 items-center gap-2 hover:underline"
              >
                <span class="badge badge-warning">{entry.non_compliant_count}</span>
                belum patuh pelatihan wajib {entry.catalog.title}
              </.link>
            </li>
            <li
              :if={
                @training_panel.overdue_count == 0 and @training_panel.unarchived_count == 0 and
                  @training_panel.mandatory == []
              }
              class="flex min-h-11 items-center"
            >
              Tidak ada sesi lewat jadwal, sertifikat belum terarsip, atau kepatuhan tertunggak.
            </li>
          </ul>
        </div>
      </section>

      <section
        :if={@onboarding_panel}
        id="dashboard-onboarding"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">
          <.link navigate={~p"/hr/onboarding"} class="hover:underline">Onboarding</.link>
          <span class="badge badge-primary badge-sm">{@onboarding_panel.running_count} berjalan</span>
          <span :if={@onboarding_panel.overdue_count > 0} class="badge badge-error badge-sm">
            {@onboarding_panel.overdue_count} tugas lewat tenggat
          </span>
        </h2>
        <div class="grid gap-4 lg:grid-cols-2">
          <div>
            <h3 class="text-sm font-medium">Onboarding berjalan</h3>
            <p :if={@onboarding_panel.running == []} class="mt-1 text-sm">
              Tidak ada onboarding berjalan.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={entry <- @onboarding_panel.running}>
                <.link
                  navigate={~p"/hr/onboarding/#{entry.onboarding.id}"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium">{entry.onboarding.snapshot_name}</span>
                  <span>{entry.done}/{entry.total} tugas · {entry.progress_percent}%</span>
                  <span :if={entry.overdue_count > 0} class="badge badge-error badge-sm">
                    {entry.overdue_count} lewat tenggat
                  </span>
                </.link>
              </li>
            </ul>
          </div>
          <div>
            <h3 class="text-sm font-medium">
              Mulai 7 hari ke depan, onboarding belum dimulai
              <span class="badge badge-warning badge-sm">
                {@onboarding_panel.starting_soon_count}
              </span>
            </h3>
            <p :if={@onboarding_panel.starting_soon == []} class="mt-1 text-sm">
              Semua karyawan yang mulai minggu ini sudah punya onboarding.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={employee <- @onboarding_panel.starting_soon}>
                <.link
                  navigate={~p"/hr/onboarding?employee_id=#{employee.id}"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium">{employee.name}</span>
                  <span>
                    mulai {Calendar.strftime(employee.hire_date, "%d/%m/%Y")}
                    <span :if={employee.department}>· {employee.department.name}</span>
                  </span>
                </.link>
              </li>
            </ul>
          </div>
        </div>
      </section>

      <section
        :if={@offboarding_panel}
        id="dashboard-offboarding"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="flex flex-wrap items-center gap-2 pb-2 font-semibold">
          <.link navigate={~p"/hr/offboarding"} class="hover:underline">Offboarding</.link>
          <span class="badge badge-primary badge-sm whitespace-nowrap">
            {@offboarding_panel.running_count} berjalan
          </span>
          <span
            :if={@offboarding_panel.overdue_count > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            {@offboarding_panel.overdue_count} tugas lewat tenggat
          </span>
          <span
            :if={@offboarding_panel.account_overdue_count > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            {@offboarding_panel.account_overdue_count} akun belum dinonaktifkan
          </span>
        </h2>
        <div class="grid gap-4 lg:grid-cols-3">
          <div>
            <h3 class="text-sm font-medium">Proses keluar berjalan</h3>
            <p :if={@offboarding_panel.running == []} class="mt-1 text-sm">
              Tidak ada offboarding berjalan.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={entry <- @offboarding_panel.running}>
                <.link
                  navigate={~p"/hr/offboarding/#{entry.offboarding.id}"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium break-words">{entry.offboarding.snapshot_name}</span>
                  <span class="whitespace-nowrap tabular-nums">
                    {entry.done}/{entry.total} tugas · {entry.progress_percent}%
                  </span>
                  <span
                    :if={entry.overdue_count > 0}
                    class="badge badge-error badge-sm whitespace-nowrap"
                  >
                    {entry.overdue_count} lewat tenggat
                  </span>
                  <span
                    :if={entry.account_overdue?}
                    class="badge badge-error badge-sm whitespace-nowrap"
                  >
                    Akun belum dinonaktifkan
                  </span>
                </.link>
              </li>
            </ul>
          </div>
          <div>
            <h3 class="text-sm font-medium">
              Hari terakhir 7 hari ke depan
              <span class="badge badge-warning badge-sm whitespace-nowrap tabular-nums">
                {@offboarding_panel.effective_soon_count}
              </span>
            </h3>
            <p :if={@offboarding_panel.effective_soon == []} class="mt-1 text-sm">
              Tidak ada hari terakhir minggu ini.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={entry <- @offboarding_panel.effective_soon}>
                <.link
                  navigate={~p"/hr/offboarding/#{entry.offboarding.id}"}
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium break-words">{entry.offboarding.snapshot_name}</span>
                  <span>
                    hari terakhir {Calendar.strftime(entry.offboarding.effective_on, "%d/%m/%Y")}
                  </span>
                </.link>
              </li>
            </ul>
          </div>
          <div>
            <h3 class="text-sm font-medium">
              Kontrak berakhir 30 hari, offboarding belum dimulai
              <span class="badge badge-warning badge-sm whitespace-nowrap tabular-nums">
                {@offboarding_panel.contract_ending_count}
              </span>
            </h3>
            <p :if={@offboarding_panel.contract_ending == []} class="mt-1 text-sm">
              Semua kontrak yang mau berakhir sudah diproses.
            </p>
            <ul class="mt-1 space-y-1 text-sm">
              <li :for={employee <- @offboarding_panel.contract_ending}>
                <.link
                  navigate={
                    ~p"/hr/offboarding?employee_id=#{employee.id}&exit_type=kontrak_selesai&effective_on=#{Date.to_iso8601(employee.contract_until)}"
                  }
                  class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
                >
                  <span class="font-medium break-words">{employee.name}</span>
                  <span>
                    kontrak s.d. {Calendar.strftime(employee.contract_until, "%d/%m/%Y")}
                    <span :if={employee.department}>· {employee.department.name}</span>
                  </span>
                </.link>
              </li>
            </ul>
          </div>
        </div>
      </section>

      <section
        :if={@shift_swap_panel}
        id="dashboard-tukar-shift"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="flex flex-wrap items-center gap-2 pb-2 font-semibold">
          <.link navigate={~p"/hr/tukar-shift"} class="hover:underline">Tukar Shift</.link>
          <span class="badge badge-primary badge-sm whitespace-nowrap">
            {@shift_swap_panel.waiting_atasan} menunggu atasan
          </span>
          <span
            :if={@shift_swap_panel.waiting_atasan_stale > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            {@shift_swap_panel.waiting_atasan_stale} menunggu &gt; 2×24 jam
          </span>
          <span class="badge badge-info badge-sm whitespace-nowrap">
            {@shift_swap_panel.open_offers} tawaran terbuka
          </span>
          <span class="badge badge-success badge-sm whitespace-nowrap">
            {@shift_swap_panel.approved_soon_count} disetujui 7 hari ke depan
          </span>
        </h2>
        <p :if={@shift_swap_panel.approved_soon == []} class="mt-1 text-sm">
          Tidak ada tukar shift disetujui 7 hari ke depan.
        </p>
        <ul class="mt-1 space-y-1 text-sm">
          <li :for={request <- @shift_swap_panel.approved_soon}>
            <.link
              navigate={~p"/hr/tukar-shift?detail=#{request.id}"}
              class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
            >
              <span class="font-medium break-words">{Hris.ShiftSwaps.summary_text(request)}</span>
            </.link>
          </li>
        </ul>
      </section>

      <section :if={@k3_panel} id="dashboard-k3" class="rounded-box bg-base-200/60 p-4">
        <h2 class="flex flex-wrap items-center gap-2 pb-2 font-semibold">
          <.link navigate={~p"/hr/k3"} class="hover:underline">K3</.link>
          <span class="badge badge-warning badge-sm whitespace-nowrap">
            {@k3_panel.untriaged} belum ditriase
          </span>
          <span
            :if={@k3_panel.severe_open > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            {@k3_panel.severe_open} keparahan berat terbuka
          </span>
          <span
            :if={@k3_panel.overdue_capa > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            {@k3_panel.overdue_capa} CAPA lewat tenggat
          </span>
          <span
            :if={@k3_panel.external_aging > 0}
            class="badge badge-warning badge-sm whitespace-nowrap"
          >
            {@k3_panel.external_aging} lapor eksternal menua
          </span>
        </h2>
        <p class="mt-1 text-sm">
          Hari tanpa kecelakaan cedera:
          <strong :if={@k3_panel.days_without_injury.days}>
            {@k3_panel.days_without_injury.days} hari
          </strong>
          <span :if={is_nil(@k3_panel.days_without_injury.days)}>
            belum ada insiden cedera tercatat
          </span>
          (berdasarkan laporan tercatat) · bulan ini: {k3_this_month_text(
            @k3_panel.this_month_by_kind
          )}
        </p>
      </section>

      <section
        :if={@payroll_panel}
        id="payroll-panel"
        class="card bg-base-200 mt-4 p-4"
      >
        <h2 class="text-base font-semibold">Payroll — P0</h2>
        <p
          :if={@payroll_panel.impact.any_missing?}
          id="dashboard-rates-missing"
          class="mt-1 text-sm font-medium text-error"
        >
          Tarif lembur belum dikonfigurasi untuk {@payroll_panel.impact.missing_requests} pengajuan disetujui periode berjalan ({@payroll_panel.impact.missing_employees} karyawan) — belum terbayar.
          <.link navigate={~p"/hr/penggajian/tarif-lembur"} class="link">
            Isi tarif lembur
          </.link>
        </p>
        <p :if={@tax_panel?} id="dashboard-tax-counts" class="mt-1 text-sm">
          Kelengkapan pajak: {@payroll_panel.tax_counts.missing_profile} belum ada profil, {@payroll_panel.tax_counts.opening_unconfirmed} saldo awal belum dikonfirmasi, {@payroll_panel.tax_counts.npwp_unchecked} NPWP/NIK belum dicek.
          <.link navigate={~p"/hr/penggajian"} class="link">Buka panel pajak</.link>
        </p>
        <div :if={@payroll_panel.pending_approval_runs != []} id="dashboard-pending-approval">
          <p class="mt-1 text-sm font-medium">
            {length(@payroll_panel.pending_approval_runs)} run menunggu persetujuan pemeriksa:
          </p>
          <ul class="list-disc ps-5 text-sm">
            <li :for={run <- @payroll_panel.pending_approval_runs}>
              Gajian {Calendar.strftime(run.payday_date, "%d/%m/%Y")}
              <.link navigate={~p"/hr/penggajian/#{run.id}"} class="link">Periksa</.link>
            </li>
          </ul>
        </div>
      </section>

      <section :if={@bpjs_panel} id="bpjs-panel" class="card bg-base-200 mt-4 p-4">
        <h2 class="flex flex-wrap items-center gap-2 text-base font-semibold">
          <.link navigate={~p"/hr/penggajian/rekap-bpjs"} class="hover:underline">Rekap BPJS</.link>
          <span class="badge badge-warning badge-sm whitespace-nowrap">
            {@bpjs_panel.count} belum dibayar
          </span>
          <span
            :if={@bpjs_panel.oldest_age_days && @bpjs_panel.oldest_age_days > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            terlama {@bpjs_panel.oldest_age_days} hari sejak gajian
          </span>
        </h2>
        <p :if={@bpjs_panel.entries == []} id="dashboard-bpjs-clear" class="mt-1 text-sm">
          Semua rekap BPJS run terbit sudah ditandai terbayar.
        </p>
        <ul :if={@bpjs_panel.entries != []} class="mt-1 space-y-1 text-sm">
          <li :for={entry <- Enum.take(@bpjs_panel.entries, 6)}>
            <.link
              navigate={~p"/hr/penggajian/rekap-bpjs?run_id=#{entry.run.id}"}
              class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
            >
              <span class="font-medium">{entry.institution_label}</span>
              <span>gajian {Calendar.strftime(entry.run.payday_date, "%d/%m/%Y")}</span>
              <span class="tabular-nums">{Hris.Payroll.format_rupiah(entry.total)}</span>
              <span class="badge badge-warning badge-sm whitespace-nowrap">
                {if entry.age_days >= 0,
                  do: "umur #{entry.age_days} hari",
                  else: "gajian #{abs(entry.age_days)} hari lagi"}
              </span>
            </.link>
          </li>
        </ul>
        <p :if={length(@bpjs_panel.entries) > 6} class="mt-1 text-sm opacity-70">
          +{length(@bpjs_panel.entries) - 6} rekap belum dibayar lainnya di halaman Rekap BPJS.
        </p>
      </section>

      <section :if={@thr_panel} id="thr-panel" class="card bg-base-200 mt-4 p-4">
        <h2 class="flex flex-wrap items-center gap-2 text-base font-semibold">
          <.link navigate={~p"/hr/penggajian/thr"} class="hover:underline">THR</.link>
          <span
            :if={@thr_panel.upcoming != []}
            class="badge badge-warning badge-sm whitespace-nowrap"
          >
            {length(@thr_panel.upcoming)} mendekati hari raya belum terbit
          </span>
          <span
            :if={@thr_panel.unpaid_published_runs != []}
            class="badge badge-outline badge-sm whitespace-nowrap"
          >
            {length(@thr_panel.unpaid_published_runs)} terbit belum ditandai terbayar
          </span>
        </h2>
        <p
          :if={@thr_panel.upcoming == [] && @thr_panel.pending_approval_runs == []}
          id="dashboard-thr-clear"
          class="mt-1 text-sm"
        >
          Tidak ada run THR mendekati hari raya (30 hari) yang belum terbit.
        </p>
        <ul :if={@thr_panel.upcoming != []} class="mt-1 space-y-1 text-sm">
          <li :for={entry <- @thr_panel.upcoming}>
            <.link
              navigate={~p"/hr/penggajian/thr/#{entry.run.id}"}
              class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
            >
              <span class="font-medium">{entry.run.holiday_name} {entry.run.year}</span>
              <span>hari raya {Calendar.strftime(entry.run.holiday_date, "%d/%m/%Y")}</span>
              <span class="badge badge-warning badge-sm whitespace-nowrap">
                H-{entry.days_left}
              </span>
              <span class="badge badge-outline badge-sm whitespace-nowrap">
                {Hris.Thr.Run.status_label(entry.run.status)}
              </span>
              <span
                :if={Hris.Thr.Run.payment_late?(entry.run)}
                class="badge badge-error badge-sm whitespace-nowrap"
              >
                tanggal bayar lewat H-7
              </span>
            </.link>
          </li>
        </ul>
        <p :if={@thr_panel.pending_approval_runs != []} class="mt-1 text-sm">
          {length(@thr_panel.pending_approval_runs)} run THR menunggu persetujuan pemeriksa.
        </p>
        <ul :if={@thr_panel.unpaid_published_runs != []} class="mt-1 space-y-1 text-sm">
          <li :for={run <- @thr_panel.unpaid_published_runs}>
            <.link navigate={~p"/hr/penggajian/thr/#{run.id}"} class="link">
              THR {run.holiday_name} {run.year}
            </.link>
            terbit, tanggal bayar {Calendar.strftime(run.payment_date, "%d/%m/%Y")},
            belum ditandai terbayar.
          </li>
        </ul>
      </section>

      <section :if={@leave_panel} id="leave-panel" class="card bg-base-200 mt-4 p-4">
        <h2 class="text-base font-semibold">Cuti khusus — bukti menyusul</h2>
        <p class="mt-1 text-sm" id="dashboard-pending-evidence">
          {length(@leave_panel.pending_evidence)} pengajuan bukti menyusul belum lengkap.
          <.link navigate={~p"/hr/cuti"} class="link">Buka panel bukti menyusul</.link>
        </p>
        <ul :if={@leave_panel.pending_evidence != []} class="list-disc ps-5 text-sm">
          <li :for={r <- Enum.take(@leave_panel.pending_evidence, 5)}>
            {r.employee.name} · {Hris.Leave.Request.leave_type_label(r.leave_type)} · {Calendar.strftime(
              r.start_date,
              "%d/%m/%Y"
            )}
          </li>
        </ul>
      </section>

      <section :if={@loan_panel} id="loan-panel" class="card bg-base-200 mt-4 p-4">
        <h2 class="flex flex-wrap items-center gap-2 text-base font-semibold">
          <.link navigate={~p"/hr/kasbon"} class="hover:underline">Kasbon</.link>
          <span
            :if={@loan_panel.waiting_review + @loan_panel.waiting_approval > 0}
            class="badge badge-warning badge-sm whitespace-nowrap"
          >
            {@loan_panel.waiting_review + @loan_panel.waiting_approval} menunggu periksa/setujui
          </span>
          <span
            :if={@loan_panel.overdue > 0}
            class="badge badge-error badge-sm whitespace-nowrap"
          >
            {@loan_panel.overdue} menunggak jadwal
          </span>
        </h2>
        <p class="mt-1 text-sm" id="dashboard-loan-summary">
          {@loan_panel.waiting_agreement + @loan_panel.ready_to_disburse} kesepakatan/siap cair · {@loan_panel.active +
            @loan_panel.overdue} aktif · {@loan_panel.capped_waiting} cicilan menunggu dikurangi batas 50% Pasal 65.
          <.link navigate={~p"/hr/kasbon"} class="link">Buka panel kasbon</.link>
        </p>
      </section>

      <section :if={@reimbursement_panel} id="reimbursement-panel" class="card bg-base-200 mt-4 p-4">
        <h2 class="flex flex-wrap items-center gap-2 text-base font-semibold">
          <.link navigate={~p"/hr/reimbursement"} class="hover:underline">Reimbursement</.link>
          <span
            :if={@reimbursement_panel.waiting_hr > 0}
            class="badge badge-warning badge-sm whitespace-nowrap"
          >
            {@reimbursement_panel.waiting_hr} menunggu HR
          </span>
          <span
            :if={@reimbursement_panel.unpaid > 0}
            class="badge badge-outline badge-sm whitespace-nowrap"
          >
            {@reimbursement_panel.unpaid} disetujui belum cair
          </span>
        </h2>
        <p class="mt-1 text-sm" id="dashboard-reimbursement-summary">
          {@reimbursement_panel.waiting_supervisor} menunggu atasan · {@reimbursement_panel.waiting_hr} menunggu HR · {@reimbursement_panel.unpaid_payroll} belum cair via payroll · {@reimbursement_panel.unpaid_transfer} belum cair transfer manual.
          <.link navigate={~p"/hr/reimbursement"} class="link">Buka panel reimbursement</.link>
        </p>
      </section>

      <section
        :if={@correction_panel}
        id="correction-panel"
        class="card bg-base-200 mt-4 p-4"
      >
        <h2 class="text-base font-semibold">Koreksi absensi</h2>
        <p class="mt-1 text-sm">
          {@correction_panel.waiting} menunggu · {@correction_panel.overdue_sla} melewati SLA 2×24 jam · terlama {@correction_panel.oldest_days} hari.
          <.link navigate={~p"/hr/absensi"} class="link">Buka antrean koreksi</.link>
        </p>
      </section>
    </Layouts.app>
    """
  end

  defp k3_this_month_text(by_kind) do
    parts =
      for kind <- Hris.Safety.Report.kinds(),
          count = Map.get(by_kind, kind, 0),
          count > 0,
          do: "#{Hris.Safety.Report.kind_label(kind)} #{count}"

    if parts == [], do: "belum ada laporan", else: Enum.join(parts, ", ")
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :icon, :string, required: true
  attr :navigate, :string, required: true

  defp kpi_card(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@navigate}
      class="card bg-base-200/60 shadow-none ring-1 ring-base-300/60 transition hover:ring-primary/40"
    >
      <div class="card-body gap-1 p-4">
        <div class="flex items-center justify-between">
          <p class="text-sm text-base-content/70">{@label}</p>
          <.icon name={@icon} class="size-5 text-primary" />
        </div>
        <p class="text-3xl font-bold text-primary">{@value}</p>
      </div>
    </.link>
    """
  end
end
