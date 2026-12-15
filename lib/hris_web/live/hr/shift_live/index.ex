defmodule HrisWeb.Hr.ShiftLive.Index do
  use HrisWeb, :live_view

  alias Hris.Scheduling
  alias Hris.Scheduling.Shift

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Shift")
     |> assign(:editing, nil)
     |> assign_form(Scheduling.change_shift(%Shift{}))
     |> stream(:shifts, Scheduling.list_shifts())}
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset))

  @impl true
  def handle_event("validate", %{"shift" => params}, socket) do
    changeset =
      (socket.assigns.editing || %Shift{})
      |> Scheduling.change_shift(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"shift" => params}, socket) do
    result =
      case socket.assigns.editing do
        nil -> Scheduling.create_shift(params)
        shift -> Scheduling.update_shift(shift, params)
      end

    case result do
      {:ok, shift} ->
        {:noreply,
         socket
         |> put_flash(:info, "Shift #{shift.name} disimpan.")
         |> assign(:editing, nil)
         |> assign_form(Scheduling.change_shift(%Shift{}))
         |> stream(:shifts, Scheduling.list_shifts(), reset: true)}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    shift = Scheduling.get_shift!(id)

    {:noreply,
     socket
     |> assign(:editing, shift)
     |> assign_form(Scheduling.change_shift(shift))}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign_form(Scheduling.change_shift(%Shift{}))}
  end

  def handle_event("deactivate", %{"id" => id}, socket) do
    shift = Scheduling.get_shift!(id)
    {:ok, shift} = Scheduling.deactivate_shift(shift)

    {:noreply,
     socket
     |> put_flash(:info, "Shift #{shift.name} dinonaktifkan.")
     |> stream(:shifts, Scheduling.list_shifts(), reset: true)}
  end

  def handle_event("reactivate", %{"id" => id}, socket) do
    shift = Scheduling.get_shift!(id)
    {:ok, shift} = Scheduling.reactivate_shift(shift)

    {:noreply,
     socket
     |> put_flash(:info, "Shift #{shift.name} diaktifkan kembali.")
     |> stream(:shifts, Scheduling.list_shifts(), reset: true)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/shift">
      <.header>
        Shift
        <:subtitle>
          FR-02 — 3 shift produksi terkonfirmasi, istirahat 1 jam (kerja efektif 7 jam/shift).
          Jam non-shift masih TBD (OI-02); pola rotasi TBD (OI-03); hari kerja TBD (OI-04).
        </:subtitle>
      </.header>

      <.form for={@form} id="shift-form" phx-change="validate" phx-submit="save">
        <div class="flex flex-wrap gap-3">
          <.input field={@form[:name]} label="Nama shift" required />
          <.input
            field={@form[:kind]}
            type="select"
            label="Jenis"
            options={[{"Produksi", "produksi"}, {"Non-shift", "non_shift"}]}
          />
          <.input field={@form[:start_time]} type="time" label="Jam mulai" />
          <.input field={@form[:end_time]} type="time" label="Jam selesai" />
          <.input field={@form[:break_minutes]} type="number" label="Istirahat (menit)" min="0" />
          <.input field={@form[:active]} type="checkbox" label="Aktif" />
        </div>
        <p class="text-sm opacity-70 pt-2">
          Jam wajib untuk shift produksi. Untuk non-shift, jam boleh dikosongkan
          sampai diputuskan (TBD, OI-02) — jangan diisi jam karangan.
          Shift yang sudah dipakai penugasan tidak dihapus, hanya dinonaktifkan.
        </p>
        <div class="flex gap-3 pt-2">
          <.button variant="primary" phx-disable-with="Menyimpan...">
            {if @editing, do: "Simpan Perubahan", else: "Tambah Shift"}
          </.button>
          <button :if={@editing} type="button" phx-click="cancel_edit" class="btn btn-ghost">
            Batal
          </button>
        </div>
      </.form>

      <.table id="shifts" rows={@streams.shifts}>
        <:col :let={{_id, shift}} label="Nama">{shift.name}</:col>
        <:col :let={{_id, shift}} label="Jenis">{Shift.kind_label(shift.kind)}</:col>
        <:col :let={{_id, shift}} label="Jam">
          {Shift.hours_label(shift)}
          <span :if={Shift.crosses_midnight?(shift)} class="badge badge-outline">
            Menyeberang tengah malam
          </span>
        </:col>
        <:col :let={{_id, shift}} label="Istirahat">{shift.break_minutes} menit</:col>
        <:col :let={{_id, shift}} label="Kerja efektif">{Shift.effective_label(shift)}</:col>
        <:col :let={{_id, shift}} label="Aktif">{if shift.active, do: "Ya", else: "Tidak"}</:col>
        <:action :let={{_id, shift}}>
          <button phx-click="edit" phx-value-id={shift.id}>Edit</button>
        </:action>
        <:action :let={{_id, shift}}>
          <button
            :if={shift.active}
            phx-click="deactivate"
            phx-value-id={shift.id}
            data-confirm="Nonaktifkan shift ini?"
          >
            Nonaktifkan
          </button>
          <button :if={!shift.active} phx-click="reactivate" phx-value-id={shift.id}>
            Aktifkan
          </button>
        </:action>
      </.table>
    </Layouts.app>
    """
  end
end
