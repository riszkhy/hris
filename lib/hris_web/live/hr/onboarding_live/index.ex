defmodule HrisWeb.Hr.OnboardingLive.Index do
  @moduledoc """
  Daftar onboarding HR (FR-15 Sprint 17): `/hr/onboarding`,
  live_session onboarding.view/manage. Filter status/departemen/
  lewat tenggat/30 hari terakhir/cari nama, progres + badge lewat
  tenggat, mulai manual (manage), tautan template, Unduh Laporan
  (reports.export + onboarding.view).
  """
  use HrisWeb, :live_view

  import HrisWeb.OnboardingComponents
  import HrisWeb.ReportExportComponents

  alias Hris.{Authorization, Employees, Onboarding}
  alias Hris.Onboarding.EmployeeOnboarding

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Onboarding")
     |> assign(:can_manage, Onboarding.can_manage?(user))
     |> assign(
       :can_export,
       Authorization.can?(user, "reports.export") and
         Authorization.can?(user, "onboarding.view")
     )
     |> assign(:filters, %{
       "status" => params["status"] || "",
       "department_id" => params["department_id"] || "",
       "overdue" => params["overdue"] || "",
       "recent" => params["recent"] || "",
       "search" => params["search"] || "",
       "date_from" => params["date_from"] || "",
       "date_to" => params["date_to"] || ""
     })
     |> assign(:departments, Employees.list_departments())
     |> assign(:employee_options, Hris.Scheduling.employee_options())
     |> assign(
       :start_form,
       to_form(%{"employee_id" => params["employee_id"] || "", "start_on" => ""}, as: :start)
     )
     |> load_data()}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    filters = socket.assigns.filters

    entries =
      Onboarding.list_onboardings(
        actor: user,
        status: filters["status"],
        department_id: parse_id(filters["department_id"]),
        overdue: filters["overdue"] == "true",
        recent: filters["recent"] == "true",
        search: filters["search"]
      )

    assign(socket, :entries, entries)
  end

  defp parse_id(value) do
    case Integer.parse(to_string(value)) do
      {id, ""} -> id
      _ -> nil
    end
  end

  @impl true
  def handle_event("filter", %{"filters" => params}, socket) do
    filters = Map.merge(socket.assigns.filters, params)
    {:noreply, socket |> assign(:filters, filters) |> load_data()}
  end

  def handle_event("start", %{"start" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Onboarding.start_onboarding(user, params["employee_id"], params) do
      {:ok, onboarding} ->
        {:noreply,
         socket
         |> put_flash(:info, "Onboarding #{onboarding.snapshot_name} dimulai.")
         |> push_navigate(to: ~p"/hr/onboarding/#{onboarding.id}")}

      {:error, {:already_running, onboarding}} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message({:already_running, onboarding}))
         |> push_navigate(to: ~p"/hr/onboarding/#{onboarding.id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/onboarding">
      <.header>
        Onboarding
        <:subtitle>
          Checklist kesiapan karyawan baru: kontrak, dokumen, akun, shift, APD,
          pengenalan, dan pelatihan wajib — satu daftar yang sama untuk HR,
          atasan, dan karyawan.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-onboarding"
            report="onboarding"
            params={
              %{
                "status" => @filters["status"],
                "department_id" => @filters["department_id"],
                "date_from" => @filters["date_from"],
                "date_to" => @filters["date_to"]
              }
            }
            datasets={[{"daftar", "Daftar Onboarding"}, {"tugas", "Tugas"}]}
            pdf_note="PDF hanya daftar onboarding; rincian tugas hanya CSV/XLSX. Tanpa catatan/alasan."
          />
        </:actions>
      </.header>

      <div class="flex flex-wrap gap-2">
        <.link
          :if={@can_manage}
          navigate={~p"/hr/onboarding/template"}
          id="onboarding-template-link"
          class="btn btn-outline min-h-11"
        >
          <.icon name="hero-clipboard-document-list" class="size-5" /> Template Checklist
        </.link>
      </div>

      <section :if={@can_manage} id="onboarding-start" class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-1 font-semibold">Mulai Onboarding Manual</h2>
        <p class="pb-3 text-sm text-base-content/70">
          Untuk karyawan yang dibuat manual, hasil impor, transfer departemen, atau
          susulan. Konversi rekrutmen memulai onboarding otomatis.
        </p>
        <.form
          for={@start_form}
          id="onboarding-start-form"
          phx-submit="start"
          class="grid gap-3 sm:grid-cols-3"
        >
          <.input
            field={@start_form[:employee_id]}
            type="select"
            label="Karyawan"
            prompt="— pilih karyawan —"
            options={@employee_options}
            required
          />
          <.input
            field={@start_form[:start_on]}
            type="date"
            label="Tanggal mulai kerja (kosong = tanggal masuk)"
          />
          <div class="flex items-end">
            <button type="submit" id="onboarding-start-submit" class="btn btn-primary min-h-11">
              Mulai Onboarding
            </button>
          </div>
        </.form>
      </section>

      <section class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Daftar Onboarding</h2>

        <.form
          for={to_form(@filters, as: :filters)}
          id="onboarding-filters"
          phx-change="filter"
          class="grid gap-3 pb-4 sm:grid-cols-2 lg:grid-cols-4"
        >
          <.input
            name="filters[search]"
            value={@filters["search"]}
            label="Cari nama"
            phx-debounce="300"
          />
          <.input
            name="filters[status]"
            value={@filters["status"]}
            type="select"
            label="Status"
            prompt="Semua status"
            options={
              for status <- EmployeeOnboarding.statuses(),
                  do: {EmployeeOnboarding.status_label(status), status}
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
            name="filters[overdue]"
            value={@filters["overdue"]}
            type="select"
            label="Lewat tenggat"
            prompt="Semua"
            options={[{"Ada tugas lewat tenggat", "true"}]}
          />
          <.input
            name="filters[recent]"
            value={@filters["recent"]}
            type="select"
            label="Mulai"
            prompt="Semua waktu"
            options={[{"30 hari terakhir", "true"}]}
          />
          <.input
            name="filters[date_from]"
            value={@filters["date_from"]}
            type="date"
            label="Laporan: mulai dari"
          />
          <.input
            name="filters[date_to]"
            value={@filters["date_to"]}
            type="date"
            label="Laporan: mulai sampai"
          />
        </.form>

        <p :if={@entries == []} id="onboarding-empty" class="text-sm">
          Belum ada onboarding yang cocok. Onboarding dimulai otomatis saat konversi
          rekrutmen, atau manual lewat formulir di atas.
        </p>

        <ul class="space-y-2">
          <li :for={entry <- @entries}>
            <.link
              navigate={~p"/hr/onboarding/#{entry.onboarding.id}"}
              id={"onboarding-#{entry.onboarding.id}"}
              class="block rounded-box bg-base-100 p-3 ring-1 ring-base-300/60 hover:ring-primary/40"
            >
              <div class="flex flex-wrap items-center justify-between gap-2">
                <span class="font-semibold">{entry.onboarding.snapshot_name}</span>
                <.onboarding_status_badge status={entry.onboarding.status} />
              </div>
              <p class="text-sm opacity-80">
                {entry.onboarding.snapshot_department || "Tanpa departemen"} · {entry.onboarding.snapshot_position ||
                  "Tanpa jabatan"} · mulai {Onboarding.format_date(entry.onboarding.start_on)} · {EmployeeOnboarding.source_label(
                  entry.onboarding.source
                )}
              </p>
              <div class="pt-2">
                <.progress_bar entry={entry} />
              </div>
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
