defmodule HrisWeb.CutiSayaLive do
  @moduledoc """
  Cuti Saya (FR-06): karyawan melihat saldo cuti tahunan (sisa tahun
  berjalan vs bawaan), mengajukan cuti/izin, dan melihat status
  pengajuannya sendiri. Cuti biasa approval atasan → HR; izin
  mendadak cukup atasan; cuti sakit wajib lampiran surat dokter.
  Selama probation pengajuan diblokir; hak cuti Harian masih TBD
  (OI-09) sehingga pengajuan Harian diblokir dengan pesan jelas.
  Durasi hari kalender (hari kerja OI-04 TBD).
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
     |> allow_upload(:doctor_note,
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
      "leave_type" => "tahunan",
      "start_date" => Date.to_iso8601(today),
      "end_date" => Date.to_iso8601(today),
      "reason" => ""
    }

    assign(socket, :form, to_form(Map.merge(defaults, params), as: :leave))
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
         {:ok, attachment, socket} <- consume_doctor_note(socket, params["leave_type"]) do
      attrs = %{
        leave_type: params["leave_type"],
        start_date: start_date,
        end_date: end_date,
        reason: params["reason"],
        attachment: attachment
      }

      case Leave.create_request(employee, attrs) do
        {:ok, request} ->
          message =
            cond do
              Request.without_supervisor?(request) ->
                "Pengajuan terkirim, menunggu persetujuan HR (tanpa atasan langsung)."

              request.leave_type == "izin_mendadak" ->
                "Izin mendadak terkirim, menunggu persetujuan atasan."

              true ->
                "Pengajuan terkirim, menunggu persetujuan atasan."
            end

          {:noreply,
           socket
           |> put_flash(:info, message)
           |> assign_form()
           |> load_leave()}

        {:error, reason} ->
          {:noreply,
           socket
           |> put_flash(:error, error_message(reason))
           |> assign_form(params)}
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

  defp consume_doctor_note(socket, leave_type) do
    entries = socket.assigns.uploads.doctor_note.entries

    cond do
      entries == [] ->
        # Sakit tanpa lampiran ditolak context dengan pesan jelas.
        {:ok, nil, socket}

      Enum.any?(entries, &(upload_errors(socket.assigns.uploads.doctor_note, &1) != [])) ->
        {:error, "Surat dokter tidak valid: gambar jpg/png/webp atau PDF, maks 5 MB.", socket}

      leave_type != "sakit" ->
        {:ok, nil, socket}

      true ->
        [attachment] =
          consume_uploaded_entries(socket, :doctor_note, fn %{path: path}, entry ->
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

  defp error_message(:daily_leave_tbd),
    do:
      "Hak cuti karyawan Harian belum diputuskan (TBD OI-09), jadi pengajuan belum bisa dibuat. Hubungi HR."

  defp error_message(:in_probation),
    do: "Selama masa probation belum dapat cuti. Jatah cuti mulai setelah lulus probation."

  defp error_message(:doctor_note_required),
    do: "Cuti sakit wajib melampirkan surat dokter."

  defp error_message(:doctor_note_invalid_type),
    do: "Surat dokter harus gambar jpg/png/webp atau PDF."

  defp error_message(:doctor_note_too_large), do: "Surat dokter maks 5 MB."

  defp error_message(:insufficient_balance),
    do: "Saldo cuti tahunan tidak cukup untuk pengajuan ini."

  defp error_message(:overlap),
    do: "Pengajuan tumpang tindih dengan pengajuan cuti/izin lain yang belum ditolak."

  defp error_message(:invalid_dates),
    do: "Tanggal selesai tidak boleh sebelum tanggal mulai."

  defp error_message({:attachment_storage_failed, _reason}),
    do: "Lampiran surat dokter gagal disimpan, coba lagi."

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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/cuti-saya">
      <.header>
        Cuti Saya
        <:subtitle>
          FR-06 — cuti tahunan 12 hari/tahun, carryover maks 12 hari hangus lewat 6 bulan.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi belum bisa mengajukan
          cuti. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-6">
        <div
          :if={@employee.status == "harian"}
          id="daily-leave-tbd-note"
          class="alert alert-warning"
        >
          <p>
            Hak cuti karyawan Harian belum diputuskan (TBD OI-09), jadi
            pengajuan cuti/izin belum bisa dibuat.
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
            )}), belum dapat cuti. Jatah cuti mulai setelah lulus probation.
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
            Durasi cuti dihitung hari kalender; aturan hari kerja masih TBD (OI-04).
            Cuti sakit dan izin mendadak tidak memotong saldo tahunan.
          </p>
        </div>

        <.form
          :if={@employee.status != "harian"}
          for={@form}
          id="leave-form"
          phx-change="validate"
          phx-submit="submit"
        >
          <div class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Jenis</span>
              <select name="leave[leave_type]" class="select select-bordered">
                <option value="tahunan" selected={@form[:leave_type].value == "tahunan"}>
                  Cuti tahunan
                </option>
                <option value="sakit" selected={@form[:leave_type].value == "sakit"}>
                  Cuti sakit
                </option>
                <option value="izin_mendadak" selected={@form[:leave_type].value == "izin_mendadak"}>
                  Izin mendadak
                </option>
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
          <label class="form-control mt-3">
            <span class="label-text">Alasan</span>
            <input
              type="text"
              name="leave[reason]"
              value={@form[:reason].value}
              class="input input-bordered"
              required
            />
          </label>
          <label class="label mt-3" for={@uploads.doctor_note.ref}>
            Surat dokter (wajib untuk cuti sakit; jpg/png/webp/PDF, maks 5 MB)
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

        <div>
          <h2 class="text-lg font-semibold">Pengajuan Saya</h2>
          <p :if={@requests == []} id="leave-empty" class="text-sm">
            Belum ada pengajuan cuti/izin.
          </p>
          <div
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
            <p class="text-sm">
              Status: {Request.status_label(r.status)}
              <span :if={Request.without_supervisor?(r)} class="badge badge-outline">
                Tanpa atasan
              </span>
            </p>
            <p :if={r.attachment_key} class="text-sm">
              <a href={~p"/cuti/surat-dokter/#{r.id}"} class="link" target="_blank">
                Lihat surat dokter
              </a>
            </p>
            <p :if={r.status == "ditolak"} class="text-sm">
              Alasan penolakan: {r.rejection_reason}
            </p>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
