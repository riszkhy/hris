defmodule HrisWeb.Hr.K3Live.Statistics do
  @moduledoc """
  Statistik K3 HR (FR-19 Sprint 21 §11): `/hr/k3/statistik`,
  k3.view/manage. Tren 12 bulan, per jenis/keparahan/departemen,
  akar masalah terbanyak, rata-rata triase->tutup, hari kerja
  hilang, rasio near-miss, hari tanpa kecelakaan berlabel
  berdasarkan laporan tercatat. Definisi keparahan disunting
  k3.manage di sini. Statistik tidak menilai karyawan perorangan.
  """
  use HrisWeb, :live_view

  import HrisWeb.K3Components

  alias Hris.Safety
  alias Hris.Safety.{Investigation, Report}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Statistik K3")
     |> assign(:can_manage, Safety.can_manage?(user))
     |> load_data()}
  end

  defp load_data(socket) do
    socket
    |> assign(:stats, Safety.statistics())
    |> assign(:definitions, Safety.list_severity_definitions())
  end

  @impl true
  def handle_event("save_definition", %{"definition" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Safety.update_severity_definition(user, params["severity"], params["definition"]) do
      {:ok, _definition} ->
        {:noreply,
         socket
         |> put_flash(:info, "Definisi keparahan disimpan.")
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/k3">
      <.header>
        Statistik K3
        <:subtitle>
          Berdasarkan laporan tercatat — bukan klaim mutlak dan bukan penilaian
          karyawan perorangan. Near-miss tinggi di awal adalah tanda budaya
          lapor yang baik, bukan buruk.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/k3"} class="btn btn-outline min-h-11">
            <.icon name="hero-arrow-left" class="size-5" /> Daftar Laporan
          </.link>
        </:actions>
      </.header>

      <section
        id="k3-stats-summary"
        aria-label="Ringkasan statistik K3"
        class="grid grid-cols-2 gap-3 lg:grid-cols-4"
      >
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">
            Hari tanpa kecelakaan cedera (berdasarkan laporan tercatat)
          </p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {if @stats.days_without_injury.days,
              do: @stats.days_without_injury.days,
              else: "—"}
          </p>
          <p class="pt-1 text-xs text-base-content/60">
            {if @stats.days_without_injury.since,
              do:
                "Sejak insiden cedera tercatat #{Safety.format_date(@stats.days_without_injury.since)}",
              else: "Belum ada insiden cedera tercatat"}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Rasio near-miss : insiden</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {if @stats.near_miss_ratio.ratio, do: @stats.near_miss_ratio.ratio, else: "—"}
          </p>
          <p class="pt-1 text-xs text-base-content/60">
            {@stats.near_miss_ratio.near_miss} near-miss · {@stats.near_miss_ratio.incidents} insiden
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Total hari kerja hilang</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {@stats.total_lost_workdays}
          </p>
          <p class="pt-1 text-xs text-base-content/60">Diisi manual HR per korban</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Rata-rata triase → tutup (hari)</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {if @stats.avg_triage_to_close_days, do: @stats.avg_triage_to_close_days, else: "—"}
          </p>
          <p class="pt-1 text-xs text-base-content/60">
            CAPA lewat tenggat: {@stats.overdue_capa} · belum ditriase: {@stats.untriaged}
          </p>
        </div>
      </section>

      <section id="k3-trend" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-3 text-lg font-semibold tracking-tight">Tren 12 Bulan per Jenis</h2>
        <div class="overflow-x-auto">
          <table class="table table-sm">
            <thead>
              <tr>
                <th>Bulan</th>
                <th :for={kind <- Report.kinds()}>{Report.kind_label(kind)}</th>
                <th>Total</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @stats.trend_12_months}>
                <td class="whitespace-nowrap">{row.label}</td>
                <td :for={kind <- Report.kinds()} class="tabular-nums">{row.by_kind[kind]}</td>
                <td class="font-semibold tabular-nums">{row.total}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <div class="grid gap-4 lg:grid-cols-3">
        <section id="k3-by-severity" class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <h2 class="pb-3 text-lg font-semibold tracking-tight">Per Keparahan</h2>
          <ul class="space-y-2 text-sm">
            <li
              :for={severity <- Report.severities()}
              class="flex items-center justify-between gap-2"
            >
              <.k3_severity_badge severity={severity} />
              <span class="font-semibold tabular-nums">{@stats.by_severity[severity] || 0}</span>
            </li>
            <li class="flex items-center justify-between gap-2">
              <span class="badge badge-ghost whitespace-nowrap">Belum ditetapkan</span>
              <span class="font-semibold tabular-nums">{@stats.by_severity[nil] || 0}</span>
            </li>
          </ul>
        </section>

        <section id="k3-by-department" class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <h2 class="pb-3 text-lg font-semibold tracking-tight">Per Departemen</h2>
          <p :if={@stats.by_department == []} class="text-sm text-base-content/70">
            Belum ada laporan tercatat.
          </p>
          <ul class="space-y-2 text-sm">
            <li
              :for={row <- @stats.by_department}
              class="flex items-center justify-between gap-2"
            >
              <span class="min-w-0 break-words">{row.department}</span>
              <span class="font-semibold tabular-nums">{row.count}</span>
            </li>
          </ul>
        </section>

        <section id="k3-root-causes" class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <h2 class="pb-3 text-lg font-semibold tracking-tight">Akar Masalah Terbanyak</h2>
          <p :if={@stats.root_causes == []} class="text-sm text-base-content/70">
            Belum ada investigasi tercatat.
          </p>
          <ul class="space-y-2 text-sm">
            <li :for={row <- @stats.root_causes} class="flex items-center justify-between gap-2">
              <span class="min-w-0 break-words">
                {Investigation.root_cause_label(row.root_cause)}
              </span>
              <span class="font-semibold tabular-nums">{row.count}</span>
            </li>
          </ul>
        </section>
      </div>

      <section id="k3-severity-definitions" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Definisi Keparahan</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Definisi operasional perusahaan, disunting HR/ahli K3. Bawaan sistem
          hanya label + contoh berlabel contoh — sistem tidak mengarang definisi medis.
        </p>
        <ul class="space-y-3">
          <li
            :for={definition <- @definitions}
            id={"k3-definition-#{definition.severity}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center gap-2 pb-2">
              <.k3_severity_badge severity={definition.severity} />
            </div>
            <.form
              :if={@can_manage}
              for={
                to_form(
                  %{"severity" => definition.severity, "definition" => definition.definition},
                  as: :definition
                )
              }
              id={"k3-definition-form-#{definition.severity}"}
              phx-submit="save_definition"
              class="grid gap-2"
            >
              <input type="hidden" name="definition[severity]" value={definition.severity} />
              <.input
                name="definition[definition]"
                value={definition.definition}
                type="textarea"
                label="Definisi"
              />
              <div>
                <button type="submit" class="btn btn-outline btn-sm min-h-11">Simpan Definisi</button>
              </div>
            </.form>
            <p :if={not @can_manage} class="text-sm leading-relaxed break-words">
              {definition.definition}
            </p>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
