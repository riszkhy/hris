defmodule HrisWeb.Hr.EmployeeLive.Index do
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Employees
  alias Hris.Employees.Employee

  @impl true
  def mount(_params, _session, socket) do
    employees = Employees.list_employees()

    {:ok,
     socket
     |> assign(:page_title, "Data Karyawan")
     |> assign(:departments, Employees.list_departments())
     # "active" kosong = semua (Sprint 11 export); "true"/"false"
     # menyaring layar dan laporan data karyawan yang sama.
     |> assign(:filter, %{
       "search" => "",
       "status" => "",
       "department_id" => "",
       "active" => ""
     })
     # List terpisah untuk kartu mobile; stream hanya dirender sekali (tabel desktop).
     |> assign(:employee_list, employees)
     |> stream(:employees, employees)}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    filter = Map.merge(socket.assigns.filter, filter)

    employees =
      Employees.list_employees(
        search: filter["search"],
        status: filter["status"],
        department_id: filter["department_id"],
        active: parse_active(filter["active"])
      )

    {:noreply,
     socket
     |> assign(:filter, filter)
     |> assign(:employee_list, employees)
     |> stream(:employees, employees, reset: true)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    employee = Employees.get_employee!(id)

    if Hris.Authorization.can?(socket.assigns.current_scope.user, "employees.delete") do
      case Employees.delete_employee(employee) do
        {:ok, _} ->
          {:noreply,
           socket
           |> put_flash(:info, "Karyawan #{employee.name} dihapus.")
           |> assign(
             :employee_list,
             Enum.reject(socket.assigns.employee_list, &(&1.id == employee.id))
           )
           |> stream_delete(:employees, employee)}

        {:error, :has_documents} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Karyawan #{employee.name} punya arsip dokumen, jadi tidak bisa dihapus " <>
               "permanen. Nonaktifkan karyawan saja; dokumennya tetap tersimpan."
           )}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, "Menghapus karyawan gagal, coba lagi.")}
      end
    else
      {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin menghapus karyawan.")}
    end
  end

  defp parse_active("true"), do: true
  defp parse_active("false"), do: false
  defp parse_active(_other), do: nil

  defp status_badge(assigns) do
    ~H"""
    <span class="badge badge-outline">{Employee.status_label(@status)}</span>
    <span :if={Employee.in_probation?(@employee)} class="badge badge-warning">
      Dalam probation
    </span>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/karyawan">
      <.header>
        Data Karyawan
        <:subtitle>FR-01 — dikelola HR. Status: Tetap / Kontrak / Harian.</:subtitle>
        <:actions>
          <.link
            :if={Hris.Authorization.can?(@current_scope.user, "employees.create")}
            navigate={~p"/hr/karyawan/baru"}
            class="btn btn-primary"
            id="new-employee"
          >
            Tambah Karyawan
          </.link>
        </:actions>
      </.header>

      <.form for={%{}} as={:filter} id="employee-filter" phx-change="filter">
        <div class="flex flex-wrap gap-3">
          <.input
            name="filter[search]"
            value={@filter["search"]}
            label="Cari nama / kode"
            placeholder="Nama atau kode karyawan"
          />
          <.input
            name="filter[status]"
            value={@filter["status"]}
            type="select"
            label="Status"
            prompt="Semua status"
            options={[{"Tetap", "tetap"}, {"Kontrak", "kontrak"}, {"Harian", "harian"}]}
          />
          <.input
            name="filter[department_id]"
            value={@filter["department_id"]}
            type="select"
            label="Departemen"
            prompt="Semua departemen"
            options={Enum.map(@departments, &{&1.name, &1.id})}
          />
          <.input
            name="filter[active]"
            value={@filter["active"]}
            type="select"
            label="Keaktifan"
            prompt="Semua (aktif & nonaktif)"
            options={[{"Aktif", "true"}, {"Nonaktif", "false"}]}
          />
        </div>
      </.form>

      <div class="mt-3">
        <.report_export_button
          :if={Hris.Authorization.can?(@current_scope.user, "reports.export")}
          id="unduh-laporan-karyawan"
          report="karyawan"
          params={@filter}
        />
      </div>

      <%!-- HP: kartu per karyawan, aksi mudah disentuh (poles mobile 16 Des 2026) --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={employee <- @employee_list}
          id={"employee-mobile-#{employee.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <.link navigate={~p"/hr/karyawan/#{employee}"} class="link font-semibold">
            {employee.name}
          </.link>
          <p class="mt-1 flex flex-wrap gap-1">
            <.status_badge status={employee.status} employee={employee} />
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Kode</dt>
              <dd>{employee.employee_code}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Departemen</dt>
              <dd>{(employee.department && employee.department.name) || "-"}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Jabatan</dt>
              <dd>{(employee.position && employee.position.name) || "-"}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Atasan</dt>
              <dd>{(employee.supervisor && employee.supervisor.name) || "-"}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Aktif</dt>
              <dd>{if employee.active, do: "Ya", else: "Tidak"}</dd>
            </div>
          </dl>
          <div class="mt-3 flex gap-2 border-t border-base-300 pt-3">
            <.link
              :if={Hris.Authorization.can?(@current_scope.user, "employees.update")}
              navigate={~p"/hr/karyawan/#{employee}/edit"}
              id={"edit-employee-mobile-#{employee.id}"}
              class="btn btn-outline min-h-11 flex-1"
            >
              Edit
            </.link>
            <button
              :if={Hris.Authorization.can?(@current_scope.user, "employees.delete")}
              id={"delete-employee-mobile-#{employee.id}"}
              phx-click="delete"
              phx-value-id={employee.id}
              data-confirm="Hapus karyawan ini?"
              class="btn btn-outline btn-error min-h-11 flex-1"
            >
              Hapus
            </button>
          </div>
        </article>
        <p :if={@employee_list == []} class="text-sm text-base-content/60">
          Tidak ada karyawan yang cocok dengan filter.
        </p>
      </div>

      <div class="hidden md:block">
        <.table id="employees" rows={@streams.employees}>
          <:col :let={{_id, employee}} label="Nama">
            <.link navigate={~p"/hr/karyawan/#{employee}"} class="link">{employee.name}</.link>
          </:col>
          <:col :let={{_id, employee}} label="Kode">{employee.employee_code}</:col>
          <:col :let={{_id, employee}} label="Status">
            <.status_badge status={employee.status} employee={employee} />
          </:col>
          <:col :let={{_id, employee}} label="Departemen">
            {employee.department && employee.department.name}
          </:col>
          <:col :let={{_id, employee}} label="Jabatan">
            {employee.position && employee.position.name}
          </:col>
          <:col :let={{_id, employee}} label="Atasan">
            {employee.supervisor && employee.supervisor.name}
          </:col>
          <:col :let={{_id, employee}} label="Aktif">
            {if employee.active, do: "Ya", else: "Tidak"}
          </:col>
          <:action :let={{_id, employee}}>
            <.link
              :if={Hris.Authorization.can?(@current_scope.user, "employees.update")}
              navigate={~p"/hr/karyawan/#{employee}/edit"}
            >
              Edit
            </.link>
          </:action>
          <:action :let={{_id, employee}}>
            <button
              :if={Hris.Authorization.can?(@current_scope.user, "employees.delete")}
              phx-click="delete"
              phx-value-id={employee.id}
              data-confirm="Hapus karyawan ini?"
              class="text-error"
            >
              Hapus
            </button>
          </:action>
        </.table>
      </div>
    </Layouts.app>
    """
  end
end
