defmodule HrisWeb.Hr.TrainingLive.Index do
  @moduledoc """
  Daftar katalog + sesi mendatang pelatihan HR (FR-14 Sprint 16):
  `/hr/pelatihan`, live_session training.view/manage. Filter
  kategori/penyelenggara/aktif, tombol Unduh Laporan
  (reports.export + training.view), tautan kepatuhan pelatihan
  wajib. Tanpa seed katalog: keadaan kosong menjelaskan cara buat
  katalog pertama.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents
  import HrisWeb.TrainingComponents

  alias Hris.{Authorization, Training}
  alias Hris.Training.Catalog

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Pelatihan")
     |> assign(:can_manage, Training.can_manage?(user))
     |> assign(
       :can_export,
       Authorization.can?(user, "reports.export") and
         Authorization.can?(user, "training.view")
     )
     |> assign(:filters, %{
       "category" => params["category"] || "",
       "provider_kind" => params["provider_kind"] || "",
       "active" => params["active"] || "",
       "search" => params["search"] || "",
       "date_from" => params["date_from"] || "",
       "date_to" => params["date_to"] || "",
       "catalog_id" => params["catalog_id"] || "",
       "department_id" => params["department_id"] || "",
       "session_status" => params["session_status"] || "",
       "participant_status" => params["participant_status"] || ""
     })
     |> assign(:departments, Hris.Employees.list_departments())
     |> load_data()}
  end

  defp load_data(socket) do
    filters = socket.assigns.filters

    catalogs =
      Training.list_catalogs(
        category: filters["category"],
        provider_kind: filters["provider_kind"],
        active: parse_active(filters["active"]),
        search: filters["search"]
      )

    sessions = Training.list_sessions(upcoming_only: true, limit: 20)
    overdue = Training.dashboard_panel().overdue

    assign(socket,
      catalogs: catalogs,
      session_counts: Map.new(catalogs, &{&1.id, Training.catalog_session_count(&1.id)}),
      sessions: sessions,
      counts: Training.participant_counts(Enum.map(sessions, & &1.id)),
      overdue: overdue,
      has_mandatory: Enum.any?(Training.list_catalogs(active: true), & &1.is_mandatory),
      now: Hris.Attendance.utc_now()
    )
  end

  defp parse_active("true"), do: true
  defp parse_active("false"), do: false
  defp parse_active(_other), do: nil

  @impl true
  def handle_event("filter", %{"filters" => params}, socket) do
    filters = Map.merge(socket.assigns.filters, params)
    {:noreply, socket |> assign(:filters, filters) |> load_data()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/pelatihan">
      <.header>
        Pelatihan
        <:subtitle>
          Katalog, sesi, peserta, kehadiran, sertifikat, dan kepatuhan pelatihan wajib.
          Peserta didaftarkan HR; karyawan dan atasan melihat jadwalnya masing-masing.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-pelatihan"
            report="pelatihan"
            params={
              %{
                "category" => @filters["category"],
                "date_from" => @filters["date_from"],
                "date_to" => @filters["date_to"]
              }
            }
            datasets={[
              {"sesi", "Sesi"},
              {"peserta", "Peserta"},
              {"kepatuhan", "Kepatuhan Wajib"}
            ]}
            pdf_note="PDF hanya sesi + ringkasan kepatuhan; rincian peserta hanya CSV/XLSX."
          />
        </:actions>
      </.header>

      <div class="flex flex-wrap gap-2">
        <.link
          :if={@can_manage}
          navigate={~p"/hr/pelatihan/katalog/baru"}
          id="training-new-catalog"
          class="btn btn-primary min-h-11"
        >
          <.icon name="hero-plus" class="size-5" /> Buat Katalog
        </.link>
        <.link
          :if={@can_manage}
          navigate={~p"/hr/pelatihan/sesi/baru"}
          id="training-new-session"
          class="btn btn-primary btn-outline min-h-11"
        >
          <.icon name="hero-calendar-days" class="size-5" /> Buat Sesi
        </.link>
        <.link
          :if={@has_mandatory}
          navigate={~p"/hr/pelatihan/kepatuhan"}
          id="training-compliance-link"
          class="btn btn-outline min-h-11"
        >
          <.icon name="hero-shield-check" class="size-5" /> Kepatuhan Pelatihan Wajib
        </.link>
      </div>

      <section :if={@overdue != []} id="training-overdue" class="rounded-box bg-error/10 p-4">
        <h2 class="pb-2 font-semibold">Sesi lewat jadwal, belum ditutup</h2>
        <ul class="space-y-1 text-sm">
          <li :for={session <- @overdue}>
            <.link
              navigate={~p"/hr/pelatihan/sesi/#{session.id}"}
              class="flex min-h-11 flex-wrap items-center gap-2 hover:underline"
            >
              <span class="font-medium">{session.catalog.title}</span>
              <span>{Training.session_when_label(session)}</span>
              <.session_status_badge
                status={Hris.Training.Session.display_status(session, @now)}
                overdue={true}
              />
            </.link>
          </li>
        </ul>
      </section>

      <section class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Sesi Mendatang</h2>
        <p :if={@sessions == []} id="training-sessions-empty" class="text-sm">
          Belum ada sesi mendatang. Buat sesi dari katalog yang aktif.
        </p>
        <ul class="space-y-2">
          <li :for={session <- @sessions}>
            <.link
              navigate={~p"/hr/pelatihan/sesi/#{session.id}"}
              id={"training-session-#{session.id}"}
              class="block rounded-box bg-base-100 p-3 ring-1 ring-base-300/60 hover:ring-primary/40"
            >
              <div class="flex flex-wrap items-center justify-between gap-2">
                <span class="font-semibold">{session.catalog.title}</span>
                <.session_status_badge
                  status={Hris.Training.Session.display_status(session, @now)}
                  overdue={Hris.Training.Session.overdue?(session, @now)}
                />
              </div>
              <p class="text-sm opacity-80">
                {Training.session_when_label(session)} · {session.location}
              </p>
              <p class="text-sm opacity-70">
                Kapasitas {session.capacity} · {Map.get(@counts, session.id, %{seat: 0}).seat} terdaftar · {Map.get(
                  @counts,
                  session.id,
                  %{waitlist: 0}
                ).waitlist} daftar tunggu
              </p>
            </.link>
          </li>
        </ul>
      </section>

      <section class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Katalog Pelatihan</h2>

        <.form
          for={to_form(@filters, as: :filters)}
          id="training-catalog-filters"
          phx-change="filter"
          class="grid gap-3 pb-4 sm:grid-cols-2 lg:grid-cols-4"
        >
          <.input
            name="filters[search]"
            value={@filters["search"]}
            label="Cari judul"
            phx-debounce="300"
          />
          <.input
            name="filters[category]"
            value={@filters["category"]}
            type="select"
            label="Kategori"
            prompt="Semua kategori"
            options={Catalog.category_options()}
          />
          <.input
            name="filters[provider_kind]"
            value={@filters["provider_kind"]}
            type="select"
            label="Penyelenggara"
            prompt="Internal & eksternal"
            options={[{"Internal", "internal"}, {"Eksternal", "eksternal"}]}
          />
          <.input
            name="filters[active]"
            value={@filters["active"]}
            type="select"
            label="Status katalog"
            prompt="Aktif & nonaktif"
            options={[{"Aktif", "true"}, {"Nonaktif", "false"}]}
          />
          <.input
            name="filters[date_from]"
            value={@filters["date_from"]}
            type="date"
            label="Laporan: sesi dari"
          />
          <.input
            name="filters[date_to]"
            value={@filters["date_to"]}
            type="date"
            label="Laporan: sesi sampai"
          />
          <.input
            name="filters[catalog_id]"
            value={@filters["catalog_id"]}
            type="select"
            label="Laporan: katalog"
            prompt="Semua katalog"
            options={for catalog <- @catalogs, do: {catalog.title, catalog.id}}
          />
          <.input
            name="filters[department_id]"
            value={@filters["department_id"]}
            type="select"
            label="Laporan: departemen peserta"
            prompt="Semua departemen"
            options={for department <- @departments, do: {department.name, department.id}}
          />
          <.input
            name="filters[session_status]"
            value={@filters["session_status"]}
            type="select"
            label="Laporan: status sesi"
            prompt="Semua status sesi"
            options={
              for status <- Hris.Training.Session.statuses(),
                  do: {Hris.Training.Session.status_label(status), status}
            }
          />
          <.input
            name="filters[participant_status]"
            value={@filters["participant_status"]}
            type="select"
            label="Laporan: status peserta"
            prompt="Semua status peserta"
            options={
              for status <- Hris.Training.Participant.statuses(),
                  do: {Hris.Training.Participant.status_label(status), status}
            }
          />
        </.form>

        <div :if={@catalogs == []} id="training-catalogs-empty" class="text-sm">
          <p>
            Belum ada katalog pelatihan. Katalog adalah daftar pelatihan perusahaan
            (mis. K3, teknis produksi, kualitas) beserta penyelenggara dan masa berlaku
            sertifikatnya; judulnya tidak dikarang sistem.
          </p>
          <.link
            :if={@can_manage}
            navigate={~p"/hr/pelatihan/katalog/baru"}
            class="btn btn-primary mt-3 min-h-11"
          >
            Buat katalog pertama
          </.link>
        </div>

        <ul class="space-y-2">
          <li :for={catalog <- @catalogs}>
            <.link
              navigate={~p"/hr/pelatihan/katalog/#{catalog.id}"}
              id={"training-catalog-#{catalog.id}"}
              class="block rounded-box bg-base-100 p-3 ring-1 ring-base-300/60 hover:ring-primary/40"
            >
              <div class="flex flex-wrap items-center justify-between gap-2">
                <span class="font-semibold">{catalog.title}</span>
                <span class="text-sm opacity-70">{@session_counts[catalog.id]} sesi</span>
              </div>
              <div class="mt-1 flex flex-wrap gap-1">
                <.catalog_badges catalog={catalog} />
              </div>
              <p :if={catalog.is_mandatory} class="mt-1 text-sm opacity-70">
                Cakupan wajib: {Training.scope_label(catalog)}
              </p>
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
