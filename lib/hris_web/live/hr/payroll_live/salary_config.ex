defmodule HrisWeb.Hr.PayrollLive.SalaryConfig do
  @moduledoc """
  Konfigurasi gaji per karyawan (FR-07), izin salary_config.manage.
  Kolom kosong = belum diisi (bukan nol); isi 0 bila komponen memang
  tidak ada. Tidak ada angka bawaan/demo.
  """
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Employees.Employee
  alias Hris.Payroll
  alias Hris.Payroll.SalaryConfig

  @impl true
  def mount(params, _session, socket) do
    employees = Employees.list_employees()
    selected = select_employee(employees, params["employee_id"])

    {:ok,
     socket
     |> assign(:page_title, "Konfigurasi Gaji")
     |> assign(:employees, employees)
     |> assign_selected(selected)}
  end

  defp select_employee(employees, nil), do: List.first(employees)

  defp select_employee(employees, id) do
    Enum.find(employees, &(to_string(&1.id) == to_string(id))) || List.first(employees)
  end

  defp assign_selected(socket, nil) do
    socket |> assign(:selected, nil) |> assign(:form, nil) |> assign(:missing_reasons, [])
  end

  defp assign_selected(socket, employee) do
    config = Payroll.get_salary_config(employee.id) || %SalaryConfig{employee_id: employee.id}

    socket
    |> assign(:selected, employee)
    |> assign(:form, to_form(Payroll.change_salary_config(config), as: :salary_config))
    |> assign(
      :missing_reasons,
      Payroll.missing_config_reasons(employee, Payroll.get_salary_config(employee.id))
    )
  end

  @impl true
  def handle_event("select_employee", %{"employee_id" => id}, socket) do
    {:noreply, assign_selected(socket, select_employee(socket.assigns.employees, id))}
  end

  def handle_event("save", %{"salary_config" => attrs}, socket) do
    case Payroll.upsert_salary_config(socket.assigns.selected, attrs) do
      {:ok, _config} ->
        {:noreply,
         socket
         |> put_flash(:info, "Konfigurasi gaji tersimpan.")
         |> assign_selected(socket.assigns.selected)}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Konfigurasi gaji tidak valid (nominal tidak boleh negatif).")
         |> assign(:form, to_form(changeset, as: :salary_config))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian">
      <.header>
        Konfigurasi Gaji Karyawan
        <:subtitle>
          FR-07 — diisi HR per karyawan. Kosong berarti belum diisi, bukan nol;
          isi 0 bila komponen memang tidak ada.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/penggajian"} class="btn btn-ghost">Kembali ke Penggajian</.link>
        </:actions>
      </.header>

      <div :if={@employees == []} id="no-employees" class="alert alert-warning">
        <p>Belum ada data karyawan.</p>
      </div>

      <div :if={@selected} class="space-y-4">
        <form id="select-employee-form" phx-change="select_employee">
          <label class="fieldset">
            <span class="label">Karyawan</span>
            <select name="employee_id" class="select w-full max-w-md">
              <option
                :for={employee <- @employees}
                value={employee.id}
                selected={employee.id == @selected.id}
              >
                {employee.name} ({employee.employee_code}) — {Employee.status_label(employee.status)}
              </option>
            </select>
          </label>
        </form>

        <div :if={@missing_reasons != []} id="missing-config-warning" class="alert alert-warning">
          <p>
            Konfigurasi {@selected.name} belum lengkap: {Enum.join(@missing_reasons, "; ")}.
            Karyawan ini tidak akan dibuatkan slip sampai dilengkapi.
          </p>
        </div>
        <div :if={@missing_reasons == []} id="config-complete" class="alert alert-success">
          <p>Konfigurasi gaji {@selected.name} lengkap untuk payroll.</p>
        </div>

        <.form for={@form} id="salary-config-form" phx-submit="save" class="space-y-2 max-w-md">
          <.input
            :if={@selected.status != "harian"}
            field={@form[:basic_salary]}
            type="number"
            label="Gaji pokok (Rp/bulan)"
            min="0"
          />
          <.input
            :if={@selected.status != "harian"}
            field={@form[:allowance]}
            type="number"
            label="Tunjangan (Rp/bulan)"
            min="0"
          />
          <.input
            :if={@selected.status == "harian"}
            field={@form[:daily_wage]}
            type="number"
            label="Upah harian (Rp/hari hadir)"
            min="0"
          />
          <.input
            field={@form[:meal_daily_rate]}
            type="number"
            label="Uang makan (Rp/hari hadir)"
            min="0"
          />
          <.input
            field={@form[:transport_daily_rate]}
            type="number"
            label="Uang transport (Rp/hari hadir)"
            min="0"
          />
          <.input
            :if={@selected.status == "harian"}
            field={@form[:bpjs_full_enrolled]}
            type="checkbox"
            label="Terdaftar BPJS program lain selain JKK/JKM (OI-08)"
          />
          <.button>Simpan Konfigurasi</.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
