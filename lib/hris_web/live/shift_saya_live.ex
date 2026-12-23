defmodule HrisWeb.ShiftSayaLive do
  @moduledoc """
  Shift Saya (FR-02, versi awal sisi karyawan; dilengkapi Sprint 6).

  Karyawan login hanya melihat jadwalnya sendiri, lewat kaitan
  `employees.user_id`. Akun yang belum terhubung ke data karyawan
  melihat pesan jelas, bukan data orang lain. Jadwal tidak bisa
  diubah sendiri — penugasan dikelola HR di `/hr/jadwal`.
  """
  use HrisWeb, :live_view

  alias Hris.Scheduling
  alias Hris.Scheduling.Shift

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    today = Date.utc_today()
    employee = Scheduling.employee_for_user(user.id)

    {current, next, history} =
      if employee do
        {
          Scheduling.assignment_for_employee_on(employee.id, today),
          Scheduling.next_assignment_for_employee(employee.id, today),
          Scheduling.list_assignments_for_employee(employee.id)
        }
      else
        {nil, nil, []}
      end

    {:ok,
     socket
     |> assign(:page_title, "Shift Saya")
     |> assign(:today, today)
     |> assign(:employee, employee)
     |> assign(:current_assignment, current)
     |> assign(:next_assignment, next)
     |> assign(:history, history)}
  end

  # Penanda hasil tukar (FR-18 Sprint 20): nama pihak lain.
  defp swap_other_name(%{swap_request: %Hris.ShiftSwaps.Request{} = request}, employee_id) do
    cond do
      request.requester_id == employee_id and request.counterpart ->
        request.counterpart.name

      request.counterpart_id == employee_id and request.requester ->
        request.requester.name

      true ->
        nil
    end
  end

  defp swap_other_name(_assignment, _employee_id), do: nil

  defp period_label(assignment) do
    from = Calendar.strftime(assignment.effective_from, "%d/%m/%Y")

    case assignment.effective_until do
      nil -> "#{from} – sampai diganti"
      until -> "#{from} – #{Calendar.strftime(until, "%d/%m/%Y")}"
    end
  end

  defp shift_detail(assigns) do
    ~H"""
    <div id={@id} class="card bg-base-200 p-4 space-y-1">
      <p class="text-lg font-semibold">{@assignment.shift.name}</p>
      <p>Jam: {Shift.hours_label(@assignment.shift)}</p>
      <p :if={Shift.crosses_midnight?(@assignment.shift)}>
        <span class="badge badge-outline">Menyeberang tengah malam</span>
      </p>
      <p>Istirahat: {@assignment.shift.break_minutes} menit</p>
      <p>Kerja efektif: {Shift.effective_label(@assignment.shift)}</p>
      <p>Periode: {period_label(@assignment)}</p>
      <p :if={@assignment.note}>Catatan: {@assignment.note}</p>
      <p :if={swap_other_name(@assignment, @employee_id)}>
        <span class="badge badge-info whitespace-nowrap">
          Hasil tukar dengan {swap_other_name(@assignment, @employee_id)}
        </span>
      </p>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/shift-saya">
      <.header>
        Shift Saya
        <:subtitle>FR-02 — jadwal shift Anda, dikelola HR.</:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi jadwal belum bisa
          ditampilkan. Hubungi HR untuk menghubungkan akun ini ke data karyawan Anda.
        </p>
      </div>

      <div :if={@employee} class="space-y-4">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <p id="employee-name" class="font-semibold">
            {@employee.name} ({@employee.employee_code})
          </p>
          <.link
            navigate={~p"/tukar-shift"}
            id="shift-saya-tukar-shift"
            class="btn btn-outline btn-sm min-h-11"
          >
            <.icon name="hero-arrows-right-left" class="size-5" /> Tukar Shift
          </.link>
        </div>

        <div :if={@current_assignment}>
          <h2 class="text-lg font-semibold">Shift aktif hari ini</h2>
          <.shift_detail
            id="current-shift"
            assignment={@current_assignment}
            employee_id={@employee.id}
          />
        </div>

        <div :if={is_nil(@current_assignment)} id="no-active-shift" class="alert alert-warning">
          <p>
            Belum ada shift aktif hari ini. Bila Anda karyawan non-shift, jam
            non-shift masih TBD (OI-02) dan akan diumumkan HR setelah diputuskan.
          </p>
        </div>

        <div :if={@next_assignment}>
          <h2 class="text-lg font-semibold">Shift berikutnya</h2>
          <.shift_detail id="next-shift" assignment={@next_assignment} employee_id={@employee.id} />
        </div>

        <div :if={@history != []}>
          <h2 class="text-lg font-semibold">Riwayat penugasan</h2>
          <.table id="my-assignment-history" rows={@history}>
            <:col :let={assignment} label="Shift">{assignment.shift.name}</:col>
            <:col :let={assignment} label="Jam">{Shift.hours_label(assignment.shift)}</:col>
            <:col :let={assignment} label="Periode">{period_label(assignment)}</:col>
            <:col :let={assignment} label="Keterangan">
              <span
                :if={swap_other_name(assignment, @employee.id)}
                class="badge badge-info badge-sm whitespace-nowrap"
              >
                Hasil tukar dengan {swap_other_name(assignment, @employee.id)}
              </span>
            </:col>
          </.table>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
