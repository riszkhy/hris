defmodule HrisWeb.Atasan.LeaveLive.Index do
  @moduledoc """
  Antrean cuti/izin tahap 1 untuk atasan langsung (FR-06).

  Hanya pengajuan bawahan langsung (`supervisor_id` snapshot =
  karyawan milik user login) yang tampil dan bisa diputuskan,
  ditegakkan server-side dari relasi atasan di `Hris.Leave`.
  Izin mendadak keputusannya final di tahap ini; cuti tahunan/sakit
  lanjut ke HR. Surat dokter hanya dibuka HR/pemilik, jadi di sini
  hanya ditandai ada lampirannya.
  """
  use HrisWeb, :live_view

  alias Hris.Leave
  alias Hris.Leave.Request
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Cuti Bawahan")
     |> assign(:employee, employee)
     |> load_queue()}
  end

  defp load_queue(socket) do
    case socket.assigns.employee do
      nil -> assign(socket, :queue, [])
      employee -> assign(socket, :queue, Leave.list_supervisor_queue(employee.id))
    end
  end

  @impl true
  def handle_event("approve", %{"id" => id}, socket) do
    if is_nil(socket.assigns.employee) do
      {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}
    else
      user = socket.assigns.current_scope.user
      request = Leave.get_request!(id)

      case Leave.approve_supervisor(request, socket.assigns.employee, user) do
        {:ok, updated} ->
          message =
            if updated.status == "disetujui" do
              "Izin mendadak disetujui (cukup atasan, tidak lanjut ke HR)."
            else
              "Disetujui atasan, lanjut menunggu persetujuan HR."
            end

          {:noreply, socket |> put_flash(:info, message) |> load_queue()}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_queue()}
      end
    end
  end

  def handle_event("reject", %{"request_id" => id, "rejection_reason" => reason}, socket) do
    if is_nil(socket.assigns.employee) do
      {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}
    else
      user = socket.assigns.current_scope.user
      request = Leave.get_request!(id)

      case Leave.reject_supervisor(request, socket.assigns.employee, user, reason) do
        {:ok, _request} ->
          {:noreply,
           socket
           |> put_flash(:info, "Pengajuan ditolak dengan alasan tercatat.")
           |> load_queue()}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_queue()}
      end
    end
  end

  defp error_message(:cannot_approve_own),
    do: "Tidak bisa menyetujui/menolak pengajuan sendiri."

  defp error_message(:not_supervisor),
    do: "Pengajuan ini bukan bawahan langsung Anda."

  defp error_message(:invalid_status),
    do: "Pengajuan ini sudah diproses atau bukan menunggu atasan."

  defp error_message(:rejection_reason_required),
    do: "Alasan penolakan wajib diisi."

  defp error_message(_other), do: "Memproses pengajuan gagal, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/cuti">
      <.header>
        Cuti Bawahan
        <:subtitle>
          FR-06 — antrean persetujuan tahap 1, hanya bawahan langsung Anda.
          Izin mendadak final di tahap ini.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi antrean cuti
          bawahan tidak bisa ditampilkan. Hubungi HR untuk menghubungkan
          akun ini.
        </p>
      </div>

      <div :if={@employee}>
        <p :if={@queue == []} id="supervisor-queue-empty" class="text-sm">
          Tidak ada pengajuan cuti/izin bawahan yang menunggu persetujuan Anda.
        </p>
        <div
          :for={r <- @queue}
          id={"leave-request-#{r.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">{r.employee.name} ({r.employee.employee_code})</p>
          <p>
            {Request.leave_type_label(r.leave_type)} · {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(
              r.end_date,
              "%d-%m-%Y"
            )} ({r.days} hari kalender)
          </p>
          <p>Alasan: {r.reason}</p>
          <p class="text-sm">
            Status: {Request.status_label(r.status)}
            <span :if={r.attachment_key} class="badge badge-outline">
              Surat dokter terlampir
            </span>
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
    </Layouts.app>
    """
  end
end
