defmodule HrisWeb.Hr.DepartmentLive.Index do
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Employees.Department

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Departemen")
     |> assign(:editing, nil)
     |> assign_form(Employees.change_department(%Department{}))
     |> stream(:departments, Employees.list_departments())}
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset))

  @impl true
  def handle_event("validate", %{"department" => params}, socket) do
    changeset =
      (socket.assigns.editing || %Department{})
      |> Employees.change_department(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"department" => params}, socket) do
    result =
      case socket.assigns.editing do
        nil -> Employees.create_department(params)
        department -> Employees.update_department(department, params)
      end

    case result do
      {:ok, department} ->
        {:noreply,
         socket
         |> put_flash(:info, "Departemen #{department.name} disimpan.")
         |> assign(:editing, nil)
         |> assign_form(Employees.change_department(%Department{}))
         |> stream(:departments, Employees.list_departments(), reset: true)}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    department = Employees.get_department!(id)

    {:noreply,
     socket
     |> assign(:editing, department)
     |> assign_form(Employees.change_department(department))}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign_form(Employees.change_department(%Department{}))}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    department = Employees.get_department!(id)
    {:ok, _} = Employees.delete_department(department)

    {:noreply,
     socket
     |> put_flash(:info, "Departemen #{department.name} dihapus.")
     |> stream_delete(:departments, department)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/departemen">
      <.header>
        Departemen
        <:subtitle>FR-01 — dikelola HR.</:subtitle>
      </.header>

      <.form for={@form} id="department-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:name]} label="Nama departemen" required />
        <div class="flex gap-3 pt-2">
          <.button variant="primary" phx-disable-with="Menyimpan...">
            {if @editing, do: "Simpan Perubahan", else: "Tambah Departemen"}
          </.button>
          <button :if={@editing} type="button" phx-click="cancel_edit" class="btn btn-ghost">
            Batal
          </button>
        </div>
      </.form>

      <.table id="departments" rows={@streams.departments}>
        <:col :let={{_id, department}} label="Nama">{department.name}</:col>
        <:action :let={{_id, department}}>
          <button phx-click="edit" phx-value-id={department.id}>Edit</button>
        </:action>
        <:action :let={{_id, department}}>
          <button
            phx-click="delete"
            phx-value-id={department.id}
            data-confirm="Hapus departemen ini?"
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
