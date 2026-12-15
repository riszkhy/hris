defmodule HrisWeb.Hr.EmployeeLive.Form do
  use HrisWeb, :live_view

  alias Hris.{Accounts, Employees}
  alias Hris.Employees.Employee

  @impl true
  def mount(params, _session, socket) do
    socket =
      socket
      |> assign(:departments, Employees.list_departments())
      |> assign(:positions, Employees.list_positions())
      |> assign(:users, Accounts.list_users())

    case socket.assigns.live_action do
      :new ->
        {:ok,
         socket
         |> assign(:page_title, "Tambah Karyawan")
         |> assign(:employee, %Employee{})
         |> assign(:supervisors, Employees.supervisor_options())
         |> assign_form(Employees.change_employee(%Employee{}))}

      :edit ->
        employee = Employees.get_employee!(params["id"])

        {:ok,
         socket
         |> assign(:page_title, "Edit Karyawan")
         |> assign(:employee, employee)
         |> assign(:supervisors, Employees.supervisor_options(employee.id))
         |> assign_form(Employees.change_employee(employee))}
    end
  end

  defp assign_form(socket, changeset) do
    assign(socket, :form, to_form(changeset))
  end

  # Field probation/kontrak hanya tampil untuk status yang relevan;
  # kosongkan nilainya bila status berubah agar tidak tersisa di DB.
  defp normalize(params) do
    params
    |> then(fn p ->
      if p["status"] != "tetap", do: Map.put(p, "probation_until", nil), else: p
    end)
    |> then(fn p ->
      if p["status"] != "kontrak", do: Map.put(p, "contract_until", nil), else: p
    end)
  end

  @impl true
  def handle_event("validate", %{"employee" => params}, socket) do
    params = normalize(params)

    changeset =
      socket.assigns.employee
      |> Employees.change_employee(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"employee" => params}, socket) do
    save(socket, socket.assigns.live_action, normalize(params))
  end

  defp save(socket, :new, params) do
    case Employees.create_employee(params) do
      {:ok, employee} ->
        {:noreply,
         socket
         |> put_flash(:info, "Karyawan #{employee.name} ditambahkan.")
         |> push_navigate(to: ~p"/hr/karyawan/#{employee}")}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp save(socket, :edit, params) do
    case Employees.update_employee(socket.assigns.employee, params) do
      {:ok, employee} ->
        {:noreply,
         socket
         |> put_flash(:info, "Karyawan #{employee.name} diperbarui.")
         |> push_navigate(to: ~p"/hr/karyawan/#{employee}")}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/karyawan">
      <.header>
        {@page_title}
        <:subtitle>
          Probation hanya untuk calon Tetap (PKWTT); Kontrak (PKWT) tanpa probation.
        </:subtitle>
      </.header>

      <.form for={@form} id="employee-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:name]} label="Nama" required />
        <.input field={@form[:employee_code]} label="Kode / NIK karyawan" required />
        <.input
          field={@form[:status]}
          type="select"
          label="Status"
          options={[{"Tetap", "tetap"}, {"Kontrak", "kontrak"}, {"Harian", "harian"}]}
        />
        <.input field={@form[:hire_date]} type="date" label="Tanggal masuk" required />
        <.input
          :if={@form[:status].value == "tetap"}
          field={@form[:probation_until]}
          type="date"
          label="Probation sampai (calon Tetap saja)"
        />
        <.input
          :if={@form[:status].value == "kontrak"}
          field={@form[:contract_until]}
          type="date"
          label="Kontrak sampai (Kontrak saja)"
        />
        <.input
          field={@form[:department_id]}
          type="select"
          label="Departemen"
          prompt="— belum ditetapkan —"
          options={Enum.map(@departments, &{&1.name, &1.id})}
        />
        <.input
          field={@form[:position_id]}
          type="select"
          label="Jabatan"
          prompt="— belum ditetapkan —"
          options={Enum.map(@positions, &{&1.name, &1.id})}
        />
        <.input
          field={@form[:supervisor_id]}
          type="select"
          label="Atasan langsung"
          prompt="— belum ditetapkan —"
          options={@supervisors}
        />
        <.input
          field={@form[:user_id]}
          type="select"
          label="Akun login terkait"
          prompt="— belum terhubung —"
          options={Enum.map(@users, &{&1.email, &1.id})}
        />
        <.input field={@form[:active]} type="checkbox" label="Aktif" />

        <div class="flex gap-3 pt-2">
          <.button variant="primary" phx-disable-with="Menyimpan...">Simpan</.button>
          <.link navigate={~p"/hr/karyawan"} class="btn btn-ghost">Batal</.link>
        </div>
      </.form>
    </Layouts.app>
    """
  end
end
