defmodule HrisWeb.Hr.AttendanceLive.Index do
  @moduledoc """
  Rekap absensi HR + antrean koreksi (FR-03/FR-04).

  Izin modul terkait ditegakkan server-side (Sprint 10). HR melihat rekap per
  tanggal/karyawan, selfie check-in, status GPS — termasuk
  peringatan bila validasi area pabrik belum dikonfigurasi
  (OI-11 TBD) — dan menyetujui/menolak koreksi dengan audit.
  Sprint 22 FR-20 §7: antrean koreksi massal (filter, centang,
  pratinjau dampak, hasil per baris, larangan setujui koreksi
  sendiri, penanda periode payroll terbit, badge umur/SLA
  2x24 jam, strip ringkasan antrean).
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Attendance.{Correction, Gps, Storage}
  alias Hris.Employees
  alias Hris.Leave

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
     |> assign(:queue_filter, %{
       "department_id" => "",
       "date_from" => "",
       "date_to" => "",
       "age" => "",
       "search" => ""
     })
     |> assign(:selected_corrections, MapSet.new())
     |> assign(:bulk_preview, nil)
     |> assign(:bulk_results, nil)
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
    |> assign(
      :special_leave_markers,
      special_leave_markers(filter)
    )
    |> load_queue()
  end

  # FR-21: penanda netral cuti khusus disetujui pada rentang filter
  # (tanpa jenis persis/alasan/bukti).
  defp special_leave_markers(filter) do
    with %Date{} = from <- parse_date(filter["date_from"]),
         %Date{} = to <- parse_date(filter["date_to"]) do
      Leave.approved_special_in_range(from, to, department_id: filter["department_id"])
    else
      _ -> []
    end
  end

  defp load_queue(socket) do
    filter = socket.assigns.queue_filter
    user = socket.assigns.current_scope.user

    queue =
      Attendance.correction_queue(
        department_id: filter["department_id"],
        date_from: parse_date(filter["date_from"]),
        date_to: parse_date(filter["date_to"]),
        age: filter["age"],
        search: filter["search"],
        user: user
      )

    socket
    |> assign(:correction_queue, queue)
    |> assign(:pending_corrections, Enum.map(queue.rows, & &1.correction))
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

      {:error, :own_correction} ->
        {:noreply, put_flash(socket, :error, "Koreksi sendiri tidak boleh disetujui sendiri.")}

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

  def handle_event("queue_filter", %{"queue_filter" => filter}, socket) do
    filter = Map.merge(socket.assigns.queue_filter, filter)

    {:noreply,
     socket
     |> assign(:queue_filter, filter)
     |> assign(:bulk_preview, nil)
     |> load_queue()}
  end

  def handle_event("toggle_correction", %{"id" => id}, socket) do
    {id, ""} = Integer.parse(id)
    selected = socket.assigns.selected_corrections

    selected =
      if MapSet.member?(selected, id),
        do: MapSet.delete(selected, id),
        else: MapSet.put(selected, id)

    {:noreply, socket |> assign(:selected_corrections, selected) |> assign(:bulk_preview, nil)}
  end

  def handle_event("select_all_corrections", _params, socket) do
    ids =
      socket.assigns.correction_queue.rows
      |> Enum.take(Attendance.bulk_correction_limit())
      |> Enum.map(& &1.correction.id)
      |> MapSet.new()

    {:noreply, socket |> assign(:selected_corrections, ids) |> assign(:bulk_preview, nil)}
  end

  def handle_event("clear_correction_selection", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_corrections, MapSet.new())
     |> assign(:bulk_preview, nil)
     |> assign(:bulk_results, nil)}
  end

  def handle_event("preview_bulk_corrections", _params, socket) do
    user = socket.assigns.current_scope.user
    ids = MapSet.to_list(socket.assigns.selected_corrections)

    case Attendance.preview_bulk_corrections(ids, user) do
      {:ok, %{total: 0}} ->
        {:noreply, put_flash(socket, :error, "Pilih minimal satu pengajuan koreksi.")}

      {:ok, preview} ->
        {:noreply, assign(socket, :bulk_preview, preview)}

      {:error, :too_many} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Maksimal #{Attendance.bulk_correction_limit()} pengajuan per aksi massal."
         )}
    end
  end

  def handle_event("bulk_approve_corrections", _params, socket) do
    user = socket.assigns.current_scope.user
    ids = MapSet.to_list(socket.assigns.selected_corrections)

    case Attendance.bulk_approve_corrections(ids, user) do
      {:ok, result} ->
        {:noreply,
         socket
         |> assign(:bulk_results, result)
         |> assign(:bulk_preview, nil)
         |> assign(:selected_corrections, MapSet.new())
         |> put_flash(
           :info,
           "Massal selesai: #{result.approved} disetujui, #{result.skipped} dilewati, #{result.failed} gagal."
         )
         |> load_data()}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin koreksi absensi.")}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Pilih pengajuan dulu (maks 100).")}
    end
  end

  def handle_event("bulk_reject_corrections", %{"review_note" => note}, socket) do
    user = socket.assigns.current_scope.user
    ids = MapSet.to_list(socket.assigns.selected_corrections)

    case Attendance.bulk_reject_corrections(ids, user, note) do
      {:ok, result} ->
        {:noreply,
         socket
         |> assign(:bulk_results, result)
         |> assign(:bulk_preview, nil)
         |> assign(:selected_corrections, MapSet.new())
         |> put_flash(
           :info,
           "Massal selesai: #{result.rejected} ditolak, #{result.skipped} dilewati, #{result.failed} gagal."
         )
         |> load_data()}

      {:error, :review_note_required} ->
        {:noreply, put_flash(socket, :error, "Alasan penolakan bersama wajib diisi.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin koreksi absensi.")}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Pilih pengajuan dulu (maks 100).")}
    end
  end

  defp result_status_label("tepat_waktu"), do: "Tepat waktu"
  defp result_status_label("terlambat"), do: "Terlambat"
  defp result_status_label("dikoreksi"), do: "Dikoreksi"
  defp result_status_label(other), do: other

  defp bulk_outcome_label(:approved), do: "Disetujui"
  defp bulk_outcome_label(:rejected), do: "Ditolak"
  defp bulk_outcome_label(:skipped_own), do: "Dilewati (sendiri)"
  defp bulk_outcome_label(:already_reviewed), do: "Sudah diproses"
  defp bulk_outcome_label(:failed), do: "Gagal"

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

      <section
        :if={@special_leave_markers != []}
        id="special-leave-markers"
        class="mt-4 rounded-box bg-base-200/60 p-4"
      >
        <h2 class="font-semibold">Cuti khusus pada rentang ini</h2>
        <p class="text-sm text-base-content/70">
          Penanda netral: hari cuti khusus disetujui bukan alpha dan bukan hadir.
        </p>
        <ul class="mt-2 space-y-1 text-sm">
          <li :for={r <- @special_leave_markers} id={"special-leave-marker-#{r.id}"}>
            <span class="badge badge-outline whitespace-nowrap">Cuti khusus</span>
            {r.employee.name} ({r.employee.employee_code}) · {Calendar.strftime(
              r.start_date,
              "%d-%m-%Y"
            )} – {Calendar.strftime(r.end_date, "%d-%m-%Y")}
          </li>
        </ul>
      </section>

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

      <div class="mt-6">
        <h2 class="text-lg font-semibold">Antrean Koreksi Absensi</h2>

        <div
          id="correction-queue-summary"
          class="mt-2 grid grid-cols-2 gap-2 text-center text-sm md:grid-cols-4"
        >
          <div class="rounded-box p-3 ring-1 ring-base-300">
            <p class="text-lg font-semibold">{@correction_queue.summary.waiting}</p>
            <p class="text-base-content/60">Menunggu</p>
          </div>
          <div class="rounded-box p-3 ring-1 ring-base-300">
            <p class="text-lg font-semibold">{@correction_queue.summary.overdue_sla}</p>
            <p class="text-base-content/60">Melewati SLA 2×24 jam</p>
          </div>
          <div class="rounded-box p-3 ring-1 ring-base-300">
            <p class="text-lg font-semibold">{@correction_queue.summary.oldest_days} hari</p>
            <p class="text-base-content/60">Terlama menunggu</p>
          </div>
          <div class="rounded-box p-3 ring-1 ring-base-300">
            <p class="text-lg font-semibold">
              {if @correction_queue.summary.top_department,
                do: elem(@correction_queue.summary.top_department, 0),
                else: "-"}
            </p>
            <p class="text-base-content/60">
              Departemen terbanyak{if @correction_queue.summary.top_department,
                do: " (#{elem(@correction_queue.summary.top_department, 1)})"}
            </p>
          </div>
        </div>

        <.form
          for={%{}}
          id="correction-queue-filter"
          phx-change="queue_filter"
          phx-submit="queue_filter"
          class="mt-3"
        >
          <div class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Departemen</span>
              <select name="queue_filter[department_id]" class="select select-bordered min-h-11">
                <option value="">Semua</option>
                <option
                  :for={d <- @departments}
                  value={d.id}
                  selected={to_string(d.id) == @queue_filter["department_id"]}
                >
                  {d.name}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Tanggal absensi dari</span>
              <input
                type="date"
                name="queue_filter[date_from]"
                value={@queue_filter["date_from"]}
                class="input input-bordered min-h-11"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Sampai</span>
              <input
                type="date"
                name="queue_filter[date_to]"
                value={@queue_filter["date_to"]}
                class="input input-bordered min-h-11"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Umur antrean</span>
              <select name="queue_filter[age]" class="select select-bordered min-h-11">
                <option value="" selected={@queue_filter["age"] == ""}>Semua umur</option>
                <option value="sla" selected={@queue_filter["age"] == "sla"}>
                  Melewati SLA 2×24 jam
                </option>
                <option value="belum_sla" selected={@queue_filter["age"] == "belum_sla"}>
                  Belum melewati SLA
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Cari nama/kode</span>
              <input
                type="text"
                name="queue_filter[search]"
                value={@queue_filter["search"]}
                class="input input-bordered min-h-11"
                phx-debounce="300"
              />
            </label>
          </div>
        </.form>

        <div class="mt-3 flex flex-wrap items-center gap-2">
          <button
            id="select-all-corrections"
            phx-click="select_all_corrections"
            class="btn btn-outline btn-sm min-h-11"
          >
            Pilih Semua yang Tampil (maks 100)
          </button>
          <button
            id="clear-correction-selection"
            phx-click="clear_correction_selection"
            class="btn btn-ghost btn-sm min-h-11"
          >
            Bersihkan Pilihan
          </button>
          <span id="selected-corrections-count" class="text-sm">
            {MapSet.size(@selected_corrections)} terpilih
          </span>
          <button
            id="preview-bulk-corrections"
            phx-click="preview_bulk_corrections"
            class="btn btn-secondary btn-sm min-h-11"
          >
            Pratinjau Dampak Massal
          </button>
        </div>

        <div :if={@bulk_preview} id="bulk-correction-preview" class="card bg-base-200 mt-3 p-4">
          <p class="font-semibold">Pratinjau dampak ({@bulk_preview.total} pengajuan)</p>
          <p class="text-sm">
            {@bulk_preview.own_count} koreksi sendiri (dilewati bila disetujui massal) · {@bulk_preview.published_period_count} menyentuh periode payroll terbit · {@bulk_preview.draft_generated_count} masuk run draf tergenerate · {@bulk_preview.already_reviewed_count} sudah diproses.
          </p>
          <ul class="mt-2 list-disc ps-5 text-sm">
            <li :for={row <- @bulk_preview.rows} id={"bulk-preview-#{row.correction.id}"}>
              {row.correction.employee.name} — {Calendar.strftime(
                row.correction.attendance_date,
                "%d/%m/%Y"
              )}, jam diminta {Attendance.format_jakarta_time(row.correction.requested_check_in_at)}–{Attendance.format_jakarta_time(
                row.correction.requested_check_out_at
              )}, shift {if row.shift, do: row.shift.name, else: "tidak terjadwal"},
              hasil bila disetujui: {result_status_label(row.result_status)}
              <span :if={row.own?} class="font-medium text-error">
                — koreksi sendiri, tidak bisa disetujui sendiri
              </span>
              <span :if={row.payroll_marker.message} class="font-medium text-warning">
                — {row.payroll_marker.message}
              </span>
            </li>
          </ul>
          <div class="mt-3 flex flex-wrap items-end gap-2">
            <button
              id="bulk-approve-corrections"
              phx-click="bulk_approve_corrections"
              class="btn btn-primary min-h-11"
            >
              Setujui Terpilih
            </button>
            <.form
              for={%{}}
              id="bulk-reject-form"
              phx-submit="bulk_reject_corrections"
              class="flex flex-wrap items-end gap-2"
            >
              <label class="form-control">
                <span class="label-text">Alasan penolakan bersama (wajib)</span>
                <input type="text" name="review_note" class="input input-bordered min-h-11" />
              </label>
              <.button id="bulk-reject-corrections">Tolak Terpilih</.button>
            </.form>
          </div>
        </div>

        <div :if={@bulk_results} id="bulk-correction-results" class="card bg-base-200 mt-3 p-4">
          <p class="font-semibold">Hasil proses massal per baris</p>
          <ul class="mt-1 list-disc ps-5 text-sm">
            <li :for={result <- @bulk_results.results} id={"bulk-result-#{result.id}"}>
              {result.employee_name}
              <span :if={result.attendance_date}>
                ({Calendar.strftime(result.attendance_date, "%d/%m/%Y")})
              </span>
              — {bulk_outcome_label(result.outcome)}: {result.message}
            </li>
          </ul>
        </div>

        <p :if={@correction_queue.rows == []} id="corrections-empty" class="mt-3 text-sm">
          Tidak ada pengajuan koreksi yang menunggu pada filter ini.
        </p>

        <div
          :for={row <- @correction_queue.rows}
          id={"correction-#{row.correction.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <div class="flex flex-wrap items-start gap-3">
            <input
              type="checkbox"
              id={"select-correction-#{row.correction.id}"}
              phx-click="toggle_correction"
              phx-value-id={row.correction.id}
              checked={MapSet.member?(@selected_corrections, row.correction.id)}
              class="checkbox checkbox-primary mt-1 min-h-11 min-w-11"
              aria-label={"Pilih koreksi #{row.correction.employee.name}"}
            />
            <div class="min-w-0 flex-1">
              <p class="font-semibold">
                {row.correction.employee.name} ({row.correction.employee.employee_code})
                <span :if={row.correction.employee.department} class="font-normal opacity-70">
                  · {row.correction.employee.department.name}
                </span>
              </p>
              <p class="mt-1 flex flex-wrap gap-1">
                <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                  Menunggu {row.age_label}
                </span>
                <span
                  :if={row.overdue_sla?}
                  class="badge badge-error h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >
                  Melewati SLA 2×24 jam
                </span>
                <span
                  :if={row.own?}
                  class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >
                  Koreksi sendiri
                </span>
                <span
                  :if={row.payroll_marker.kind == :published}
                  class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >
                  Periode payroll terbit
                </span>
              </p>
              <p>
                Tanggal {Calendar.strftime(row.correction.attendance_date, "%d/%m/%Y")},
                jam diminta {Attendance.format_jakarta_time(row.correction.requested_check_in_at)}–{Attendance.format_jakarta_time(
                  row.correction.requested_check_out_at
                )} WIB, shift {if row.shift, do: row.shift.name, else: "tidak terjadwal"},
                hasil bila disetujui: {result_status_label(row.result_status)}
              </p>
              <p>Alasan: {row.correction.reason}</p>
              <p class="text-sm">Status: {Correction.status_label(row.correction.status)}</p>
              <p :if={row.payroll_marker.message} class="text-sm font-medium text-warning">
                {row.payroll_marker.message}
                <.link
                  :if={row.payroll_marker.run_id}
                  navigate={~p"/hr/penggajian/#{row.payroll_marker.run_id}"}
                  class="link"
                >
                  Buka run
                </.link>
              </p>
            </div>
          </div>
          <div class="flex flex-wrap gap-3 items-end">
            <.button
              id={"approve-correction-#{row.correction.id}"}
              phx-click="approve_correction"
              phx-value-id={row.correction.id}
            >
              Setujui Koreksi
            </.button>
            <.form
              for={%{}}
              id={"reject-correction-form-#{row.correction.id}"}
              phx-submit="reject_correction"
              class="flex gap-2 items-end"
            >
              <input type="hidden" name="correction_id" value={row.correction.id} />
              <label class="form-control">
                <span class="label-text">Alasan penolakan</span>
                <input type="text" name="review_note" class="input input-bordered min-h-11" />
              </label>
              <.button id={"reject-correction-#{row.correction.id}"}>Tolak Koreksi</.button>
            </.form>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
