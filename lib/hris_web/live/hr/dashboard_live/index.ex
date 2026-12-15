defmodule HrisWeb.Hr.DashboardLive.Index do
  @moduledoc """
  Dashboard HR (Sprint 9): kartu KPI dari data asli lewat
  `Hris.Dashboard.summary/1`. Rute /hr di live_session :require_hr
  yang sama dengan halaman HR lain, jadi karyawan/atasan ditolak
  server-side.
  """
  use HrisWeb, :live_view

  alias Hris.Dashboard

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :summary, Dashboard.summary())}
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
    </Layouts.app>
    """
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
