defmodule HrisWeb.CutiSayaLive do
  @moduledoc """
  Cuti Saya (FR-06 + FR-21 cuti khusus Sprint 23): saldo tahunan,
  pengajuan cuti/izin biasa dan cuti khusus (melahirkan, keguguran,
  pendampingan, menikah, berduka, dll — tidak memotong saldo,
  probation/Harian tidak terblokir untuk khusus), bukti menyusul,
  perpanjangan melahirkan/keguguran ber-surat dokter, pembatalan.
  Default melahirkan 90 hari Pasal 82; perpanjangan/tahap upah
  UU 4/2024 ditandai [konfirmasi HR/ahli], bukan fakta kebijakan.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Employees.Employee
  alias Hris.Leave
  alias Hris.Leave.Request
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Cuti Saya")
     |> assign(:employee, employee)
     |> assign(:configs, Leave.list_type_configs())
     |> allow_upload(:doctor_note,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Leave.attachment_max_bytes()
     )
     |> allow_upload(:evidence,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Leave.attachment_max_bytes()
     )
     |> allow_upload(:extension_evidence,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Leave.attachment_max_bytes()
     )
     |> assign_form()
     |> load_leave()}
  end

  defp assign_form(socket, params \\ %{}) do
    today = Attendance.jakarta_today()

    defaults = %{
      "leave_type" => default_type(socket),
      "start_date" => Date.to_iso8601(today),
      "end_date" => Date.to_iso8601(today),
      "reason" => "",
      "agreed_extra_days" => "0",
      "agreement_note" => ""
    }

    assign(socket, :form, to_form(Map.merge(defaults, params), as: :leave))
  end

  defp default_type(socket) do
    if special_only?(socket.assigns[:employee]), do: "menikah", else: "tahunan"
  end

  defp special_only?(nil), do: false

  defp special_only?(employee) do
    employee.status == "harian" or
      Employee.in_probation?(employee, Attendance.jakarta_today())
  end

  defp load_leave(socket) do
    case socket.assigns.employee do
      nil ->
        socket |> assign(:balance, nil) |> assign(:requests, [])

      employee ->
        balance =
          case Leave.balance_summary(employee) do
            {:ok, summary} -> summary
            {:error, _reason} -> nil
          end

        socket
        |> assign(:balance, balance)
        |> assign(:requests, Leave.list_for_employee(employee.id))
        |> assign(:configs, Leave.list_type_configs())
    end
  end

  @impl true
  def handle_event("validate", %{"leave" => params}, socket) do
    {:noreply, assign_form(socket, params)}
  end

  def handle_event("submit", %{"leave" => params}, socket) do
    employee = socket.assigns.employee

    with {:ok, start_date} <- parse_date(params["start_date"]),
         {:ok, end_date} <- parse_date(params["end_date"]),
         {:ok, attachment, socket} <- consume_upload(socket, :doctor_note) do
      attrs = %{
        leave_type: params["leave_type"],
        start_date: start_date,
        end_date: end_date,
        reason: params["reason"],
        attachment: attachment,
        agreed_extra_days: parse_int(params["agreed_extra_days"]),
        agreement_note: params["agreement_note"]
      }

      case Leave.create_request(employee, attrs) do
        {:ok, request} ->
          {:noreply,
           socket
           |> put_flash(:info, submitted_message(request))
           |> assign_form()
           |> load_leave()}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> assign_form(params)}
      end
    else
      {:error, message, socket} ->
        {:noreply, socket |> put_flash(:error, message) |> assign_form(params)}

      :error ->
        {:noreply,
         socket
         |> put_flash(:error, "Tanggal mulai dan selesai wajib diisi dengan benar.")
         |> assign_form(params)}
    end
  end

  def handle_event("upload_evidence", %{"evidence" => params}, socket) do
    user = socket.assigns.current_scope.user

    with {:ok, request_id} <- parse_id(params["request_id"]),
         {:ok, attachment, socket} <- consume_upload(socket, :evidence),
         true <- not is_nil(attachment) do
      request = Leave.get_request!(request_id)

      case Leave.upload_evidence(request, user, attachment) do
        {:ok, _request} ->
          {:noreply,
           socket |> put_flash(:info, "Bukti terunggah, status bukti lengkap.") |> load_leave()}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_leave()}
      end
    else
      {:error, message, socket} -> {:noreply, put_flash(socket, :error, message)}
      _ -> {:noreply, put_flash(socket, :error, "Pilih pengajuan dan berkas bukti dulu.")}
    end
  end

  def handle_event("submit_extension", %{"extension" => params}, socket) do
    with {:ok, parent_id} <- parse_id(params["parent_request_id"]),
         {:ok, start_date} <- parse_date(params["start_date"]),
         {:ok, end_date} <- parse_date(params["end_date"]),
         {:ok, attachment, socket} <- consume_upload(socket, :extension_evidence) do
      parent = Leave.get_request!(parent_id)

      attrs = %{
        start_date: start_date,
        end_date: end_date,
        reason: params["reason"],
        attachment: attachment
      }

      case Leave.create_extension(parent, attrs) do
        {:ok, _request} ->
          {:noreply,
           socket
           |> put_flash(:info, "Perpanjangan terkirim, menunggu persetujuan HR.")
           |> load_leave()}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_leave()}
      end
    else
      {:error, message, socket} ->
        {:noreply, put_flash(socket, :error, message)}

      :error ->
        {:noreply, put_flash(socket, :error, "Tanggal perpanjangan wajib diisi dengan benar.")}
    end
  end

  def handle_event("cancel", %{"request_id" => id, "cancellation_reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    request = Leave.get_request!(id)

    case Leave.cancel_request(request, user, reason) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan dibatalkan.") |> load_leave()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_leave()}
    end
  end

  defp submitted_message(request) do
    cond do
      Request.without_supervisor?(request) ->
        "Pengajuan terkirim, menunggu persetujuan HR (tanpa atasan langsung)."

      request.status == "menunggu_atasan" and
          get_in(request.config_snapshot || %{}, ["approval_flow"]) == "atasan_saja" ->
        "Pengajuan terkirim, cukup persetujuan atasan (HR melihat)."

      request.leave_type == "izin_mendadak" ->
        "Izin mendadak terkirim, menunggu persetujuan atasan."

      true ->
        "Pengajuan terkirim, menunggu persetujuan atasan."
    end
  end

  defp consume_upload(socket, name) do
    upload = Map.fetch!(socket.assigns.uploads, name)
    entries = upload.entries

    cond do
      entries == [] ->
        {:ok, nil, socket}

      Enum.any?(entries, &(upload_errors(upload, &1) != [])) ->
        {:error, "Bukti tidak valid: gambar jpg/png/webp atau PDF, maks 5 MB.", socket}

      true ->
        [attachment] =
          consume_uploaded_entries(socket, name, fn %{path: path}, entry ->
            {:ok, %{binary: File.read!(path), content_type: entry.client_type}}
          end)

        {:ok, attachment, socket}
    end
  end

  defp parse_date(date_string) do
    case Date.from_iso8601(date_string || "") do
      {:ok, date} -> {:ok, date}
      _ -> :error
    end
  end

  defp parse_id(value) do
    case Integer.parse(to_string(value || "")) do
      {id, ""} -> {:ok, id}
      _ -> :error
    end
  end

  defp parse_int(value) do
    case Integer.parse(to_string(value || "0")) do
      {int, ""} -> int
      _ -> 0
    end
  end

  defp error_message(:daily_leave_tbd),
    do:
      "Hak cuti tahunan karyawan Harian belum diputuskan (TBD OI-09). Cuti khusus tetap bisa diajukan."

  defp error_message(:in_probation),
    do:
      "Selama masa probation belum dapat cuti tahunan/sakit/izin mendadak. Cuti khusus tetap bisa diajukan."

  defp error_message(:doctor_note_required), do: "Cuti sakit wajib melampirkan surat dokter."

  defp error_message(:doctor_note_invalid_type),
    do: "Surat dokter harus gambar jpg/png/webp atau PDF."

  defp error_message(:doctor_note_too_large), do: "Surat dokter maks 5 MB."

  defp error_message(:evidence_required),
    do: "Jenis ini wajib bukti dokumen saat pengajuan (surat keterangan dokter/bidan)."

  defp error_message(:evidence_invalid_type), do: "Bukti harus gambar jpg/png/webp atau PDF."
  defp error_message(:evidence_too_large), do: "Bukti maks 5 MB."

  defp error_message({:duration_exceeds_default, max}),
    do:
      "Durasi melebihi hak maksimum #{max} hari untuk jenis ini. Ajukan lebih pendek, atau perpanjangan ber-surat dokter untuk melahirkan/keguguran."

  defp error_message(:agreement_note_required),
    do: "Tambahan hari pendampingan persalinan wajib catatan kesepakatan."

  defp error_message(:agreed_extra_not_allowed),
    do: "Tambahan hari kesepakatan hanya untuk pendampingan persalinan (maks +3 hari)."

  defp error_message(:invalid_agreed_extra_days), do: "Tambahan hari kesepakatan harus 0–3 hari."

  defp error_message(:submitted_too_late),
    do: "Pengajuan sesudah kejadian maks 7 hari sesudah tanggal mulai. Hubungi HR."

  defp error_message(:backdate_not_allowed),
    do: "Jenis ini tidak bisa diajukan mundur. Hubungi HR bila kejadian sudah lewat."

  defp error_message(:leave_type_inactive), do: "Jenis cuti khusus ini sedang dinonaktifkan HR."

  defp error_message(:extension_parent_invalid),
    do: "Perpanjangan hanya dari cuti melahirkan/keguguran yang sudah disetujui."

  defp error_message(:extension_must_follow_parent),
    do: "Tanggal mulai perpanjangan harus sesudah tanggal selesai pengajuan asal."

  defp error_message(:insufficient_balance),
    do: "Saldo cuti tahunan tidak cukup untuk pengajuan ini."

  defp error_message(:overlap),
    do: "Pengajuan tumpang tindih dengan pengajuan cuti/izin lain yang belum ditolak/dibatalkan."

  defp error_message(:invalid_dates), do: "Tanggal selesai tidak boleh sebelum tanggal mulai."
  defp error_message(:cancellation_reason_required), do: "Alasan pembatalan wajib diisi."

  defp error_message(:only_hr_can_cancel_running),
    do: "Pengajuan yang sudah berjalan hanya bisa dibatalkan HR beralasan."

  defp error_message(:already_finished), do: "Pengajuan yang sudah selesai tidak bisa dibatalkan."
  defp error_message(:unauthorized), do: "Anda tidak memiliki izin untuk aksi ini."
  defp error_message(:invalid_status), do: "Pengajuan ini sudah tidak bisa diubah."

  defp error_message({:attachment_storage_failed, _reason}),
    do: "Lampiran gagal disimpan, coba lagi."

  defp error_message(%Ecto.Changeset{} = changeset),
    do: "Pengajuan ditolak: #{changeset_errors(changeset)}"

  defp error_message(_other), do: "Pengajuan gagal, coba lagi."

  defp changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp selected_config(assigns) do
    type = assigns.form[:leave_type].value
    Enum.find(assigns.configs, &(&1.leave_type == type))
  end

  defp pending_evidence(requests),
    do:
      Enum.filter(
        requests,
        &(&1.evidence_status == "menyusul" and &1.status not in ["ditolak", "dibatalkan"])
      )

  defp extendable(requests) do
    Enum.filter(
      requests,
      &(&1.leave_type in ["melahirkan", "keguguran"] and &1.status == "disetujui" and
          is_nil(&1.parent_request_id))
    )
  end

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:selected_config, selected_config(assigns))
      |> assign(:special_only?, special_only?(assigns.employee))
      |> assign(:pending_evidence, pending_evidence(assigns.requests))
      |> assign(:extendable, extendable(assigns.requests))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/cuti-saya">
      <.header>
        Cuti Saya
        <:subtitle>
          FR-06/FR-21 — cuti tahunan 12 hari/tahun; cuti khusus tidak memotong saldo tahunan.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi belum bisa mengajukan
          cuti. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-6">
        <section class="grid grid-cols-2 gap-3 lg:grid-cols-4" id="leave-summary-strip">
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Saldo tahunan tersedia</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {if @balance, do: @balance.total_remaining, else: "-"}
            </p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Pengajuan saya</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@requests)}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Bukti menyusul</p>
            <p class="pt-1 text-2xl font-bold tabular-nums">{length(@pending_evidence)}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Cuti khusus aktif</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@configs, & &1.active)}
            </p>
          </div>
        </section>

        <div :if={@employee.status == "harian"} id="daily-leave-tbd-note" class="alert alert-warning">
          <p>
            Hak cuti tahunan karyawan Harian belum diputuskan (TBD OI-09), tetapi
            <strong>cuti khusus tetap bisa diajukan</strong> dan tidak memotong saldo.
          </p>
        </div>

        <div
          :if={Employee.in_probation?(@employee, Attendance.jakarta_today())}
          id="probation-note"
          class="alert alert-warning"
        >
          <p>
            Anda masih dalam masa probation (sampai {Calendar.strftime(
              @employee.probation_until,
              "%d-%m-%Y"
            )}). Cuti tahunan mulai setelah lulus probation, tetapi <strong>cuti khusus tetap bisa diajukan</strong>.
          </p>
        </div>

        <div :if={@balance} id="leave-balance" class="card bg-base-200 p-4 space-y-1">
          <h2 class="text-lg font-semibold">Saldo Cuti {@balance.year}</h2>
          <p>
            Sisa tahun berjalan: <strong>{@balance.entitlement_remaining} hari</strong>
            dari jatah {@balance.entitlement_days} hari
          </p>
          <p>
            Sisa bawaan tahun lalu: <strong>{@balance.carryover_remaining} hari</strong>
            <span :if={@balance.carryover_expires_on}>
              (dari {@balance.carryover_days} hari, hangus lewat {Calendar.strftime(
                @balance.carryover_expires_on,
                "%d-%m-%Y"
              )})
            </span>
          </p>
          <p>Total tersedia: <strong>{@balance.total_remaining} hari</strong></p>
          <p class="text-sm">
            Durasi dihitung hari kalender; aturan hari kerja masih TBD (OI-04).
            Cuti sakit, izin mendadak, dan cuti khusus tidak memotong saldo tahunan.
          </p>
        </div>

        <.form for={@form} id="leave-form" phx-change="validate" phx-submit="submit">
          <div class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Jenis</span>
              <select name="leave[leave_type]" class="select select-bordered" id="leave-type-select">
                <optgroup :if={!@special_only?} label="Cuti & izin biasa">
                  <option value="tahunan" selected={@form[:leave_type].value == "tahunan"}>
                    Cuti tahunan
                  </option>
                  <option value="sakit" selected={@form[:leave_type].value == "sakit"}>
                    Cuti sakit
                  </option>
                  <option value="izin_mendadak" selected={@form[:leave_type].value == "izin_mendadak"}>
                    Izin mendadak
                  </option>
                </optgroup>
                <optgroup label="Cuti khusus (tidak memotong saldo)">
                  <option
                    :for={config <- Enum.filter(@configs, & &1.active)}
                    value={config.leave_type}
                    selected={@form[:leave_type].value == config.leave_type}
                  >
                    {Request.leave_type_label(config.leave_type)} — maks {config.max_days} hari{if config.paid,
                      do: ", dibayar penuh"}
                  </option>
                </optgroup>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Tanggal mulai</span>
              <input
                type="date"
                name="leave[start_date]"
                value={@form[:start_date].value}
                class="input input-bordered"
                required
              />
            </label>
            <label class="form-control">
              <span class="label-text">Tanggal selesai</span>
              <input
                type="date"
                name="leave[end_date]"
                value={@form[:end_date].value}
                class="input input-bordered"
                required
              />
            </label>
          </div>

          <div :if={@selected_config} id="special-leave-info" class="alert alert-info mt-3">
            <p>
              <strong>{Request.leave_type_label(@selected_config.leave_type)}</strong>
              — maks {@selected_config.max_days} hari kalender{if @selected_config.paid,
                do: ", dibayar penuh"}, tidak memotong cuti tahunan. {if @selected_config.evidence_required,
                do: "Bukti wajib dilampirkan saat pengajuan.",
                else: "Bukti boleh menyusul sesudah pengajuan."}
              {if @selected_config.approval_flow == "atasan_saja",
                do:
                  "Cukup persetujuan atasan (HR melihat); boleh diajukan sesudah kejadian maks 7 hari.",
                else: "Persetujuan atasan lalu HR."}
            </p>
            <p class="text-sm">{Leave.legal_reference(@selected_config.leave_type)}</p>
          </div>

          <div
            :if={@form[:leave_type].value == "pendampingan_persalinan"}
            class="flex flex-wrap gap-3 items-end mt-3"
            id="agreement-fields"
          >
            <label class="form-control">
              <span class="label-text">Tambahan hari kesepakatan (0–3)</span>
              <input
                type="number"
                name="leave[agreed_extra_days]"
                value={@form[:agreed_extra_days].value}
                min="0"
                max="3"
                class="input input-bordered w-32"
              />
            </label>
            <label class="form-control grow">
              <span class="label-text">Catatan kesepakatan (wajib bila tambahan &gt; 0)</span>
              <input
                type="text"
                name="leave[agreement_note]"
                value={@form[:agreement_note].value}
                class="input input-bordered"
              />
            </label>
          </div>

          <label class="form-control mt-3">
            <span class="label-text">Alasan (hanya Anda dan HR yang melihat)</span>
            <input
              type="text"
              name="leave[reason]"
              value={@form[:reason].value}
              class="input input-bordered"
              required
            />
          </label>
          <label class="label mt-3" for={@uploads.doctor_note.ref}>
            Bukti / surat dokter (wajib untuk cuti sakit, melahirkan, keguguran; jenis khusus lain boleh menyusul — jpg/png/webp/PDF, maks 5 MB)
          </label>
          <.live_file_input upload={@uploads.doctor_note} class="file-input" />
          <p :for={entry <- @uploads.doctor_note.entries} class="text-sm">
            {entry.client_name}
            <span :for={err <- upload_errors(@uploads.doctor_note, entry)} class="text-error">
              {inspect(err)}
            </span>
          </p>
          <.button id="submit-leave" class="mt-3">Ajukan</.button>
        </.form>

        <section
          :if={@pending_evidence != []}
          id="pending-evidence-panel"
          class="rounded-box bg-base-200/60 p-4"
        >
          <h2 class="text-lg font-semibold">Bukti Menyusul</h2>
          <p class="text-sm">Unggah bukti untuk pengajuan yang buktinya belum lengkap.</p>
          <.form for={%{}} id="evidence-form" phx-submit="upload_evidence" class="mt-3 space-y-3">
            <label class="form-control">
              <span class="label-text">Pengajuan</span>
              <select name="evidence[request_id]" class="select select-bordered">
                <option :for={r <- @pending_evidence} value={r.id}>
                  {Request.leave_type_label(r.leave_type)} · {Calendar.strftime(
                    r.start_date,
                    "%d-%m-%Y"
                  )}
                </option>
              </select>
            </label>
            <.live_file_input upload={@uploads.evidence} class="file-input" />
            <p :for={entry <- @uploads.evidence.entries} class="text-sm">{entry.client_name}</p>
            <.button id="submit-evidence">Unggah bukti</.button>
          </.form>
        </section>

        <section :if={@extendable != []} id="extension-panel" class="rounded-box bg-base-200/60 p-4">
          <h2 class="text-lg font-semibold">Perpanjangan Melahirkan/Keguguran</h2>
          <p class="text-sm">
            Perpanjangan hanya dengan surat keterangan dokter dan persetujuan HR.
            Tahap upah perpanjangan melahirkan 100%/100%/75%/75% <strong>[konfirmasi HR/ahli]</strong>
            untuk dasar UU 4/2024 (UU KIA).
          </p>
          <.form for={%{}} id="extension-form" phx-submit="submit_extension" class="mt-3 space-y-3">
            <label class="form-control">
              <span class="label-text">Pengajuan asal</span>
              <select name="extension[parent_request_id]" class="select select-bordered">
                <option :for={r <- @extendable} value={r.id}>
                  {Request.leave_type_label(r.leave_type)} · {Calendar.strftime(
                    r.start_date,
                    "%d-%m-%Y"
                  )} – {Calendar.strftime(r.end_date, "%d-%m-%Y")}
                </option>
              </select>
            </label>
            <div class="flex flex-wrap gap-3">
              <label class="form-control">
                <span class="label-text">Tanggal mulai perpanjangan</span>
                <input type="date" name="extension[start_date]" class="input input-bordered" required />
              </label>
              <label class="form-control">
                <span class="label-text">Tanggal selesai</span>
                <input type="date" name="extension[end_date]" class="input input-bordered" required />
              </label>
            </div>
            <label class="form-control">
              <span class="label-text">Alasan</span>
              <input type="text" name="extension[reason]" class="input input-bordered" required />
            </label>
            <label class="label" for={@uploads.extension_evidence.ref}>
              Surat keterangan dokter (wajib)
            </label>
            <.live_file_input upload={@uploads.extension_evidence} class="file-input" />
            <p :for={entry <- @uploads.extension_evidence.entries} class="text-sm">
              {entry.client_name}
            </p>
            <.button id="submit-extension">Ajukan perpanjangan</.button>
          </.form>
        </section>

        <div>
          <h2 class="text-lg font-semibold">Pengajuan Saya</h2>
          <p :if={@requests == []} id="leave-empty" class="text-sm">
            Belum ada pengajuan cuti/izin.
          </p>
          <article
            :for={r <- @requests}
            id={"leave-request-#{r.id}"}
            class="card bg-base-200 p-4 space-y-1 mt-3"
          >
            <p class="font-semibold">
              {Request.leave_type_label(r.leave_type)} · {Calendar.strftime(r.start_date, "%d-%m-%Y")} – {Calendar.strftime(
                r.end_date,
                "%d-%m-%Y"
              )} ({r.days} hari)
            </p>
            <p>Alasan: {r.reason}</p>
            <p class="flex flex-wrap gap-1 text-sm">
              <span class="badge badge-outline whitespace-nowrap">
                {Request.status_label(r.status)}
              </span>
              <span :if={Request.without_supervisor?(r)} class="badge badge-outline whitespace-nowrap">
                Tanpa atasan
              </span>
              <span
                :if={Request.special?(r.leave_type)}
                class="badge badge-outline whitespace-nowrap"
              >
                {Request.evidence_status_label(r.evidence_status)}
              </span>
              <span :if={r.submitted_late} class="badge badge-outline whitespace-nowrap">
                Diajukan sesudah kejadian
              </span>
              <span :if={r.parent_request_id} class="badge badge-outline whitespace-nowrap">
                Perpanjangan dari #{r.parent_request_id}
              </span>
              <span :if={r.agreed_extra_days > 0} class="badge badge-outline whitespace-nowrap">
                +{r.agreed_extra_days} hari kesepakatan
              </span>
            </p>
            <p :if={get_in(r.pay_stage || %{}, ["stages"])} class="text-sm">
              Tahap upah: {Enum.map_join(r.pay_stage["stages"], "/", &"#{&1}%")}
              <span :if={r.parent_request_id}>[konfirmasi HR/ahli]</span>
            </p>
            <p :if={r.attachment_key} class="text-sm">
              <a href={~p"/cuti/surat-dokter/#{r.id}"} class="link" target="_blank">
                Lihat bukti
              </a>
            </p>
            <p :if={r.status == "ditolak"} class="text-sm">
              Alasan penolakan: {r.rejection_reason}
            </p>
            <p :if={r.status == "dibatalkan"} class="text-sm">
              Alasan pembatalan: {r.cancellation_reason}
            </p>
            <.form
              :if={
                Request.special?(r.leave_type) and r.status not in ["ditolak", "dibatalkan"] and
                  Date.compare(r.start_date, Attendance.jakarta_today()) == :gt
              }
              for={%{}}
              id={"cancel-leave-form-#{r.id}"}
              phx-submit="cancel"
              class="flex flex-wrap gap-2 items-end pt-2"
            >
              <input type="hidden" name="request_id" value={r.id} />
              <label class="form-control">
                <span class="label-text">Alasan pembatalan</span>
                <input type="text" name="cancellation_reason" class="input input-bordered" />
              </label>
              <.button id={"cancel-leave-#{r.id}"}>Batalkan</.button>
            </.form>
          </article>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
