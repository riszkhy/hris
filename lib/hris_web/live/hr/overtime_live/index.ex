defmodule HrisWeb.Hr.OvertimeLive.Index do
  @moduledoc """
  Antrean lembur tahap 2 HR + riwayat (FR-05).

  Izin modul terkait ditegakkan server-side (Sprint 10). Pengajuan tanpa atasan
  langsung tampil dengan penanda "Tanpa atasan". Angka tarif/batas
  akumulasi masih TBD (OI-05/OI-06/OI-09): konfigurasi kosong tampil
  eksplisit dan tidak menegakkan apa-apa; terisi, approval yang
  melewati batas ditolak `Hris.Overtime`.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Employees
  alias Hris.Overtime
  alias Hris.Overtime.Request

  @impl true
  def mount(_params, _session, socket) do
    today = Attendance.jakarta_today()
    month = "#{today.year}-#{String.pad_leading(to_string(today.month), 2, "0")}"

    {:ok,
     socket
     |> assign(:page_title, "Lembur")
     |> assign(:departments, Employees.list_departments())
     |> assign(:cap_configured?, Overtime.cap_configured?())
     |> assign(:cap_minutes, Overtime.monthly_cap_minutes())
     |> assign(:filter, %{"status" => "", "month" => month, "department_id" => ""})
     |> load_data()}
  end

  defp load_data(socket) do
    filter = socket.assigns.filter

    socket
    |> assign(:queue, Overtime.list_hr_queue())
    |> assign(
      :requests,
      Overtime.list_requests(
        status: filter["status"],
        month: filter["month"],
        department_id: filter["department_id"]
      )
    )
    # Total ringkasan ikut filter departemen (Sprint 11) supaya angka
    # layar sama dengan dataset ringkasan laporan lembur.
    |> assign(
      :approved_totals,
      Overtime.approved_totals_by_employee(filter["month"],
        department_id: filter["department_id"]
      )
    )
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    {:noreply, socket |> assign(:filter, filter) |> load_data()}
  end

  def handle_event("approve", %{"id" => id}, socket) do
    hr = socket.assigns.current_scope.user
    request = Overtime.get_request!(id)

    case Overtime.approve_hr(request, hr) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Lembur disetujui HR.") |> load_data()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_data()}
    end
  end

  def handle_event("reject", %{"request_id" => id, "rejection_reason" => reason}, socket) do
    hr = socket.assigns.current_scope.user
    request = Overtime.get_request!(id)

    case Overtime.reject_hr(request, hr, reason) do
      {:ok, _request} ->
        {:noreply,
         socket |> put_flash(:info, "Lembur ditolak dengan alasan tercatat.") |> load_data()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_data()}
    end
  end

  defp error_message(:cannot_approve_own),
    do: "Tidak bisa menyetujui/menolak pengajuan lembur sendiri; butuh HR lain."

  defp error_message(:over_monthly_cap),
    do: "Approval ditolak: total lembur disetujui bulan itu akan melewati batas akumulasi."

  defp error_message(:invalid_status),
    do: "Pengajuan ini sudah diproses atau bukan menunggu HR."

  defp error_message(:rejection_reason_required),
    do: "Alasan penolakan wajib diisi."

  defp error_message(:unauthorized), do: "Anda tidak memiliki izin untuk aksi ini."
  defp error_message(_other), do: "Memproses pengajuan lembur gagal, coba lagi."

  defp cap_warning(request) do
    case Overtime.cap_status(
           request.employee_id,
           request.planned_start_at,
           Request.planned_minutes(request),
           request.id
         ) do
      {:over_cap, info} -> info
      _other -> nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/lembur">
      <.header>
        Lembur
        <:subtitle>
          FR-05 — antrean persetujuan tahap 2 HR dan riwayat pengajuan lembur.
        </:subtitle>
      </.header>

      <div :if={!@cap_configured?} id="cap-not-configured-warning" class="alert alert-warning">
        <p>
          Batas akumulasi lembur per bulan belum dikonfigurasi (angkanya TBD,
          OI-05) dan tarif/kelipatan libur belum diputuskan (OI-06/OI-09).
          Yang dicatat jam + mode tarif; rupiah dihitung di payroll (Sprint 7)
          setelah angkanya diputuskan.
        </p>
      </div>
      <p :if={@cap_configured?} id="cap-configured-note" class="text-sm">
        Batas akumulasi lembur: {Overtime.format_minutes(@cap_minutes)} per bulan.
        Approval yang melewati batas ditolak.
      </p>

      <div>
        <h2 class="text-lg font-semibold">Antrean Menunggu HR</h2>
        <p :if={@queue == []} id="hr-queue-empty" class="text-sm">
          Tidak ada pengajuan lembur yang menunggu HR.
        </p>
        <div
          :for={r <- @queue}
          id={"overtime-request-#{r.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">
            {r.employee.name} ({r.employee.employee_code})
            <span :if={Request.without_supervisor?(r)} class="badge badge-warning">
              Tanpa atasan
            </span>
          </p>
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
            <span :if={r.supervisor}>· Atasan: {r.supervisor.name}</span>
          </p>
          <p :if={cap_warning(r)} id={"cap-warning-#{r.id}"} class="text-sm">
            Peringatan batas akumulasi: total bulan itu
            ({Overtime.format_minutes(cap_warning(r).current_minutes)} disetujui + menunggu)
            ditambah pengajuan ini melewati batas {Overtime.format_minutes(cap_warning(r).cap_minutes)} per bulan.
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

      <div class="mt-8">
        <h2 class="text-lg font-semibold">Riwayat Pengajuan</h2>
        <.form for={%{}} id="overtime-filter" phx-change="filter" phx-submit="filter">
          <div class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Status</span>
              <select name="filter[status]" class="select select-bordered">
                <option value="">Semua</option>
                <option
                  :for={status <- Request.statuses()}
                  value={status}
                  selected={@filter["status"] == status}
                >
                  {Request.status_label(status)}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Bulan (mulai lembur, WIB)</span>
              <input
                type="month"
                name="filter[month]"
                value={@filter["month"]}
                class="input input-bordered"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Departemen</span>
              <select name="filter[department_id]" class="select select-bordered">
                <option value="">Semua</option>
                <option
                  :for={d <- @departments}
                  value={d.id}
                  selected={to_string(d.id) == @filter["department_id"]}
                >
                  {d.name}
                </option>
              </select>
            </label>
          </div>
        </.form>

        <div class="mt-3">
          <.report_export_button
            :if={Hris.Authorization.can?(@current_scope.user, "reports.export")}
            id="unduh-laporan-lembur"
            report="lembur"
            params={@filter}
            datasets={[
              {"pengajuan", "Pengajuan"},
              {"ringkasan", "Ringkasan total disetujui"}
            ]}
            pdf_note="PDF ringkas: pengajuan tanpa alasan/penyetuju, lalu ringkasan. Detail lengkap di CSV/XLSX."
          />
        </div>

        <%!-- HP: kartu per pengajuan riwayat (poles mobile 16 Des 2026) --%>
        <div class="mt-3 space-y-3 md:hidden">
          <article
            :for={r <- @requests}
            id={"overtime-history-mobile-#{r.id}"}
            class="rounded-box p-4 ring-1 ring-base-300"
          >
            <p class="font-semibold">{r.employee.name} ({r.employee.employee_code})</p>
            <p class="mt-1 flex flex-wrap gap-1">
              <span class="badge badge-outline">{Request.status_label(r.status)}</span>
              <span :if={Request.without_supervisor?(r)} class="badge badge-outline">
                Tanpa atasan
              </span>
            </p>
            <dl class="mt-2 space-y-1 text-sm">
              <div class="flex gap-2">
                <dt class="text-base-content/60">Rencana</dt>
                <dd>
                  {Attendance.format_jakarta_datetime(r.planned_start_at)} – {Attendance.format_jakarta_datetime(
                    r.planned_end_at
                  )} WIB
                </dd>
              </div>
              <div class="flex gap-2">
                <dt class="text-base-content/60">Durasi</dt>
                <dd>{Overtime.format_minutes(Request.planned_minutes(r))}</dd>
              </div>
              <div class="flex gap-2">
                <dt class="text-base-content/60">Mode/Hari</dt>
                <dd>
                  {Request.rate_mode_label(r.rate_mode)} · {Request.day_type_label(r.day_type)}
                </dd>
              </div>
              <div class="flex gap-2">
                <dt class="text-base-content/60">Alasan</dt>
                <dd>
                  {r.reason}
                  <span :if={r.status == "ditolak"}>(ditolak: {r.rejection_reason})</span>
                </dd>
              </div>
            </dl>
          </article>
        </div>

        <div class="hidden md:block">
          <.table id="overtime-requests" rows={@requests}>
            <:col :let={r} label="Karyawan">{r.employee.name} ({r.employee.employee_code})</:col>
            <:col :let={r} label="Rencana">
              {Attendance.format_jakarta_datetime(r.planned_start_at)} – {Attendance.format_jakarta_datetime(
                r.planned_end_at
              )} WIB
            </:col>
            <:col :let={r} label="Durasi">{Overtime.format_minutes(Request.planned_minutes(r))}</:col>
            <:col :let={r} label="Mode/Hari">
              {Request.rate_mode_label(r.rate_mode)} · {Request.day_type_label(r.day_type)}
            </:col>
            <:col :let={r} label="Status">
              {Request.status_label(r.status)}
              <span :if={Request.without_supervisor?(r)} class="badge badge-outline">
                Tanpa atasan
              </span>
            </:col>
            <:col :let={r} label="Alasan">
              {r.reason}
              <span :if={r.status == "ditolak"}>(ditolak: {r.rejection_reason})</span>
            </:col>
          </.table>
        </div>
        <p :if={@requests == []} id="overtime-history-empty" class="text-sm">
          Tidak ada pengajuan lembur pada filter ini.
        </p>
      </div>

      <div class="mt-8">
        <h2 class="text-lg font-semibold">
          Total Lembur Disetujui per Karyawan (bulan terpilih)
        </h2>
        <.table id="approved-totals" rows={@approved_totals}>
          <:col :let={row} label="Karyawan">
            {row.employee.name} ({row.employee.employee_code})
          </:col>
          <:col :let={row} label="Total disetujui">{Overtime.format_minutes(row.minutes)}</:col>
        </.table>
        <p :if={@approved_totals == []} id="approved-totals-empty" class="text-sm">
          Belum ada lembur disetujui pada bulan ini.
        </p>
      </div>
    </Layouts.app>
    """
  end
end
