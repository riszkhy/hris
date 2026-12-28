defmodule HrisWeb.Atasan.LeaveLive.Index do
  @moduledoc """
  Antrean cuti/izin tahap 1 untuk atasan langsung (FR-06).

  Hanya pengajuan bawahan langsung (`supervisor_id` snapshot =
  karyawan milik user login) yang tampil dan bisa diputuskan,
  ditegakkan server-side dari relasi atasan di `Hris.Leave`.
  Izin mendadak + cuti khusus jalur atasan_saja (berduka/
  pendampingan) final di tahap ini; lainnya lanjut ke HR.
  Privasi FR-21 §3.5: atasan melihat jenis + tanggal + durasi saja,
  TANPA alasan bebas dan tanpa bukti. Penanda bawahan cuti khusus
  disetujui tampil netral "Cuti khusus".
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Leave
  alias Hris.Attendance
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
      nil ->
        socket |> assign(:queue, []) |> assign(:markers, [])

      employee ->
        today = Attendance.jakarta_today()

        socket
        |> assign(:queue, Leave.list_supervisor_queue(employee.id))
        |> assign(
          :markers,
          Leave.list_supervisor_special_markers(employee.id, today, Date.add(today, 90))
        )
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
              "Disetujui atasan (final, tidak lanjut ke HR; HR tetap melihat riwayat)."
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
          FR-06/FR-21 — antrean tahap 1 bawahan langsung Anda. Alasan dan bukti
          hanya untuk karyawan + HR.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi antrean cuti
          bawahan tidak bisa ditampilkan. Hubungi HR untuk menghubungkan
          akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-6">
        <section class="grid grid-cols-2 gap-3" id="supervisor-leave-strip">
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Menunggu keputusan Anda</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@queue)}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Bawahan cuti khusus (90 hari)</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@markers)}</p>
          </div>
        </section>

        <section
          :if={@markers != []}
          id="supervisor-special-markers"
          class="rounded-box bg-base-200/60 p-4"
        >
          <h2 class="font-semibold">Penanda Bawahan</h2>
          <ul class="mt-2 space-y-1 text-sm">
            <li :for={r <- @markers} id={"supervisor-marker-#{r.id}"}>
              <span class="badge badge-outline whitespace-nowrap">Cuti khusus</span>
              {r.employee.name} · {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(
                r.end_date,
                "%d-%m-%Y"
              )}
            </li>
          </ul>
        </section>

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
          <p class="flex flex-wrap gap-1 text-sm">
            <span class="badge badge-outline whitespace-nowrap">
              {Request.status_label(r.status)}
            </span>
            <span :if={r.submitted_late} class="badge badge-outline whitespace-nowrap">
              Diajukan sesudah kejadian
            </span>
            <span
              :if={get_in(r.config_snapshot || %{}, ["approval_flow"]) == "atasan_saja"}
              class="badge badge-outline whitespace-nowrap"
            >
              Final di atasan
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
