defmodule HrisWeb.Hr.EmployeeLive.Show do
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Employees.Employee

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    employee = Employees.get_employee!(id)

    {:ok,
     socket
     |> assign(:page_title, employee.name)
     |> assign(:employee, employee)}
  end

  defp fmt_date(nil), do: "—"
  defp fmt_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/karyawan">
      <.header>
        {@employee.name}
        <:subtitle>
          {Employee.status_label(@employee.status)}
          <span :if={Employee.in_probation?(@employee)} class="badge badge-warning">
            Dalam probation
          </span>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/karyawan/#{@employee}/edit"} class="btn btn-primary">
            Edit
          </.link>
          <.link navigate={~p"/hr/karyawan"} class="btn btn-ghost">Kembali</.link>
        </:actions>
      </.header>

      <.list>
        <:item title="Kode / NIK">{@employee.employee_code}</:item>
        <:item title="Status">{Employee.status_label(@employee.status)}</:item>
        <:item title="Departemen">{(@employee.department && @employee.department.name) || "—"}</:item>
        <:item title="Jabatan">{(@employee.position && @employee.position.name) || "—"}</:item>
        <:item title="Atasan langsung">
          {(@employee.supervisor && @employee.supervisor.name) || "—"}
        </:item>
        <:item title="Tanggal masuk">{fmt_date(@employee.hire_date)}</:item>
        <:item :if={@employee.status == "tetap"} title="Probation sampai">
          {fmt_date(@employee.probation_until)}
        </:item>
        <:item :if={@employee.status == "kontrak"} title="Kontrak sampai">
          {fmt_date(@employee.contract_until)}
        </:item>
        <:item title="Akun login">{(@employee.user && @employee.user.email) || "—"}</:item>
        <:item title="Aktif">{if @employee.active, do: "Ya", else: "Tidak"}</:item>
      </.list>
    </Layouts.app>
    """
  end
end
