defmodule HrisWeb.Hr.PositionLive.Index do
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Employees.Position

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Jabatan")
     |> assign(:departments, Employees.list_departments())
     |> assign(:editing, nil)
     |> assign_form(Employees.change_position(%Position{}))
     |> stream(:positions, Employees.list_positions())}
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset))

  @impl true
  def handle_event("validate", %{"position" => params}, socket) do
    changeset =
      (socket.assigns.editing || %Position{})
      |> Employees.change_position(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"position" => params}, socket) do
    result =
      case socket.assigns.editing do
        nil -> Employees.create_position(params)
        position -> Employees.update_position(position, params)
      end

    case result do
      {:ok, position} ->
        {:noreply,
         socket
         |> put_flash(:info, "Jabatan #{position.name} disimpan.")
         |> assign(:editing, nil)
         |> assign_form(Employees.change_position(%Position{}))
         |> stream(:positions, Employees.list_positions(), reset: true)}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    position = Employees.get_position!(id)

    {:noreply,
     socket
     |> assign(:editing, position)
     |> assign_form(Employees.change_position(position))}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign_form(Employees.change_position(%Position{}))}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    position = Employees.get_position!(id)
    {:ok, _} = Employees.delete_position(position)

    {:noreply,
     socket
     |> put_flash(:info, "Jabatan #{position.name} dihapus.")
     |> stream_delete(:positions, position)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/jabatan">
      <.header>
        Jabatan
        <:subtitle>FR-01 — dikelola HR, terikat ke departemen.</:subtitle>
      </.header>

      <.form for={@form} id="position-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:name]} label="Nama jabatan" required />
        <.input
          field={@form[:department_id]}
          type="select"
          label="Departemen"
          prompt="— belum ditetapkan —"
          options={Enum.map(@departments, &{&1.name, &1.id})}
        />
        <div class="flex gap-3 pt-2">
          <.button variant="primary" phx-disable-with="Menyimpan...">
            {if @editing, do: "Simpan Perubahan", else: "Tambah Jabatan"}
          </.button>
          <button :if={@editing} type="button" phx-click="cancel_edit" class="btn btn-ghost">
            Batal
          </button>
        </div>
      </.form>

      <.table id="positions" rows={@streams.positions}>
        <:col :let={{_id, position}} label="Jabatan">{position.name}</:col>
        <:col :let={{_id, position}} label="Departemen">
          {position.department && position.department.name}
        </:col>
        <:action :let={{_id, position}}>
          <button phx-click="edit" phx-value-id={position.id}>Edit</button>
        </:action>
        <:action :let={{_id, position}}>
          <button
            phx-click="delete"
            phx-value-id={position.id}
            data-confirm="Hapus jabatan ini?"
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
