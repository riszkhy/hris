defmodule HrisWeb.Hr.AttendanceLive.Index do
  @moduledoc """
  Rekap absensi HR + antrean koreksi (FR-03/FR-04).

  Izin modul terkait ditegakkan server-side (Sprint 10). HR melihat rekap per
  tanggal/karyawan, selfie check-in, status GPS — termasuk
  peringatan bila validasi area pabrik belum dikonfigurasi
  (OI-11 TBD) — dan menyetujui/menolak koreksi dengan audit.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Attendance.{Correction, Gps, Storage}
  alias Hris.Employees

  @impl true
  def mount(_params, _session, socket) do
    today = Attendance.jakarta_today()

    {:ok,
     socket
     |> assign(:page_title, "Rekap Absensi")
     |> assign(:departments, Employees.list_departments())
     |> assign(:gps_configured?, Gps.configured?())
     |> assign(:storage_warning?, Storage.production_warning?())
     # Rentang tanggal (Sprint 11 export): bawaan mulai = selesai =
     # hari ini, tampilan awal sama seperti filter satu tanggal dulu.
     |> assign(:filter, %{
       "date_from" => Date.to_iso8601(today),
       "date_to" => Date.to_iso8601(today),
       "search" => "",
       "department_id" => "",
       "status" => ""
     })
     |> load_data()}
  end

  defp load_data(socket) do
    filter = socket.assigns.filter

    socket
    |> assign(
      :recap,
      Attendance.list_recap(
        date_from: parse_date(filter["date_from"]),
        date_to: parse_date(filter["date_to"]),
        search: filter["search"],
        department_id: filter["department_id"],
        status: filter["status"]
      )
    )
    |> assign(:pending_corrections, Attendance.list_pending_corrections())
  end

  defp parse_date(value) do
    case Date.from_iso8601(value || "") do
      {:ok, date} -> date
      _ -> nil
    end
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    filter = Map.merge(socket.assigns.filter, filter)
    {:noreply, socket |> assign(:filter, filter) |> load_data()}
  end

  def handle_event("approve_correction", %{"id" => id}, socket) do
    hr = socket.assigns.current_scope.user
    correction = Attendance.get_correction!(id)

    case Attendance.approve_correction(correction, hr) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Koreksi disetujui, absensi diperbarui dan tercatat audit.")
         |> load_data()}

      {:error, :already_reviewed} ->
        {:noreply, socket |> put_flash(:error, "Koreksi ini sudah diproses.") |> load_data()}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Menyetujui koreksi gagal, coba lagi.")}
    end
  end

  def handle_event("reject_correction", %{"correction_id" => id, "review_note" => note}, socket) do
    hr = socket.assigns.current_scope.user
    correction = Attendance.get_correction!(id)

    case Attendance.reject_correction(correction, hr, note) do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, "Koreksi ditolak dengan alasan tercatat.") |> load_data()}

      {:error, :review_note_required} ->
        {:noreply, put_flash(socket, :error, "Alasan penolakan wajib diisi.")}

      {:error, :already_reviewed} ->
        {:noreply, socket |> put_flash(:error, "Koreksi ini sudah diproses.") |> load_data()}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Menolak koreksi gagal, coba lagi.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/absensi">
      <.header>
        Rekap Absensi
        <:subtitle>FR-03/FR-04 — rekap check-in/out, selfie, dan koreksi absensi.</:subtitle>
      </.header>

      <div :if={@storage_warning?} id="storage-not-configured-warning" class="alert alert-warning">
        <p>
          Penyimpanan selfie &amp; surat dokter belum dikonfigurasi ke object
          storage (IDCloudHost IS3, OI-13). File yang ter-upload saat ini bisa
          hilang saat deploy/restart dan "Lihat selfie" bisa gagal membuka
          file lama. Check-in tetap berjalan, tapi jangan anggap file-nya
          permanen sampai secret R2_ENDPOINT/R2_BUCKET/R2_ACCESS_KEY_ID/
          R2_SECRET_ACCESS_KEY terpasang dan teruji.
        </p>
      </div>

      <div :if={!@gps_configured?} id="gps-not-configured-warning" class="alert alert-warning">
        <p>
          Validasi GPS area pabrik belum dikonfigurasi (koordinat + radius TBD,
          OI-11). Lokasi check-in tetap dicatat dengan status
          "belum dikonfigurasi" sampai FACTORY_LAT/FACTORY_LNG/FACTORY_RADIUS_M
          diisi.
        </p>
      </div>

      <.form for={%{}} id="recap-filter" phx-change="filter" phx-submit="filter">
        <div class="flex flex-wrap gap-3 items-end">
          <label class="form-control">
            <span class="label-text">Tanggal mulai</span>
            <input
              type="date"
              name="filter[date_from]"
              value={@filter["date_from"]}
              class="input input-bordered"
              id="recap-filter-date-from"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Tanggal selesai</span>
            <input
              type="date"
              name="filter[date_to]"
              value={@filter["date_to"]}
              class="input input-bordered"
              id="recap-filter-date-to"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Cari nama/kode</span>
            <input
              type="text"
              name="filter[search]"
              value={@filter["search"]}
              class="input input-bordered"
              phx-debounce="300"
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
          <label class="form-control">
            <span class="label-text">Status</span>
            <select name="filter[status]" class="select select-bordered">
              <option value="">Semua</option>
              <option value="tepat_waktu" selected={@filter["status"] == "tepat_waktu"}>
                Tepat Waktu
              </option>
              <option value="terlambat" selected={@filter["status"] == "terlambat"}>
                Terlambat
              </option>
              <option value="dikoreksi" selected={@filter["status"] == "dikoreksi"}>
                Dikoreksi
              </option>
            </select>
          </label>
        </div>
      </.form>

      <div class="mt-3">
        <.report_export_button
          :if={Hris.Authorization.can?(@current_scope.user, "reports.export")}
          id="unduh-laporan-absensi"
          report="absensi"
          params={@filter}
        />
      </div>

      <%!-- HP: kartu per baris rekap (poles mobile 16 Des 2026) --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={a <- @recap}
          id={"attendance-mobile-#{a.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="font-semibold">{a.employee.name} ({a.employee.employee_code})</p>
          <p class="mt-1 flex flex-wrap gap-1">
            <span class="badge badge-outline">
              {Hris.Attendance.Attendance.status_label(a.status)}
            </span>
            <span :if={a.corrected_at} class="badge badge-outline">Dikoreksi HR</span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Tanggal</dt>
              <dd>{Calendar.strftime(a.attendance_date, "%d/%m/%Y")}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Shift</dt>
              <dd>{if a.shift, do: a.shift.name, else: "-"}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Check-in</dt>
              <dd>{Attendance.format_jakarta_time(a.check_in_at)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Check-out</dt>
              <dd>{Attendance.format_jakarta_time(a.check_out_at)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">GPS</dt>
              <dd>{Hris.Attendance.Attendance.gps_status_label(a.gps_status)}</dd>
            </div>
          </dl>
          <.link
            :if={a.selfie_key}
            href={~p"/absensi/selfie/#{a.id}"}
            target="_blank"
            class="btn btn-outline mt-3 min-h-11 w-full"
            id={"selfie-link-mobile-#{a.id}"}
          >
            Lihat selfie
          </.link>
        </article>
      </div>

      <div class="hidden md:block">
        <.table id="attendance-recap" rows={@recap}>
          <:col :let={a} label="Karyawan">{a.employee.name} ({a.employee.employee_code})</:col>
          <:col :let={a} label="Tanggal">{Calendar.strftime(a.attendance_date, "%d/%m/%Y")}</:col>
          <:col :let={a} label="Shift">{if a.shift, do: a.shift.name, else: "-"}</:col>
          <:col :let={a} label="Check-in">{Attendance.format_jakarta_time(a.check_in_at)}</:col>
          <:col :let={a} label="Check-out">{Attendance.format_jakarta_time(a.check_out_at)}</:col>
          <:col :let={a} label="Status">
            {Hris.Attendance.Attendance.status_label(a.status)}
            <span :if={a.corrected_at} class="badge badge-outline">Dikoreksi HR</span>
          </:col>
          <:col :let={a} label="GPS">
            {Hris.Attendance.Attendance.gps_status_label(a.gps_status)}
          </:col>
          <:col :let={a} label="Selfie">
            <.link
              :if={a.selfie_key}
              href={~p"/absensi/selfie/#{a.id}"}
              target="_blank"
              class="link"
              id={"selfie-link-#{a.id}"}
            >
              Lihat selfie
            </.link>
            <span :if={!a.selfie_key}>-</span>
          </:col>
        </.table>
      </div>
      <p :if={@recap == []} id="recap-empty" class="text-sm">
        Tidak ada absensi pada filter ini.
      </p>

      <div>
        <h2 class="text-lg font-semibold">Antrean Koreksi Absensi</h2>
        <p :if={@pending_corrections == []} id="corrections-empty" class="text-sm">
          Tidak ada pengajuan koreksi yang menunggu.
        </p>
        <div
          :for={c <- @pending_corrections}
          id={"correction-#{c.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">{c.employee.name} ({c.employee.employee_code})</p>
          <p>
            Tanggal {Calendar.strftime(c.attendance_date, "%d/%m/%Y")}, jam diminta {Attendance.format_jakarta_time(
              c.requested_check_in_at
            )}–{Attendance.format_jakarta_time(c.requested_check_out_at)} WIB
          </p>
          <p>Alasan: {c.reason}</p>
          <p class="text-sm">Status: {Correction.status_label(c.status)}</p>
          <div class="flex flex-wrap gap-3 items-end">
            <.button
              id={"approve-correction-#{c.id}"}
              phx-click="approve_correction"
              phx-value-id={c.id}
            >
              Setujui Koreksi
            </.button>
            <.form
              for={%{}}
              id={"reject-correction-form-#{c.id}"}
              phx-submit="reject_correction"
              class="flex gap-2 items-end"
            >
              <input type="hidden" name="correction_id" value={c.id} />
              <label class="form-control">
                <span class="label-text">Alasan penolakan</span>
                <input type="text" name="review_note" class="input input-bordered" />
              </label>
              <.button id={"reject-correction-#{c.id}"}>Tolak Koreksi</.button>
            </.form>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
