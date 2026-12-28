defmodule HrisWeb.Hr.LeaveLive.Index do
  @moduledoc """
  Antrean cuti/izin tahap 2 HR + riwayat (FR-06) + cuti khusus
  FR-21 Sprint 23: panel bukti menyusul, catat atas nama karyawan,
  ubah tanggal mulai sebelum final, pembatalan HR, konfigurasi
  cuti khusus per jenis (durasi/dibayar/bukti/jalur/aktif, alasan +
  riwayat, peringatan di bawah acuan aturan). Izin leave.view;
  aksi butuh leave.approve_hr (tanpa permission baru).
  Default melahirkan 90 hari Pasal 82; perpanjangan/tahap upah
  UU 4/2024 ditandai [konfirmasi HR/ahli].
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Employees
  alias Hris.Leave
  alias Hris.Leave.{Request, TypeConfig}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Cuti & Izin")
     |> assign(:departments, Employees.list_departments())
     |> assign(:employees, Employees.list_employees(active: true))
     |> assign(:filters, %{
       "status" => "",
       "leave_type" => "",
       "department_id" => "",
       "date_from" => "",
       "date_to" => "",
       "year" => to_string(Attendance.jakarta_today().year)
     })
     |> allow_upload(:on_behalf_evidence,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Leave.attachment_max_bytes()
     )
     |> load()}
  end

  defp load(socket) do
    filters = socket.assigns.filters

    socket
    |> assign(:queue, Leave.list_hr_queue())
    |> assign(:pending_evidence, Leave.list_pending_evidence())
    |> assign(:configs, Leave.list_type_configs())
    |> assign(:config_history, Leave.list_config_history())
    |> assign(
      :requests,
      Leave.list_requests(
        status: filters["status"],
        leave_type: filters["leave_type"],
        department_id: filters["department_id"],
        date_from: parse_date(filters["date_from"]),
        date_to: parse_date(filters["date_to"])
      )
    )
  end

  defp parse_date(value) do
    case Date.from_iso8601(value || "") do
      {:ok, date} -> date
      _ -> nil
    end
  end

  @impl true
  def handle_event("filter", %{"filters" => filters}, socket) do
    filters = Map.merge(socket.assigns.filters, filters)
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
         socket |> put_flash(:info, "Pengajuan ditolak dengan alasan tercatat.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("create_on_behalf", %{"on_behalf" => params}, socket) do
    user = socket.assigns.current_scope.user

    with {:ok, employee_id} <- parse_id(params["employee_id"]),
         employee <- Enum.find(socket.assigns.employees, &(&1.id == employee_id)),
         true <- not is_nil(employee),
         {:ok, start_date} <- parse_date_result(params["start_date"]),
         {:ok, end_date} <- parse_date_result(params["end_date"]),
         {:ok, attachment, socket} <- consume_evidence(socket) do
      attrs = %{
        leave_type: params["leave_type"],
        start_date: start_date,
        end_date: end_date,
        reason: params["reason"],
        attachment: attachment,
        agreed_extra_days: parse_int(params["agreed_extra_days"]),
        agreement_note: params["agreement_note"]
      }

      case Leave.create_request_on_behalf(user, employee, attrs) do
        {:ok, _request} ->
          {:noreply,
           socket |> put_flash(:info, "Cuti khusus tercatat atas nama karyawan.") |> load()}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
      end
    else
      {:error, message, socket} -> {:noreply, put_flash(socket, :error, message)}
      _ -> {:noreply, put_flash(socket, :error, "Karyawan dan tanggal wajib diisi dengan benar.")}
    end
  end

  def handle_event("update_start_date", params, socket) do
    user = socket.assigns.current_scope.user
    request = Leave.get_request!(params["request_id"])

    case parse_date_result(params["start_date"]) do
      {:ok, start_date} ->
        case Leave.update_start_date_hr(user, request, start_date, params["reason"]) do
          {:ok, _request} ->
            {:noreply,
             socket |> put_flash(:info, "Tanggal mulai diubah, tercatat di riwayat.") |> load()}

          {:error, reason} ->
            {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Tanggal mulai tidak valid.")}
    end
  end

  def handle_event("cancel", %{"request_id" => id, "cancellation_reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    request = Leave.get_request!(id)

    case Leave.cancel_request(request, user, reason) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan dibatalkan HR.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("set_evidence", params, socket) do
    user = socket.assigns.current_scope.user
    request = Leave.get_request!(params["request_id"])

    case Leave.set_evidence_status(user, request, params["evidence_status"], params["reason"]) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Status bukti diperbarui.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("update_config", %{"config" => params}, socket) do
    user = socket.assigns.current_scope.user

    attrs = %{
      max_days: parse_int(params["max_days"]),
      paid: params["paid"] == "true",
      evidence_required: params["evidence_required"] == "true",
      approval_flow: params["approval_flow"],
      active: params["active"] == "true"
    }

    case Leave.update_type_config(user, params["leave_type"], attrs, params["reason"]) do
      {:ok, _config} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Konfigurasi diperbarui untuk pengajuan baru; pengajuan lama memakai snapshot."
         )
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  defp consume_evidence(socket) do
    upload = socket.assigns.uploads.on_behalf_evidence

    cond do
      upload.entries == [] ->
        {:ok, nil, socket}

      Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
        {:error, "Bukti tidak valid: gambar jpg/png/webp atau PDF, maks 5 MB.", socket}

      true ->
        [attachment] =
          consume_uploaded_entries(socket, :on_behalf_evidence, fn %{path: path}, entry ->
            {:ok, %{binary: File.read!(path), content_type: entry.client_type}}
          end)

        {:ok, attachment, socket}
    end
  end

  defp parse_id(value) do
    case Integer.parse(to_string(value || "")) do
      {id, ""} -> {:ok, id}
      _ -> :error
    end
  end

  defp parse_date_result(value) do
    case Date.from_iso8601(value || "") do
      {:ok, date} -> {:ok, date}
      _ -> :error
    end
  end

  defp parse_int(value) do
    case Integer.parse(to_string(value || "0")) do
      {int, ""} -> int
      _ -> 0
    end
  end

  defp error_message(:cannot_approve_own),
    do: "Tidak bisa menyetujui/menolak pengajuan sendiri; butuh HR lain."

  defp error_message(:unauthorized),
    do: "Anda tidak memiliki izin untuk aksi ini (butuh leave.approve_hr)."

  defp error_message(:invalid_status), do: "Pengajuan ini sudah diproses atau bukan menunggu HR."
  defp error_message(:rejection_reason_required), do: "Alasan penolakan wajib diisi."

  defp error_message(:insufficient_balance),
    do: "Saldo cuti tahunan karyawan tidak cukup, pengajuan tidak bisa disetujui."

  defp error_message(:evidence_required), do: "Jenis ini wajib bukti dokumen saat pengajuan."
  defp error_message(:evidence_invalid_type), do: "Bukti harus gambar jpg/png/webp atau PDF."
  defp error_message(:evidence_too_large), do: "Bukti maks 5 MB."

  defp error_message({:duration_exceeds_default, max}),
    do: "Durasi melebihi hak maksimum #{max} hari untuk jenis ini."

  defp error_message(:agreement_note_required),
    do: "Tambahan hari pendampingan wajib catatan kesepakatan."

  defp error_message(:submitted_too_late), do: "Pengajuan sesudah kejadian maks 7 hari."
  defp error_message(:backdate_not_allowed), do: "Jenis ini tidak bisa diajukan mundur."
  defp error_message(:leave_type_inactive), do: "Jenis cuti khusus ini dinonaktifkan."
  defp error_message(:overlap), do: "Pengajuan tumpang tindih dengan pengajuan lain."
  defp error_message(:invalid_dates), do: "Tanggal selesai tidak boleh sebelum tanggal mulai."
  defp error_message(:change_reason_required), do: "Alasan perubahan wajib diisi."
  defp error_message(:cancellation_reason_required), do: "Alasan pembatalan wajib diisi."
  defp error_message(:already_final), do: "Tanggal hanya bisa diubah sebelum persetujuan final."
  defp error_message(:already_finished), do: "Pengajuan yang sudah selesai tidak bisa dibatalkan."
  defp error_message(:only_special_on_behalf), do: "Catat atas nama hanya untuk cuti khusus."
  defp error_message(:only_special), do: "Aksi ini hanya untuk cuti khusus."
  defp error_message(:only_special_cancellable), do: "Pembatalan di sini hanya untuk cuti khusus."
  defp error_message({:attachment_storage_failed, _}), do: "Lampiran gagal disimpan, coba lagi."

  defp error_message(%Ecto.Changeset{} = changeset) do
    messages =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join(", ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)

    "Data belum valid: #{messages}"
  end

  defp error_message(_other), do: "Memproses pengajuan gagal, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/cuti">
      <.header>
        Cuti & Izin
        <:subtitle>
          FR-06/FR-21 — antrean tahap HR, bukti menyusul, konfigurasi cuti khusus.
        </:subtitle>
      </.header>

      <section class="grid grid-cols-2 gap-3 lg:grid-cols-4" id="hr-leave-strip">
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Menunggu HR</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@queue)}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Bukti menyusul</p>
          <p class="pt-1 text-2xl font-bold tabular-nums">{length(@pending_evidence)}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Jenis khusus aktif</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {Enum.count(@configs, & &1.active)}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Riwayat tampil</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@requests)}</p>
        </div>
      </section>

      <div class="mt-8">
        <h2 class="text-lg font-semibold">Menunggu HR</h2>
        <p :if={@queue == []} id="hr-queue-empty" class="text-sm">
          Tidak ada pengajuan yang menunggu persetujuan HR.
        </p>
        <article
          :for={r <- @queue}
          id={"leave-request-#{r.id}"}
          class="card bg-base-200 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">
            {r.employee.name} ({r.employee.employee_code})
            <span :if={Request.without_supervisor?(r)} class="badge badge-outline whitespace-nowrap">
              Tanpa atasan
            </span>
            <span :if={r.created_by_id} class="badge badge-outline whitespace-nowrap">
              Dicatat HR atas nama
            </span>
          </p>
          <p>
            {Request.leave_type_label(r.leave_type)} · {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(
              r.end_date,
              "%d-%m-%Y"
            )} ({r.days} hari kalender)
          </p>
          <p>Alasan: {r.reason}</p>
          <p class="flex flex-wrap gap-1 text-sm">
            <span :if={Request.special?(r.leave_type)} class="badge badge-outline whitespace-nowrap">
              {Request.evidence_status_label(r.evidence_status)}
            </span>
            <span :if={r.submitted_late} class="badge badge-outline whitespace-nowrap">
              Diajukan sesudah kejadian
            </span>
            <span :if={r.parent_request_id} class="badge badge-outline whitespace-nowrap">
              Perpanjangan dari #{r.parent_request_id}
            </span>
            <span
              :if={get_in(r.pay_stage || %{}, ["stages"])}
              class="badge badge-outline whitespace-nowrap"
            >
              Tahap upah {Enum.map_join(r.pay_stage["stages"], "/", &"#{&1}%")}{if r.parent_request_id,
                do: " [konfirmasi HR/ahli]"}
            </span>
          </p>
          <p :if={r.attachment_key} class="text-sm">
            <a href={~p"/cuti/surat-dokter/#{r.id}"} class="link" target="_blank">Lihat bukti</a>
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
          <div :if={Request.special?(r.leave_type)} class="flex flex-wrap gap-4">
            <.form
              for={%{}}
              id={"update-start-form-#{r.id}"}
              phx-submit="update_start_date"
              class="flex flex-wrap gap-2 items-end"
            >
              <input type="hidden" name="request_id" value={r.id} />
              <label class="form-control">
                <span class="label-text">Ubah tanggal mulai (sebelum final)</span>
                <input
                  type="date"
                  name="start_date"
                  value={r.start_date}
                  class="input input-bordered"
                />
              </label>
              <label class="form-control">
                <span class="label-text">Alasan</span>
                <input type="text" name="reason" class="input input-bordered" />
              </label>
              <.button id={"update-start-#{r.id}"}>Ubah tanggal</.button>
            </.form>
            <.form
              for={%{}}
              id={"cancel-leave-form-#{r.id}"}
              phx-submit="cancel"
              class="flex gap-2 items-end"
            >
              <input type="hidden" name="request_id" value={r.id} />
              <label class="form-control">
                <span class="label-text">Alasan pembatalan</span>
                <input type="text" name="cancellation_reason" class="input input-bordered" />
              </label>
              <.button id={"cancel-leave-#{r.id}"}>Batalkan</.button>
            </.form>
          </div>
        </article>
      </div>

      <section id="pending-evidence-panel" class="mt-8 rounded-box bg-base-200/60 p-4">
        <h2 class="text-lg font-semibold">Panel Bukti Menyusul</h2>
        <p :if={@pending_evidence == []} id="pending-evidence-empty" class="text-sm">
          Tidak ada bukti menyusul.
        </p>
        <article
          :for={r <- @pending_evidence}
          id={"pending-evidence-#{r.id}"}
          class="card bg-base-100 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">
            {r.employee.name} ({r.employee.employee_code}) · {Request.leave_type_label(r.leave_type)}
          </p>
          <p class="text-sm">
            {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(r.end_date, "%d-%m-%Y")} · {Request.status_label(
              r.status
            )} · bukti menyusul sejak {Calendar.strftime(
              DateTime.to_date(r.inserted_at),
              "%d-%m-%Y"
            )}
          </p>
          <.form
            for={%{}}
            id={"set-evidence-form-#{r.id}"}
            phx-submit="set_evidence"
            class="flex flex-wrap gap-2 items-end"
          >
            <input type="hidden" name="request_id" value={r.id} />
            <label class="form-control">
              <span class="label-text">Status bukti</span>
              <select name="evidence_status" class="select select-bordered">
                <option value="lengkap">Bukti lengkap</option>
                <option value="tidak_wajib">Bukti tidak wajib</option>
                <option value="menyusul">Tetap menyusul</option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Alasan</span>
              <input type="text" name="reason" class="input input-bordered" />
            </label>
            <.button id={"set-evidence-#{r.id}"}>Simpan status bukti</.button>
          </.form>
        </article>
      </section>

      <section id="on-behalf-panel" class="mt-8 rounded-box bg-base-200/60 p-4">
        <h2 class="text-lg font-semibold">Catat Cuti Khusus atas Nama Karyawan</h2>
        <p class="text-sm">
          Untuk kejadian yang waktunya tidak bisa direncanakan persis (mis. melahirkan).
          Persetujuan tetap tidak bisa oleh karyawan pemilik sendiri.
        </p>
        <.form for={%{}} id="on-behalf-form" phx-submit="create_on_behalf" class="mt-3 space-y-3">
          <div class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Karyawan</span>
              <select name="on_behalf[employee_id]" class="select select-bordered" required>
                <option value="">— pilih karyawan —</option>
                <option :for={e <- @employees} value={e.id}>{e.name} ({e.employee_code})</option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Jenis khusus</span>
              <select name="on_behalf[leave_type]" class="select select-bordered">
                <option :for={config <- Enum.filter(@configs, & &1.active)} value={config.leave_type}>
                  {Request.leave_type_label(config.leave_type)} — maks {config.max_days} hari
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Tanggal mulai</span>
              <input type="date" name="on_behalf[start_date]" class="input input-bordered" required />
            </label>
            <label class="form-control">
              <span class="label-text">Tanggal selesai</span>
              <input type="date" name="on_behalf[end_date]" class="input input-bordered" required />
            </label>
          </div>
          <label class="form-control">
            <span class="label-text">Alasan (hanya karyawan + HR)</span>
            <input type="text" name="on_behalf[reason]" class="input input-bordered" required />
          </label>
          <label class="label" for={@uploads.on_behalf_evidence.ref}>
            Bukti (wajib melahirkan/keguguran; lain boleh menyusul)
          </label>
          <.live_file_input upload={@uploads.on_behalf_evidence} class="file-input" />
          <p :for={entry <- @uploads.on_behalf_evidence.entries} class="text-sm">
            {entry.client_name}
          </p>
          <.button id="submit-on-behalf">Catat atas nama</.button>
        </.form>
      </section>

      <section id="leave-config-panel" class="mt-8 rounded-box bg-base-200/60 p-4">
        <h2 class="text-lg font-semibold">Konfigurasi Cuti Khusus</h2>
        <p class="text-sm">
          Default melahirkan 90 hari = UU 13/2003 Pasal 82 (1,5 + 1,5 bulan).
          Perpanjangan + tahap upah UU 4/2024 (UU KIA) <strong>[konfirmasi HR/ahli]</strong>
          — bukan fakta kebijakan perusahaan.
          Perubahan beralasan + riwayat, hanya berlaku pengajuan baru.
        </p>
        <article
          :for={config <- @configs}
          id={"leave-config-#{config.leave_type}"}
          class="card bg-base-100 p-4 space-y-2 mt-3"
        >
          <p class="font-semibold">
            {Request.leave_type_label(config.leave_type)}
            <span class="badge badge-outline whitespace-nowrap">Maks {config.max_days} hari</span>
            <span :if={!config.active} class="badge badge-outline whitespace-nowrap">Nonaktif</span>
            <span
              :if={Leave.below_legal_default?(config)}
              class="badge badge-warning whitespace-nowrap"
              id={"below-default-#{config.leave_type}"}
            >
              Di bawah acuan aturan — pastikan kebijakan perusahaan
            </span>
          </p>
          <p class="text-sm">{Leave.legal_reference(config.leave_type)}</p>
          <.form
            for={%{}}
            id={"config-form-#{config.leave_type}"}
            phx-submit="update_config"
            class="flex flex-wrap gap-3 items-end"
          >
            <input type="hidden" name="config[leave_type]" value={config.leave_type} />
            <label class="form-control">
              <span class="label-text">Maks hari</span>
              <input
                type="number"
                name="config[max_days]"
                value={config.max_days}
                min="1"
                max="365"
                class="input input-bordered w-28"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Dibayar penuh</span>
              <select name="config[paid]" class="select select-bordered">
                <option value="true" selected={config.paid}>Ya</option>
                <option value="false" selected={!config.paid}>Tidak</option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Bukti wajib di depan</span>
              <select name="config[evidence_required]" class="select select-bordered">
                <option value="true" selected={config.evidence_required}>Wajib</option>
                <option value="false" selected={!config.evidence_required}>Boleh menyusul</option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Jalur persetujuan</span>
              <select name="config[approval_flow]" class="select select-bordered">
                <option
                  :for={flow <- TypeConfig.approval_flows()}
                  value={flow}
                  selected={config.approval_flow == flow}
                >
                  {TypeConfig.approval_flow_label(flow)}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Aktif</span>
              <select name="config[active]" class="select select-bordered">
                <option value="true" selected={config.active}>Aktif</option>
                <option value="false" selected={!config.active}>Nonaktif</option>
              </select>
            </label>
            <label class="form-control grow">
              <span class="label-text">Alasan perubahan (wajib)</span>
              <input type="text" name="config[reason]" class="input input-bordered" />
            </label>
            <.button id={"save-config-#{config.leave_type}"}>Simpan</.button>
          </.form>
        </article>

        <div :if={@config_history != []} id="config-history" class="mt-4">
          <h3 class="font-semibold">Riwayat Konfigurasi</h3>
          <ul class="mt-2 space-y-1 text-sm">
            <li :for={h <- @config_history} id={"config-history-#{h.id}"}>
              {Request.leave_type_label(h.leave_type)}: maks {h.old_values["max_days"]} → {h.new_values[
                "max_days"
              ]} hari — {h.reason}
              <span :if={h.actor}>oleh {h.actor.email}</span>
            </li>
          </ul>
        </div>
      </section>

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
              <option value="khusus" selected={@filters["leave_type"] == "khusus"}>
                Cuti khusus (semua)
              </option>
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
          <label class="form-control">
            <span class="label-text">Tanggal mulai</span>
            <input
              type="date"
              name="filters[date_from]"
              value={@filters["date_from"]}
              class="input input-bordered"
              id="leave-filter-date-from"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Tanggal selesai</span>
            <input
              type="date"
              name="filters[date_to]"
              value={@filters["date_to"]}
              class="input input-bordered"
              id="leave-filter-date-to"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Tahun saldo (laporan)</span>
            <input
              type="number"
              name="filters[year]"
              value={@filters["year"]}
              min="2000"
              max="2100"
              class="input input-bordered w-32"
              id="leave-filter-year"
            />
          </label>
        </.form>

        <div class="mt-3">
          <.report_export_button
            :if={Hris.Authorization.can?(@current_scope.user, "reports.export")}
            id="unduh-laporan-cuti"
            report="cuti"
            params={@filters}
            datasets={[
              {"pengajuan", "Pengajuan"},
              {"saldo", "Saldo cuti"}
            ]}
            pdf_note="PDF ringkas: pengajuan tanpa alasan/penyetuju, lalu saldo penuh. Detail lengkap di CSV/XLSX."
          />
        </div>

        <p :if={@requests == []} id="leave-history-empty" class="text-sm mt-3">
          Tidak ada pengajuan sesuai filter.
        </p>
        <article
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
            <span :if={Request.without_supervisor?(r)} class="badge badge-outline whitespace-nowrap">
              Tanpa atasan
            </span>
            <span :if={Request.special?(r.leave_type)} class="badge badge-outline whitespace-nowrap">
              {Request.evidence_status_label(r.evidence_status)}
            </span>
            <span :if={r.submitted_late} class="badge badge-outline whitespace-nowrap">
              Diajukan sesudah kejadian
            </span>
          </p>
          <p :if={r.status == "ditolak"} class="text-sm">Alasan penolakan: {r.rejection_reason}</p>
          <p :if={r.status == "dibatalkan"} class="text-sm">
            Alasan pembatalan: {r.cancellation_reason}
          </p>
          <.form
            :if={
              Request.special?(r.leave_type) and r.status == "disetujui" and
                Date.compare(r.end_date, Attendance.jakarta_today()) != :lt
            }
            for={%{}}
            id={"cancel-history-form-#{r.id}"}
            phx-submit="cancel"
            class="flex gap-2 items-end pt-2"
          >
            <input type="hidden" name="request_id" value={r.id} />
            <label class="form-control">
              <span class="label-text">Alasan pembatalan HR</span>
              <input type="text" name="cancellation_reason" class="input input-bordered" />
            </label>
            <.button id={"cancel-history-#{r.id}"}>Batalkan</.button>
          </.form>
        </article>
      </div>
    </Layouts.app>
    """
  end
end
