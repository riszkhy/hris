defmodule HrisWeb.Hr.OffboardingLive.Index do
  @moduledoc """
  Daftar offboarding HR (FR-16 Sprint 18): `/hr/offboarding`,
  live_session offboarding.view/manage. Filter status/jenis
  keluar/departemen/lewat tenggat/hari terakhir 30 hari/cari
  nama, progres + badge akun belum dinonaktifkan, mulai manual
  (manage) dengan pratinjau peringatan keterkaitan, tautan
  template, Unduh Laporan (reports.export + offboarding.view).
  Pola tampilan onboarding hasil rapikan 859a350.
  """
  use HrisWeb, :live_view

  import HrisWeb.OffboardingComponents
  import HrisWeb.ReportExportComponents

  alias Hris.{Authorization, Employees, Offboarding}
  alias Hris.Offboarding.EmployeeOffboarding

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    start_params = %{
      "employee_id" => params["employee_id"] || "",
      "exit_type" => params["exit_type"] || "",
      "notice_on" => "",
      "effective_on" => params["effective_on"] || "",
      "notify_employee" => "true",
      "exit_reason_detail" => "",
      "maternity_ack_reason" => ""
    }

    {:ok,
     socket
     |> assign(:page_title, "Offboarding")
     |> assign(:can_manage, Offboarding.can_manage?(user))
     |> assign(
       :can_export,
       Authorization.can?(user, "reports.export") and
         Authorization.can?(user, "offboarding.view")
     )
     |> assign(:filters, %{
       "status" => params["status"] || "",
       "exit_type" => params["exit_type_filter"] || "",
       "department_id" => params["department_id"] || "",
       "overdue" => params["overdue"] || "",
       "effective_soon" => params["effective_soon"] || "",
       "search" => params["search"] || "",
       "date_from" => params["date_from"] || "",
       "date_to" => params["date_to"] || ""
     })
     |> assign(:departments, Employees.list_departments())
     |> assign(:employee_options, Offboarding.employee_options())
     |> assign(:start_params, start_params)
     |> assign(:start_form, to_form(start_params, as: :start))
     |> assign(:start_warnings, preview_warnings(start_params))
     |> load_data()}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    filters = socket.assigns.filters

    entries =
      Offboarding.list_offboardings(
        actor: user,
        status: filters["status"],
        exit_type: filters["exit_type"],
        department_id: parse_id(filters["department_id"]),
        overdue: filters["overdue"] == "true",
        effective_soon: filters["effective_soon"] == "true",
        search: filters["search"]
      )

    socket
    |> assign(:entries, entries)
    |> assign(:summary, %{
      total: length(entries),
      running: Enum.count(entries, &(&1.offboarding.status == "berjalan")),
      overdue: Enum.count(entries, &(&1.overdue_count > 0)),
      account_overdue: Enum.count(entries, & &1.account_overdue?)
    })
  end

  defp preview_warnings(%{"employee_id" => employee_id, "effective_on" => effective_on}) do
    with id when is_integer(id) <- parse_id(employee_id),
         {:ok, date} <- Date.from_iso8601(to_string(effective_on)) do
      Offboarding.warnings(id, date)
    else
      _ -> []
    end
  end

  defp preview_warnings(_params), do: []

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

  def handle_event("start_change", %{"start" => params}, socket) do
    start_params = Map.merge(socket.assigns.start_params, params)

    {:noreply,
     socket
     |> assign(:start_params, start_params)
     |> assign(:start_form, to_form(start_params, as: :start))
     |> assign(:start_warnings, preview_warnings(start_params))}
  end

  def handle_event("start", %{"start" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.start_offboarding(user, params["employee_id"], params) do
      {:ok, offboarding} ->
        {:noreply,
         socket
         |> put_flash(:info, "Offboarding #{offboarding.snapshot_name} dimulai.")
         |> push_navigate(to: ~p"/hr/offboarding/#{offboarding.id}")}

      {:error, {:already_running, offboarding}} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message({:already_running, offboarding}))
         |> push_navigate(to: ~p"/hr/offboarding/#{offboarding.id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/offboarding">
      <.header>
        Offboarding
        <:subtitle>
          Checklist proses keluar karyawan: serah terima, barang perusahaan,
          slip terakhir, paklaring, BPJS, dan pencabutan akses tepat waktu —
          satu daftar yang sama untuk HR, atasan, dan karyawan.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-offboarding"
            report="offboarding"
            params={
              %{
                "status" => @filters["status"],
                "exit_type" => @filters["exit_type"],
                "department_id" => @filters["department_id"],
                "date_from" => @filters["date_from"],
                "date_to" => @filters["date_to"]
              }
            }
            datasets={[{"daftar", "Daftar Offboarding"}, {"tugas", "Tugas"}]}
            pdf_note="PDF hanya daftar offboarding; rincian tugas hanya CSV/XLSX. Tanpa rincian alasan/catatan/snapshot cuti."
          />
        </:actions>
      </.header>

      <div :if={@can_manage} class="flex flex-wrap gap-2">
        <.link
          navigate={~p"/hr/offboarding/template"}
          id="offboarding-template-link"
          class="btn btn-outline min-h-11 w-full sm:w-auto"
        >
          <.icon name="hero-clipboard-document-list" class="size-5" /> Template Checklist
        </.link>
      </div>

      <section
        id="offboarding-summary"
        aria-label="Ringkasan offboarding yang tampil"
        class="grid grid-cols-2 gap-3 lg:grid-cols-4"
      >
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Berjalan</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.running}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Ada lewat tenggat</p>
          <p class={[
            "pt-1 text-2xl font-bold tabular-nums",
            if(@summary.overdue > 0, do: "text-error", else: "text-primary")
          ]}>
            {@summary.overdue}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Akun belum dinonaktifkan</p>
          <p class={[
            "pt-1 text-2xl font-bold tabular-nums",
            if(@summary.account_overdue > 0, do: "text-error", else: "text-primary")
          ]}>
            {@summary.account_overdue}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Total tampil</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.total}</p>
        </div>
      </section>

      <section :if={@can_manage} id="offboarding-start" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Mulai Offboarding</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Pemicu manual HR sejak keputusan keluar tercatat. Memulai tidak
          menonaktifkan akun/karyawan; pencabutan akses dilakukan dari detail
          sesudah hari terakhir. Rincian alasan hanya terlihat HR manage.
        </p>
        <.form
          for={@start_form}
          id="offboarding-start-form"
          phx-change="start_change"
          phx-submit="start"
          class="grid items-end gap-3 md:grid-cols-2 lg:grid-cols-3"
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
            field={@start_form[:exit_type]}
            type="select"
            label="Jenis keluar"
            prompt="— pilih jenis —"
            options={
              for type <- EmployeeOffboarding.exit_types(),
                  do: {EmployeeOffboarding.exit_type_label(type), type}
            }
            required
          />
          <.input
            field={@start_form[:effective_on]}
            type="date"
            label="Hari kerja terakhir"
            required
          />
          <.input
            field={@start_form[:notice_on]}
            type="date"
            label="Tanggal pemberitahuan (opsional)"
          />
          <.input
            field={@start_form[:notify_employee]}
            type="checkbox"
            label="Kabari karyawan (tidak berlaku untuk meninggal)"
          />
          <div class="flex items-end">
            <button
              type="submit"
              id="offboarding-start-submit"
              class="btn btn-primary min-h-11 w-full md:w-auto"
            >
              Mulai Offboarding
            </button>
          </div>
          <div class="md:col-span-2 lg:col-span-3">
            <.input
              field={@start_form[:exit_reason_detail]}
              type="textarea"
              label="Rincian alasan (opsional, hanya HR manage)"
              rows="2"
            />
          </div>
          <div
            :if={Enum.any?(@start_warnings, &(&1.kind == :maternity_leave))}
            class="md:col-span-2 lg:col-span-3"
            id="maternity-ack-field"
          >
            <.input
              field={@start_form[:maternity_ack_reason]}
              type="textarea"
              label="Alasan melanjutkan meski peringatan cuti melahirkan/keguguran (wajib) [konfirmasi HR/ahli]"
              rows="2"
            />
          </div>
        </.form>
        <div :if={@start_warnings != []} class="pt-4">
          <.warnings_panel warnings={@start_warnings} />
        </div>
      </section>

      <section class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
          <h2 class="text-lg font-semibold tracking-tight">Daftar Offboarding</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {@summary.total} tampil
          </span>
        </div>

        <.form
          for={to_form(@filters, as: :filters)}
          id="offboarding-filters"
          phx-change="filter"
          class="grid gap-3 pb-4 sm:grid-cols-2 lg:grid-cols-4"
        >
          <div class="lg:col-span-2">
            <.input
              name="filters[search]"
              value={@filters["search"]}
              label="Cari nama"
              phx-debounce="300"
            />
          </div>
          <.input
            name="filters[status]"
            value={@filters["status"]}
            type="select"
            label="Status"
            prompt="Semua status"
            options={
              for status <- EmployeeOffboarding.statuses(),
                  do: {EmployeeOffboarding.status_label(status), status}
            }
          />
          <.input
            name="filters[exit_type]"
            value={@filters["exit_type"]}
            type="select"
            label="Jenis keluar"
            prompt="Semua jenis"
            options={
              for type <- EmployeeOffboarding.exit_types(),
                  do: {EmployeeOffboarding.exit_type_label(type), type}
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
            name="filters[effective_soon]"
            value={@filters["effective_soon"]}
            type="select"
            label="Hari terakhir"
            prompt="Semua waktu"
            options={[{"30 hari ke depan", "true"}]}
          />
          <.input
            name="filters[date_from]"
            value={@filters["date_from"]}
            type="date"
            label="Laporan: hari terakhir dari"
          />
          <.input
            name="filters[date_to]"
            value={@filters["date_to"]}
            type="date"
            label="Laporan: hari terakhir sampai"
          />
        </.form>

        <div
          :if={@entries == []}
          id="offboarding-empty"
          class="rounded-box bg-base-100 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
        >
          <.icon
            name="hero-clipboard-document-check"
            class="mx-auto size-10 text-base-content/40"
          />
          <p class="mx-auto max-w-md pt-2 text-sm leading-relaxed text-base-content/70">
            Belum ada offboarding yang cocok. Proses keluar dimulai manual oleh
            HR lewat formulir di atas sejak keputusan keluar tercatat.
          </p>
        </div>

        <ul class="space-y-3">
          <li :for={entry <- @entries}>
            <.link
              navigate={~p"/hr/offboarding/#{entry.offboarding.id}"}
              id={"offboarding-#{entry.offboarding.id}"}
              class="block rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 transition hover:shadow-sm hover:ring-primary/40 focus-visible:ring-2 focus-visible:ring-primary focus-visible:outline-none"
            >
              <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
                <span class="min-w-0 font-semibold break-words">{entry.offboarding.snapshot_name}</span>
                <.offboarding_status_badge status={entry.offboarding.status} />
              </div>
              <p class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
                {entry.offboarding.snapshot_department || "Tanpa departemen"} · {entry.offboarding.snapshot_position ||
                  "Tanpa jabatan"} · {EmployeeOffboarding.exit_type_label(entry.offboarding.exit_type)} · hari terakhir {Offboarding.format_date(
                  entry.offboarding.effective_on
                )}
              </p>
              <div class="pt-3">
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
