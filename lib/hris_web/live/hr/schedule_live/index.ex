defmodule HrisWeb.Hr.ScheduleLive.Index do
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Scheduling
  alias Hris.Scheduling.ShiftAssignment

  @impl true
  def mount(_params, _session, socket) do
    today = Date.utc_today()

    {:ok,
     socket
     |> assign(:page_title, "Jadwal Shift")
     |> assign(:today, today)
     |> assign(:departments, Employees.list_departments())
     |> assign(:shifts, Scheduling.list_shifts())
     |> assign(:filter, %{"search" => "", "department_id" => "", "shift_id" => ""})
     |> assign(:closing, nil)
     |> assign(:replace, false)
     |> assign_form(Scheduling.change_assignment(%ShiftAssignment{}))
     |> assign_close_form(today)
     |> load_lists()}
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset))

  defp assign_close_form(socket, date) do
    assign(socket, :close_form, to_form(%{"until_date" => Date.to_iso8601(date)}, as: :close))
  end

  defp load_lists(socket) do
    filter = socket.assigns.filter
    today = socket.assigns.today

    opts = [
      search: filter["search"],
      department_id: filter["department_id"],
      shift_id: filter["shift_id"],
      today: today
    ]

    socket
    |> assign(:employee_options, Scheduling.employee_options())
    |> assign(:shift_options, Scheduling.shift_options())
    |> assign(
      :without_shift,
      Scheduling.list_employees_without_active_shift(
        search: filter["search"],
        department_id: filter["department_id"],
        today: today
      )
    )
    |> stream(:assignments, Scheduling.list_current_assignments(opts), reset: true)
    |> stream(:past_assignments, Scheduling.list_past_assignments(opts), reset: true)
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    {:noreply, socket |> assign(:filter, filter) |> load_lists()}
  end

  def handle_event("validate", %{"shift_assignment" => params}, socket) do
    changeset =
      %ShiftAssignment{}
      |> Scheduling.change_assignment(params)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(:replace, params["replace"] == "true")
     |> assign_form(changeset)}
  end

  def handle_event("save", %{"shift_assignment" => params}, socket) do
    {replace, params} = Map.pop(params, "replace")

    result =
      if replace == "true" do
        Scheduling.change_employee_shift(params)
      else
        Scheduling.create_assignment(params)
      end

    case result do
      {:ok, assignment} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Penugasan #{assignment.employee.name} ke shift #{assignment.shift.name} disimpan."
         )
         |> assign(:replace, false)
         |> assign_form(Scheduling.change_assignment(%ShiftAssignment{}))
         |> load_lists()}

      {:error, changeset} ->
        {:noreply, socket |> assign(:replace, replace == "true") |> assign_form(changeset)}
    end
  end

  def handle_event("replace", %{"id" => id}, socket) do
    assignment = Scheduling.get_assignment!(id)

    changeset =
      Scheduling.change_assignment(%ShiftAssignment{}, %{
        "employee_id" => assignment.employee_id,
        "effective_from" => Date.to_iso8601(Date.add(socket.assigns.today, 1))
      })

    {:noreply,
     socket
     |> assign(:replace, true)
     |> assign_form(changeset)
     |> put_flash(
       :info,
       "Ganti shift #{assignment.employee.name}: penugasan lama ditutup sehari sebelum tanggal mulai baru."
     )}
  end

  def handle_event("close", %{"id" => id}, socket) do
    assignment = Scheduling.get_assignment!(id)

    {:noreply,
     socket
     |> assign(:closing, assignment)
     |> assign_close_form(socket.assigns.today)}
  end

  def handle_event("cancel_close", _params, socket) do
    {:noreply, assign(socket, :closing, nil)}
  end

  def handle_event("save_close", %{"close" => %{"until_date" => until_date}}, socket) do
    assignment = socket.assigns.closing

    with {:ok, date} <- Date.from_iso8601(until_date),
         {:ok, _closed} <- Scheduling.close_assignment(assignment, date) do
      {:noreply,
       socket
       |> put_flash(:info, "Penugasan #{assignment.employee.name} ditutup per #{until_date}.")
       |> assign(:closing, nil)
       |> load_lists()}
    else
      _ ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Tanggal tutup tidak valid atau sebelum tanggal mulai penugasan."
         )}
    end
  end

  defp period_label(assignment) do
    from = Calendar.strftime(assignment.effective_from, "%d/%m/%Y")

    case assignment.effective_until do
      nil -> "#{from} – sampai diganti"
      until -> "#{from} – #{Calendar.strftime(until, "%d/%m/%Y")}"
    end
  end

  defp status_label(assignment, today) do
    cond do
      ShiftAssignment.covers?(assignment, today) -> "Berjalan"
      Date.compare(assignment.effective_from, today) == :gt -> "Mendatang"
      true -> "Selesai"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/jadwal">
      <.header>
        Jadwal Shift
        <:subtitle>
          FR-02 — penugasan manual per periode tanggal, tanpa rotasi otomatis
          (pola rotasi TBD, OI-03; hari kerja TBD, OI-04).
        </:subtitle>
      </.header>

      <div :if={@without_shift != []} id="without-shift-warning" class="alert alert-warning">
        <div>
          <p class="font-semibold">Peringatan: karyawan belum ada shift aktif hari ini</p>
          <ul class="list-disc pl-5">
            <li :for={employee <- @without_shift} id={"without-shift-#{employee.id}"}>
              {employee.name} ({employee.employee_code}) — Belum ada shift
            </li>
          </ul>
        </div>
      </div>

      <.form for={@form} id="assignment-form" phx-change="validate" phx-submit="save">
        <div class="flex flex-wrap gap-3">
          <.input
            field={@form[:employee_id]}
            type="select"
            label="Karyawan"
            prompt="Pilih karyawan"
            options={@employee_options}
            required
          />
          <.input
            field={@form[:shift_id]}
            type="select"
            label="Shift"
            prompt="Pilih shift"
            options={@shift_options}
            required
          />
          <.input field={@form[:effective_from]} type="date" label="Mulai" required />
          <.input field={@form[:effective_until]} type="date" label="Selesai (opsional)" />
          <.input field={@form[:note]} label="Catatan" />
          <.input
            name="shift_assignment[replace]"
            type="checkbox"
            label="Ganti shift aktif (tutup penugasan lama)"
            value="true"
            checked={@replace}
          />
        </div>
        <p class="text-sm opacity-70 pt-2">
          Tanggal selesai kosong berarti berlaku sampai diganti. Periode yang
          tumpang tindih untuk karyawan yang sama ditolak. Centang "Ganti shift
          aktif" untuk menutup penugasan lama sehari sebelum tanggal mulai baru;
          riwayatnya tetap ada.
        </p>
        <div class="flex gap-3 pt-2">
          <.button variant="primary" phx-disable-with="Menyimpan...">Simpan Penugasan</.button>
        </div>
      </.form>

      <div :if={@closing} id="close-assignment" class="card bg-base-200 p-4">
        <p class="font-semibold">
          Tutup penugasan {@closing.employee.name} — shift {@closing.shift.name} ({period_label(
            @closing
          )})
        </p>
        <.form for={@close_form} id="close-form" phx-submit="save_close">
          <div class="flex flex-wrap items-end gap-3">
            <.input field={@close_form[:until_date]} type="date" label="Hari terakhir berlaku" />
            <.button variant="primary">Tutup Penugasan</.button>
            <button type="button" phx-click="cancel_close" class="btn btn-ghost">Batal</button>
          </div>
        </.form>
      </div>

      <.form for={%{}} as={:filter} id="schedule-filter" phx-change="filter">
        <div class="flex flex-wrap gap-3">
          <.input
            name="filter[search]"
            value={@filter["search"]}
            label="Cari nama / kode"
            placeholder="Nama atau kode karyawan"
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
            name="filter[shift_id]"
            value={@filter["shift_id"]}
            type="select"
            label="Shift"
            prompt="Semua shift"
            options={Enum.map(@shifts, &{&1.name, &1.id})}
          />
        </div>
      </.form>

      <h2 class="text-lg font-semibold pt-4">Penugasan berjalan & mendatang</h2>
      <.table id="assignments" rows={@streams.assignments}>
        <:col :let={{_id, assignment}} label="Karyawan">
          {assignment.employee.name} ({assignment.employee.employee_code})
        </:col>
        <:col :let={{_id, assignment}} label="Departemen">
          {assignment.employee.department && assignment.employee.department.name}
        </:col>
        <:col :let={{_id, assignment}} label="Shift">{assignment.shift.name}</:col>
        <:col :let={{_id, assignment}} label="Jam">
          {Hris.Scheduling.Shift.hours_label(assignment.shift)}
        </:col>
        <:col :let={{_id, assignment}} label="Periode">{period_label(assignment)}</:col>
        <:col :let={{_id, assignment}} label="Status">
          <span class="badge badge-outline">{status_label(assignment, @today)}</span>
        </:col>
        <:action :let={{_id, assignment}}>
          <button phx-click="replace" phx-value-id={assignment.id}>Ganti</button>
        </:action>
        <:action :let={{_id, assignment}}>
          <button phx-click="close" phx-value-id={assignment.id}>Tutup</button>
        </:action>
      </.table>

      <h2 class="text-lg font-semibold pt-4">Riwayat penugasan selesai</h2>
      <.table id="past-assignments" rows={@streams.past_assignments}>
        <:col :let={{_id, assignment}} label="Karyawan">
          {assignment.employee.name} ({assignment.employee.employee_code})
        </:col>
        <:col :let={{_id, assignment}} label="Shift">{assignment.shift.name}</:col>
        <:col :let={{_id, assignment}} label="Periode">{period_label(assignment)}</:col>
        <:col :let={{_id, assignment}} label="Status">
          <span class="badge badge-outline">{status_label(assignment, @today)}</span>
        </:col>
      </.table>
    </Layouts.app>
    """
  end
end
