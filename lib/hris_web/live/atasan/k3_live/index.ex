defmodule HrisWeb.Atasan.K3Live.Index do
  @moduledoc """
  K3 Departemen Saya (FR-19 Sprint 21): `/atasan/k3`, login wajib;
  ringkasan laporan + CAPA departemen bawahan langsung lewat
  hubungan atasan, tanpa nama pelapor, tanpa rincian korban,
  tanpa foto/uraian (matriks privasi §5).
  """
  use HrisWeb, :live_view

  import HrisWeb.K3Components

  alias Hris.{Attendance, Safety}
  alias Hris.Safety.{CorrectiveAction, Report}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    reports = Safety.list_department_reports(user)
    today = Attendance.jakarta_today()

    {:ok,
     socket
     |> assign(:page_title, "K3 Departemen Saya")
     |> assign(:reports, reports)
     |> assign(:today, today)
     |> assign(:summary, %{
       total: length(reports),
       open: Enum.count(reports, &Report.open?/1),
       overdue_capa:
         reports
         |> Enum.flat_map(& &1.corrective_actions)
         |> Enum.count(&CorrectiveAction.overdue?(&1, today)),
       untriaged: Enum.count(reports, &(&1.status == "baru"))
     })}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/k3">
      <.header>
        K3 Departemen Saya
        <:subtitle>
          Ringkasan laporan dan tindakan korektif departemen Anda. Nama pelapor
          dan rincian korban tidak ditampilkan di sini — itu hanya untuk tim
          K3/HR dan investigator.
        </:subtitle>
      </.header>

      <section
        id="k3-atasan-summary"
        aria-label="Ringkasan K3 departemen"
        class="grid grid-cols-2 gap-3 lg:grid-cols-4"
      >
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Laporan terbuka</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.open}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Belum ditriase</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.untriaged}</p>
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
          <h2 class="text-lg font-semibold tracking-tight">Laporan Departemen</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {@summary.total} tampil
          </span>
        </div>

        <div
          :if={@reports == []}
          id="k3-atasan-empty"
          class="rounded-box bg-base-100 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
        >
          <.icon name="hero-shield-check" class="mx-auto size-10 text-base-content/40" />
          <p class="mx-auto max-w-md pt-2 text-sm leading-relaxed text-base-content/70">
            Belum ada laporan K3 di departemen bawahan Anda.
          </p>
        </div>

        <ul class="space-y-3">
          <li
            :for={report <- @reports}
            id={"k3-atasan-report-#{report.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
              <span class="min-w-0 font-semibold break-words">
                #{report.id} · {Report.kind_label(report.kind)} · {report.area}
              </span>
              <.k3_status_badge status={report.status} />
            </div>
            <p class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
              {report.department && report.department.name} ·
              kejadian {Safety.format_datetime(report.occurred_at)} ·
              keparahan {Report.severity_label(report.severity)}
            </p>
            <ul :if={report.corrective_actions != []} class="space-y-2 pt-3">
              <li
                :for={capa <- report.corrective_actions}
                class="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 rounded-box bg-base-200/60 px-3 py-2 text-sm"
              >
                <span class="min-w-0 break-words">
                  {capa.description}
                  <span class="text-base-content/60">
                    · {CorrectiveAction.assignee_name(capa)} · tenggat {Safety.format_date(
                      capa.due_on
                    )}
                  </span>
                  <span
                    :if={CorrectiveAction.overdue?(capa, @today)}
                    class="font-semibold text-error"
                  >
                    · lewat tenggat
                  </span>
                </span>
                <.capa_status_badge status={capa.status} />
              </li>
            </ul>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
