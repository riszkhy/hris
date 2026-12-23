defmodule HrisWeb.Hr.K3Live.Index do
  @moduledoc """
  Daftar laporan K3 HR (FR-19 Sprint 21): `/hr/k3`, live_session
  k3.view/manage. Strip ringkasan, filter status/jenis/keparahan/
  departemen/rentang, kartu mobile badge nowrap, empty state,
  Unduh Laporan (reports.export + k3.view, tanpa medis/pelapor).
  Daftar ringkas: tanpa rincian korban/pelapor/foto/uraian.
  """
  use HrisWeb, :live_view

  import HrisWeb.K3Components
  import HrisWeb.ReportExportComponents

  alias Hris.{Attendance, Authorization, Employees, Safety}
  alias Hris.Safety.Report

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "K3 — Insiden & Near-Miss")
     |> assign(:can_manage, Safety.can_manage?(user))
     |> assign(
       :can_export,
       Authorization.can?(user, "reports.export") and Authorization.can?(user, "k3.view")
     )
     |> assign(:filters, %{
       "status" => params["status"] || "",
       "kind" => params["kind"] || "",
       "severity" => params["severity"] || "",
       "department_id" => params["department_id"] || "",
       "search" => params["search"] || "",
       "date_from" => params["date_from"] || "",
       "date_to" => params["date_to"] || ""
     })
     |> assign(:departments, Employees.list_departments())
     |> load_data()}
  end

  defp load_data(socket) do
    filters = socket.assigns.filters
    reports = Safety.list_reports(filters)
    panel = Safety.dashboard_panel()

    socket
    |> assign(:reports, reports)
    |> assign(:panel, panel)
    |> assign(:today, Attendance.jakarta_today())
    |> assign(:summary, %{
      total: length(reports),
      untriaged: panel.untriaged,
      severe_open: panel.severe_open,
      overdue_capa: panel.overdue_capa
    })
  end

  @impl true
  def handle_event("filter", %{"filters" => params}, socket) do
    filters = Map.merge(socket.assigns.filters, params)
    {:noreply, socket |> assign(:filters, filters) |> load_data()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/k3">
      <.header>
        K3 — Insiden & Near-Miss
        <:subtitle>
          Triase, investigasi akar masalah, tindakan korektif terverifikasi.
          Hari tanpa kecelakaan cedera:
          <strong :if={@panel.days_without_injury.days}>
            {@panel.days_without_injury.days} hari
          </strong>
          <span :if={is_nil(@panel.days_without_injury.days)}>
            belum ada insiden cedera tercatat
          </span>
          (berdasarkan laporan tercatat).
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-k3"
            report="k3"
            params={
              %{
                "status" => @filters["status"],
                "kind" => @filters["kind"],
                "severity" => @filters["severity"],
                "department_id" => @filters["department_id"],
                "date_from" => @filters["date_from"],
                "date_to" => @filters["date_to"]
              }
            }
            datasets={[{"daftar", "Daftar Laporan"}, {"capa", "CAPA"}]}
            pdf_note="PDF hanya ringkasan statistik; daftar + CAPA hanya CSV/XLSX. Tanpa nama korban/pelapor/saksi dan tanpa uraian bebas."
          />
        </:actions>
      </.header>

      <div class="flex flex-wrap gap-2">
        <.link
          navigate={~p"/hr/k3/statistik"}
          id="k3-statistics-link"
          class="btn btn-outline min-h-11 w-full sm:w-auto"
        >
          <.icon name="hero-chart-bar" class="size-5" /> Statistik & Definisi Keparahan
        </.link>
        <.link
          :if={@can_manage}
          navigate={~p"/lapor-k3"}
          id="k3-report-link"
          class="btn btn-outline min-h-11 w-full sm:w-auto"
        >
          <.icon name="hero-plus" class="size-5" /> Catat Laporan atas Nama Kejadian
        </.link>
      </div>

      <section
        id="k3-summary"
        aria-label="Ringkasan K3"
        class="grid grid-cols-2 gap-3 lg:grid-cols-4"
      >
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Belum ditriase</p>
          <p class={[
            "pt-1 text-2xl font-bold tabular-nums",
            if(@summary.untriaged > 0, do: "text-warning", else: "text-primary")
          ]}>
            {@summary.untriaged}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Keparahan berat terbuka</p>
          <p class={[
            "pt-1 text-2xl font-bold tabular-nums",
            if(@summary.severe_open > 0, do: "text-error", else: "text-primary")
          ]}>
            {@summary.severe_open}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">CAPA lewat tenggat</p>
          <p class={[
            "pt-1 text-2xl font-bold tabular-nums",
            if(@summary.overdue_capa > 0, do: "text-error", else: "text-primary")
          ]}>
            {@summary.overdue_capa}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Total tampil</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.total}</p>
        </div>
      </section>

      <section class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
          <h2 class="text-lg font-semibold tracking-tight">Daftar Laporan</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {@summary.total} tampil
          </span>
        </div>

        <.form
          for={to_form(@filters, as: :filters)}
          id="k3-filters"
          phx-change="filter"
          class="grid gap-3 pb-4 sm:grid-cols-2 lg:grid-cols-4"
        >
          <.input
            name="filters[search]"
            value={@filters["search"]}
            label="Cari area"
            phx-debounce="300"
          />
          <.input
            name="filters[status]"
            value={@filters["status"]}
            type="select"
            label="Status"
            prompt="Semua status"
            options={for status <- Report.statuses(), do: {Report.status_label(status), status}}
          />
          <.input
            name="filters[kind]"
            value={@filters["kind"]}
            type="select"
            label="Jenis"
            prompt="Semua jenis"
            options={for kind <- Report.kinds(), do: {Report.kind_label(kind), kind}}
          />
          <.input
            name="filters[severity]"
            value={@filters["severity"]}
            type="select"
            label="Keparahan"
            prompt="Semua keparahan"
            options={
              for severity <- Report.severities(), do: {Report.severity_label(severity), severity}
            }
          />
          <.input
            name="filters[department_id]"
            value={@filters["department_id"]}
            type="select"
            label="Departemen"
            prompt="Semua departemen"
            options={for department <- @departments, do: {department.name, department.id}}
          />
          <.input
            name="filters[date_from]"
            value={@filters["date_from"]}
            type="date"
            label="Kejadian dari"
          />
          <.input
            name="filters[date_to]"
            value={@filters["date_to"]}
            type="date"
            label="Kejadian sampai"
          />
        </.form>

        <div
          :if={@reports == []}
          id="k3-empty"
          class="rounded-box bg-base-100 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
        >
          <.icon name="hero-shield-check" class="mx-auto size-10 text-base-content/40" />
          <p class="mx-auto max-w-md pt-2 text-sm leading-relaxed text-base-content/70">
            Belum ada laporan K3 yang cocok. Karyawan melapor lewat menu Lapor K3;
            near-miss yang banyak di awal adalah tanda budaya lapor yang baik.
          </p>
        </div>

        <ul class="space-y-3">
          <li :for={report <- @reports}>
            <.link
              navigate={~p"/hr/k3/#{report.id}"}
              id={"k3-report-#{report.id}"}
              class="block rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 transition hover:shadow-sm hover:ring-primary/40 focus-visible:ring-2 focus-visible:ring-primary focus-visible:outline-none"
            >
              <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
                <span class="min-w-0 font-semibold break-words">
                  #{report.id} · {report.area}
                </span>
                <.k3_status_badge status={report.status} />
              </div>
              <div class="flex flex-wrap gap-2 pt-2">
                <.k3_kind_badge kind={report.kind} />
                <.k3_severity_badge severity={report.severity} />
                <span
                  :if={report.external_report_status == "perlu_belum"}
                  class="badge badge-warning whitespace-nowrap"
                >
                  Perlu lapor eksternal
                </span>
              </div>
              <p class="pt-2 text-sm leading-relaxed text-base-content/70 break-words">
                {report.department && report.department.name} ·
                kejadian {Safety.format_datetime(report.occurred_at)} ·
                dilaporkan {Safety.format_datetime(report.inserted_at)}
                <span :if={report.status == "baru"} class="font-semibold text-warning">
                  · belum ditriase
                </span>
              </p>
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
