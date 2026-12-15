defmodule HrisWeb.Hr.LeaveLive.Index do
  @moduledoc """
  Antrean cuti/izin tahap 2 HR + riwayat (FR-06), izin leave.view
  (ditegakkan server-side; approve butuh leave.approve_hr). Approval HR
  cuti tahunan memotong saldo; izin mendadak tanpa atasan langsung
  juga diputuskan di sini dengan penanda.
  """
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Leave
  alias Hris.Leave.Request

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Cuti & Izin")
     |> assign(:departments, Employees.list_departments())
     |> assign(:filters, %{"status" => "", "leave_type" => "", "department_id" => ""})
     |> load()}
  end

  defp load(socket) do
    filters = socket.assigns.filters

    socket
    |> assign(:queue, Leave.list_hr_queue())
    |> assign(
      :requests,
      Leave.list_requests(
        status: filters["status"],
        leave_type: filters["leave_type"],
        department_id: filters["department_id"]
      )
    )
  end

  @impl true
  def handle_event("filter", %{"filters" => filters}, socket) do
    {:noreply, socket |> assign(:filters, filters) |> load()}
  end

  def handle_event("approve", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    request = Leave.get_request!(id)

    case Leave.approve_hr(request, user) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan disetujui HR.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("reject", %{"request_id" => id, "rejection_reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    request = Leave.get_request!(id)

    case Leave.reject_hr(request, user, reason) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> put_flash(:info, "Pengajuan ditolak dengan alasan tercatat.")
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  defp error_message(:cannot_approve_own),
    do: "Tidak bisa menyetujui/menolak pengajuan sendiri; butuh HR lain."

  defp error_message(:unauthorized), do: "Anda tidak memiliki izin untuk aksi ini."

  defp error_message(:invalid_status),
    do: "Pengajuan ini sudah diproses atau bukan menunggu HR."

  defp error_message(:rejection_reason_required),
    do: "Alasan penolakan wajib diisi."

  defp error_message(:insufficient_balance),
    do: "Saldo cuti tahunan karyawan tidak cukup, pengajuan tidak bisa disetujui."

  defp error_message(_other), do: "Memproses pengajuan gagal, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/cuti">
      <.header>
        Cuti & Izin
        <:subtitle>
          FR-06 — antrean persetujuan tahap 2 HR dan riwayat pengajuan.
        </:subtitle>
      </.header>

      <div>
        <h2 class="text-lg font-semibold">Menunggu HR</h2>
        <p :if={@queue == []} id="hr-queue-empty" class="text-sm">
          Tidak ada pengajuan yang menunggu persetujuan HR.
        </p>
        <div
          :for={r <- @queue}
          id={"leave-request-#{r.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">
            {r.employee.name} ({r.employee.employee_code})
            <span :if={Request.without_supervisor?(r)} class="badge badge-outline">
              Tanpa atasan
            </span>
          </p>
          <p>
            {Request.leave_type_label(r.leave_type)} · {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(
              r.end_date,
              "%d-%m-%Y"
            )} ({r.days} hari kalender)
          </p>
          <p>Alasan: {r.reason}</p>
          <p :if={r.attachment_key} class="text-sm">
            <a href={~p"/cuti/surat-dokter/#{r.id}"} class="link" target="_blank">
              Lihat surat dokter
            </a>
          </p>
          <div class="flex flex-wrap gap-3 items-end">
            <.button id={"approve-leave-#{r.id}"} phx-click="approve" phx-value-id={r.id}>
              Setujui
            </.button>
            <.form
              for={%{}}
              id={"reject-leave-form-#{r.id}"}
              phx-submit="reject"
              class="flex gap-2 items-end"
            >
              <input type="hidden" name="request_id" value={r.id} />
              <label class="form-control">
                <span class="label-text">Alasan penolakan</span>
                <input type="text" name="rejection_reason" class="input input-bordered" />
              </label>
              <.button id={"reject-leave-#{r.id}"}>Tolak</.button>
            </.form>
          </div>
        </div>
      </div>

      <div class="mt-8">
        <h2 class="text-lg font-semibold">Riwayat Pengajuan</h2>
        <.form for={%{}} id="leave-filter-form" phx-change="filter" class="flex flex-wrap gap-3 mt-3">
          <label class="form-control">
            <span class="label-text">Status</span>
            <select name="filters[status]" class="select select-bordered">
              <option value="" selected={@filters["status"] == ""}>Semua status</option>
              <option
                :for={status <- Request.statuses()}
                value={status}
                selected={@filters["status"] == status}
              >
                {Request.status_label(status)}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Jenis</span>
            <select name="filters[leave_type]" class="select select-bordered">
              <option value="" selected={@filters["leave_type"] == ""}>Semua jenis</option>
              <option
                :for={leave_type <- Request.leave_types()}
                value={leave_type}
                selected={@filters["leave_type"] == leave_type}
              >
                {Request.leave_type_label(leave_type)}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Departemen</span>
            <select name="filters[department_id]" class="select select-bordered">
              <option value="" selected={@filters["department_id"] == ""}>Semua departemen</option>
              <option
                :for={department <- @departments}
                value={department.id}
                selected={@filters["department_id"] == to_string(department.id)}
              >
                {department.name}
              </option>
            </select>
          </label>
        </.form>

        <p :if={@requests == []} id="leave-history-empty" class="text-sm mt-3">
          Tidak ada pengajuan sesuai filter.
        </p>
        <div
          :for={r <- @requests}
          id={"leave-history-#{r.id}"}
          class="card bg-base-200 p-4 space-y-1 mt-3"
        >
          <p class="font-semibold">
            {r.employee.name} ({r.employee.employee_code}) · {Request.leave_type_label(r.leave_type)}
          </p>
          <p class="text-sm">
            {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(r.end_date, "%d-%m-%Y")} ({r.days} hari) ·
            Status: {Request.status_label(r.status)}
            <span :if={Request.without_supervisor?(r)} class="badge badge-outline">
              Tanpa atasan
            </span>
          </p>
          <p :if={r.status == "ditolak"} class="text-sm">
            Alasan penolakan: {r.rejection_reason}
          </p>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
