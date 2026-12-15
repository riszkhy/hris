defmodule HrisWeb.Atasan.OvertimeLive.Index do
  @moduledoc """
  Antrean lembur tahap 1 untuk atasan langsung (FR-05).

  Hanya pengajuan bawahan langsung (`supervisor_id` snapshot =
  karyawan milik user login) yang tampil dan bisa diputuskan,
  ditegakkan server-side dari relasi atasan di `Hris.Overtime`,
  bukan sekadar peran `atasan`.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Overtime
  alias Hris.Overtime.Request
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Lembur Bawahan")
     |> assign(:employee, employee)
     |> load_queue()}
  end

  defp load_queue(socket) do
    case socket.assigns.employee do
      nil -> assign(socket, :queue, [])
      employee -> assign(socket, :queue, Overtime.list_supervisor_queue(employee.id))
    end
  end

  @impl true
  def handle_event("approve", %{"id" => id}, socket) do
    if is_nil(socket.assigns.employee) do
      {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}
    else
      approve(socket, id)
    end
  end

  def handle_event("reject", %{"request_id" => id, "rejection_reason" => reason}, socket) do
    if is_nil(socket.assigns.employee) do
      {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}
    else
      reject(socket, id, reason)
    end
  end

  defp approve(socket, id) do
    user = socket.assigns.current_scope.user
    request = Overtime.get_request!(id)

    case Overtime.approve_supervisor(request, socket.assigns.employee, user) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> put_flash(:info, "Lembur disetujui atasan, lanjut menunggu persetujuan HR.")
         |> load_queue()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_queue()}
    end
  end

  defp reject(socket, id, reason) do
    user = socket.assigns.current_scope.user
    request = Overtime.get_request!(id)

    case Overtime.reject_supervisor(request, socket.assigns.employee, user, reason) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> put_flash(:info, "Lembur ditolak dengan alasan tercatat.")
         |> load_queue()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_queue()}
    end
  end

  defp error_message(:cannot_approve_own),
    do: "Tidak bisa menyetujui/menolak pengajuan lembur sendiri."

  defp error_message(:not_supervisor),
    do: "Pengajuan ini bukan bawahan langsung Anda."

  defp error_message(:invalid_status),
    do: "Pengajuan ini sudah diproses atau bukan menunggu atasan."

  defp error_message(:rejection_reason_required),
    do: "Alasan penolakan wajib diisi."

  defp error_message(_other), do: "Memproses pengajuan lembur gagal, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/lembur">
      <.header>
        Lembur Bawahan
        <:subtitle>
          FR-05 — antrean persetujuan tahap 1, hanya bawahan langsung Anda.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi antrean lembur
          bawahan tidak bisa ditampilkan. Hubungi HR untuk menghubungkan
          akun ini.
        </p>
      </div>

      <div :if={@employee}>
        <p :if={@queue == []} id="supervisor-queue-empty" class="text-sm">
          Tidak ada pengajuan lembur bawahan yang menunggu persetujuan Anda.
        </p>
        <div
          :for={r <- @queue}
          id={"overtime-request-#{r.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">{r.employee.name} ({r.employee.employee_code})</p>
          <p>
            {Attendance.format_jakarta_datetime(r.planned_start_at)} – {Attendance.format_jakarta_datetime(
              r.planned_end_at
            )} WIB
            ({Overtime.format_minutes(Request.planned_minutes(r))})
          </p>
          <p>Alasan: {r.reason}</p>
          <p class="text-sm">
            {Request.rate_mode_label(r.rate_mode)} · {Request.day_type_label(r.day_type)} ·
            Status: {Request.status_label(r.status)}
          </p>
          <div class="flex flex-wrap gap-3 items-end">
            <.button id={"approve-overtime-#{r.id}"} phx-click="approve" phx-value-id={r.id}>
              Setujui
            </.button>
            <.form
              for={%{}}
              id={"reject-overtime-form-#{r.id}"}
              phx-submit="reject"
              class="flex gap-2 items-end"
            >
              <input type="hidden" name="request_id" value={r.id} />
              <label class="form-control">
                <span class="label-text">Alasan penolakan</span>
                <input type="text" name="rejection_reason" class="input input-bordered" />
              </label>
              <.button id={"reject-overtime-#{r.id}"}>Tolak</.button>
            </.form>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
