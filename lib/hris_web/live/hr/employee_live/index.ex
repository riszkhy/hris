defmodule HrisWeb.Hr.EmployeeLive.Index do
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Employees.Employee

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Data Karyawan")
     |> assign(:departments, Employees.list_departments())
     |> assign(:filter, %{"search" => "", "status" => "", "department_id" => ""})
     |> stream(:employees, Employees.list_employees())}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    employees =
      Employees.list_employees(
        search: filter["search"],
        status: filter["status"],
        department_id: filter["department_id"]
      )

    {:noreply,
     socket
     |> assign(:filter, filter)
     |> stream(:employees, employees, reset: true)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    employee = Employees.get_employee!(id)

    if Hris.Authorization.can?(socket.assigns.current_scope.user, "employees.delete") do
      {:ok, _} = Employees.delete_employee(employee)

      {:noreply,
       socket
       |> put_flash(:info, "Karyawan #{employee.name} dihapus.")
       |> stream_delete(:employees, employee)}
    else
      {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin menghapus karyawan.")}
    end
  end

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
        </div>
      </.form>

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
    </Layouts.app>
    """
  end
end
