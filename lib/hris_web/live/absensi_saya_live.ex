defmodule HrisWeb.AbsensiSayaLive do
  @moduledoc """
  Absensi Saya (FR-03 check-in GPS + selfie, FR-04 koreksi).

  Karyawan login hanya melihat dan mengubah absensinya sendiri,
  lewat kaitan `employees.user_id`. GPS diambil Geolocation API
  browser (hook colocated), selfie lewat upload kamera HP
  (`capture="user"`); keduanya divalidasi ulang di server oleh
  `Hris.Attendance`. Check-out cukup tap, tanpa selfie.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Attendance.{Correction, Gps}
  alias Hris.Scheduling
  alias Hris.Scheduling.Shift

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Absensi Saya")
     |> assign(:employee, employee)
     |> assign(:gps, nil)
     |> assign(:gps_error, nil)
     |> assign(:gps_configured?, Gps.configured?())
     |> assign(:storage_warning?, Hris.Attendance.Storage.production_warning?())
     |> allow_upload(:selfie,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: 1,
       max_file_size: Hris.Attendance.Storage.max_bytes()
     )
     |> assign_correction_form()
     |> load_attendance()}
  end

  defp assign_correction_form(socket, params \\ %{}) do
    defaults = %{
      "attendance_date" => Date.to_iso8601(Attendance.jakarta_today()),
      "check_in_time" => "",
      "check_out_time" => "",
      "reason" => ""
    }

    assign(socket, :correction_form, to_form(Map.merge(defaults, params), as: :correction))
  end

  defp load_attendance(socket) do
    case socket.assigns.employee do
      nil ->
        socket
        |> assign(:today, nil)
        |> assign(:history, [])
        |> assign(:corrections, [])

      employee ->
        socket
        |> assign(:today, Attendance.today_status(employee))
        |> assign(:history, Attendance.list_for_employee(employee.id))
        |> assign(:corrections, Attendance.list_corrections_for_employee(employee.id))
    end
  end

  @impl true
  def handle_event("gps", %{"lat" => lat, "lng" => lng} = params, socket) do
    gps = %{lat: lat * 1.0, lng: lng * 1.0, accuracy_m: params["accuracy_m"]}
    {:noreply, socket |> assign(:gps, gps) |> assign(:gps_error, nil)}
  end

  def handle_event("gps_error", %{"message" => message}, socket) do
    {:noreply, socket |> assign(:gps, nil) |> assign(:gps_error, message)}
  end

  def handle_event("validate_selfie", _params, socket), do: {:noreply, socket}

  def handle_event("check_in", _params, socket) do
    employee = socket.assigns.employee
    gps = socket.assigns.gps

    cond do
      is_nil(employee) ->
        {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}

      is_nil(gps) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Lokasi GPS belum terbaca. Izinkan akses lokasi lalu tekan Ambil Lokasi."
         )}

      true ->
        case consume_selfie(socket) do
          {:ok, selfie, socket} ->
            result =
              Attendance.check_in(employee, %{
                gps_lat: gps.lat,
                gps_lng: gps.lng,
                gps_accuracy_m: gps.accuracy_m,
                selfie: selfie
              })

            {:noreply, handle_check_in_result(socket, result)}

          {:error, message, socket} ->
            {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  def handle_event("check_out", _params, socket) do
    case Attendance.check_out(socket.assigns.employee) do
      {:ok, _attendance} ->
        {:noreply,
         socket
         |> put_flash(:info, "Check-out tercatat. Terima kasih!")
         |> load_attendance()}

      {:error, :not_checked_in} ->
        {:noreply, put_flash(socket, :error, "Belum check-in, jadi belum bisa check-out.")}

      {:error, :already_checked_out} ->
        {:noreply, put_flash(socket, :error, "Sudah check-out untuk shift ini.")}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Check-out gagal, coba lagi.")}
    end
  end

  def handle_event("submit_correction", %{"correction" => params}, socket) do
    employee = socket.assigns.employee

    with {:ok, date} <- parse_date(params["attendance_date"]),
         {:ok, check_in_at} <- parse_jakarta_datetime(date, params["check_in_time"]),
         {:ok, check_out_at} <-
           parse_optional_jakarta_datetime(date, params["check_out_time"], check_in_at) do
      attrs = %{
        attendance_date: date,
        requested_check_in_at: check_in_at,
        requested_check_out_at: check_out_at,
        reason: params["reason"]
      }

      case Attendance.submit_correction(employee, attrs) do
        {:ok, _correction} ->
          {:noreply,
           socket
           |> put_flash(:info, "Pengajuan koreksi terkirim, menunggu persetujuan HR.")
           |> assign_correction_form()
           |> load_attendance()}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> put_flash(:error, "Pengajuan koreksi ditolak: #{changeset_errors(changeset)}")
           |> assign_correction_form(params)}

        {:error, _other} ->
          {:noreply, put_flash(socket, :error, "Pengajuan koreksi gagal, coba lagi.")}
      end
    else
      {:error, message} ->
        {:noreply, socket |> put_flash(:error, message) |> assign_correction_form(params)}
    end
  end

  defp consume_selfie(socket) do
    entries = socket.assigns.uploads.selfie.entries

    cond do
      entries == [] ->
        {:error, "Selfie wajib untuk check-in. Ambil foto dulu.", socket}

      Enum.any?(entries, &(upload_errors(socket.assigns.uploads.selfie, &1) != [])) ->
        {:error, "Selfie tidak valid: gambar jpg/png/webp, maks 5 MB.", socket}

      true ->
        [selfie] =
          consume_uploaded_entries(socket, :selfie, fn %{path: path}, entry ->
            {:ok, %{binary: File.read!(path), content_type: entry.client_type}}
          end)

        {:ok, selfie, socket}
    end
  end

  defp handle_check_in_result(socket, {:ok, attendance}) do
    socket
    |> put_flash(
      :info,
      "Check-in tercatat pukul #{Attendance.format_jakarta_time(attendance.check_in_at)} WIB — #{Hris.Attendance.Attendance.status_label(attendance.status)}."
    )
    |> load_attendance()
  end

  defp handle_check_in_result(socket, {:error, reason}) do
    put_flash(socket, :error, check_in_error_message(reason))
  end

  defp check_in_error_message(:outside_factory_area),
    do: "Check-in ditolak: lokasi Anda di luar area pabrik."

  defp check_in_error_message(:already_checked_in),
    do: "Sudah check-in untuk shift ini."

  defp check_in_error_message(:no_shift_assignment),
    do: "Belum ada penugasan shift untuk hari ini. Hubungi HR."

  defp check_in_error_message(:shift_hours_tbd),
    do: "Jam shift Anda belum ditetapkan (TBD OI-02). Hubungi HR."

  defp check_in_error_message(:gps_required),
    do: "Lokasi GPS wajib untuk check-in."

  defp check_in_error_message(:selfie_required), do: "Selfie wajib untuk check-in."
  defp check_in_error_message(:selfie_invalid_type), do: "Selfie harus gambar jpg/png/webp."
  defp check_in_error_message(:selfie_too_large), do: "Selfie maks 5 MB."

  defp check_in_error_message({:selfie_storage_failed, _}),
    do: "Selfie gagal tersimpan, coba lagi. Bila berulang, hubungi HR."

  defp check_in_error_message(%Ecto.Changeset{} = changeset),
    do: "Check-in ditolak: #{changeset_errors(changeset)}"

  defp check_in_error_message(_other), do: "Check-in gagal, coba lagi."

  defp changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _opts} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp parse_date(value) do
    case Date.from_iso8601(value || "") do
      {:ok, date} -> {:ok, date}
      _ -> {:error, "Tanggal koreksi tidak valid."}
    end
  end

  # Input jam "HH:MM" waktu Jakarta pada tanggal koreksi. Jam dini
  # hari untuk shift malam tetap di tanggal yang dipilih karyawan;
  # HR memeriksa saat menyetujui.
  defp parse_jakarta_datetime(date, value) do
    case parse_time(value) do
      {:ok, time} ->
        {:ok, date |> NaiveDateTime.new!(time) |> Attendance.jakarta_to_utc()}

      :error ->
        {:error, "Jam check-in yang benar wajib diisi (format jam:menit)."}
    end
  end

  defp parse_optional_jakarta_datetime(_date, value, _check_in_at)
       when value in [nil, ""],
       do: {:ok, nil}

  defp parse_optional_jakarta_datetime(date, value, check_in_at) do
    case parse_time(value) do
      {:ok, time} ->
        # Check-out dini hari setelah tengah malam milik tanggal
        # atribusi yang sama: bila hasilnya sebelum check-in,
        # anggap hari berikutnya (shift malam).
        candidate = date |> NaiveDateTime.new!(time) |> Attendance.jakarta_to_utc()

        if DateTime.compare(candidate, check_in_at) == :lt do
          {:ok, DateTime.add(candidate, 24 * 60 * 60, :second)}
        else
          {:ok, candidate}
        end

      :error ->
        {:error, "Jam check-out tidak valid (format jam:menit)."}
    end
  end

  defp parse_time(value) when is_binary(value) do
    case String.split(value, ":") do
      [h, m] ->
        with {hour, ""} <- Integer.parse(h),
             {minute, ""} <- Integer.parse(m),
             {:ok, time} <- Time.new(hour, minute, 0) do
          {:ok, time}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp parse_time(_), do: :error

  defp state_label(:belum_check_in), do: "Belum Check-in"
  defp state_label(:sudah_check_in), do: "Sudah Check-in"
  defp state_label(:sudah_check_out), do: "Sudah Check-out"
  defp state_label(:tanpa_shift), do: "Belum Ada Shift"
  defp state_label(:jam_shift_tbd), do: "Jam Shift TBD"
  defp state_label(_), do: "-"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/absensi-saya">
      <.header>
        Absensi Saya
        <:subtitle>FR-03/FR-04 — check-in GPS + selfie, koreksi absensi.</:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi absensi belum bisa
          ditampilkan. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-6">
        <p id="employee-name" class="font-semibold">
          {@employee.name} ({@employee.employee_code})
        </p>

        <div id="today-status" class="card bg-base-200 p-4 space-y-2">
          <p class="text-lg font-semibold">
            Status hari ini: <span id="today-state">{state_label(@today.state)}</span>
          </p>
          <p :if={@today.shift}>
            Shift: {@today.shift.name} ({Shift.hours_label(@today.shift)}), tanggal {Calendar.strftime(
              @today.attendance_date,
              "%d/%m/%Y"
            )}
          </p>
          <p :if={@today.state == :tanpa_shift} id="no-shift-note">
            Belum ada penugasan shift hari ini. Bila Anda karyawan non-shift, jam
            non-shift masih TBD (OI-02). Hubungi HR bila ini keliru.
          </p>
          <p :if={@today.state == :jam_shift_tbd} id="shift-tbd-note">
            Jam shift Anda belum ditetapkan (TBD OI-02), check-in belum bisa dilakukan.
          </p>
          <div :if={@today.attendance} id="today-attendance" class="space-y-1">
            <p>
              Check-in: {Attendance.format_jakarta_time(@today.attendance.check_in_at)} WIB —
              <span class="badge">{Hris.Attendance.Attendance.status_label(@today.attendance.status)}</span>
              <span :if={@today.attendance.corrected_at} class="badge badge-outline">
                Dikoreksi HR
              </span>
            </p>
            <p :if={@today.attendance.check_out_at}>
              Check-out: {Attendance.format_jakarta_time(@today.attendance.check_out_at)} WIB
            </p>
            <p>{Hris.Attendance.Attendance.gps_status_label(@today.attendance.gps_status)}</p>
            <p :if={@today.attendance.selfie_key}>
              <.link
                href={~p"/absensi/selfie/#{@today.attendance.id}"}
                target="_blank"
                class="link"
              >
                Lihat selfie check-in
              </.link>
            </p>
          </div>
          <p :if={@storage_warning?} id="storage-not-configured-note" class="text-sm">
            Catatan: penyimpanan selfie belum dikonfigurasi permanen;
            file check-in bisa hilang saat sistem diperbarui.
          </p>
          <p :if={!@gps_configured?} id="gps-not-configured-note" class="text-sm">
            Catatan: validasi area GPS belum dikonfigurasi (koordinat pabrik TBD,
            OI-11); lokasi tetap dicatat.
          </p>
        </div>

        <.form
          :if={@today.state == :belum_check_in}
          for={%{}}
          id="check-in-form"
          phx-change="validate_selfie"
          phx-submit="check_in"
        >
          <div id="gps-hook" phx-hook=".Geolocation" phx-update="ignore"></div>
          <script :type={Phoenix.LiveView.ColocatedHook} name=".Geolocation">
            export default {
              mounted() {
                this.requestLocation()
                const btn = document.getElementById("gps-button")
                if (btn) btn.addEventListener("click", () => this.requestLocation())
              },
              requestLocation() {
                if (!navigator.geolocation) {
                  this.pushEvent("gps_error", {message: "Browser tidak mendukung GPS."})
                  return
                }
                navigator.geolocation.getCurrentPosition(
                  (pos) => this.pushEvent("gps", {
                    lat: pos.coords.latitude,
                    lng: pos.coords.longitude,
                    accuracy_m: pos.coords.accuracy
                  }),
                  () => this.pushEvent("gps_error", {message: "Izin lokasi ditolak atau GPS tidak tersedia."}),
                  {enableHighAccuracy: true, timeout: 15000}
                )
              }
            }
          </script>

          <div class="space-y-3">
            <p :if={@gps} id="gps-read" class="text-sm">
              Lokasi terbaca: {Float.round(@gps.lat, 6)}, {Float.round(@gps.lng, 6)}
            </p>
            <p :if={@gps_error} id="gps-error" class="text-sm text-error">{@gps_error}</p>
            <button type="button" id="gps-button" class="btn btn-outline">
              Ambil Lokasi
            </button>
            <div>
              <label class="label" for={@uploads.selfie.ref}>Selfie check-in (wajib)</label>
              <.live_file_input upload={@uploads.selfie} capture="user" class="file-input" />
              <p :for={entry <- @uploads.selfie.entries} class="text-sm">
                {entry.client_name}
                <span :for={err <- upload_errors(@uploads.selfie, entry)} class="text-error">
                  {inspect(err)}
                </span>
              </p>
            </div>
            <.button id="check-in-button" phx-disable-with="Memproses...">
              Check-in Sekarang
            </.button>
          </div>
        </.form>

        <div :if={@today.state == :sudah_check_in}>
          <.button id="check-out-button" phx-click="check_out" phx-disable-with="Memproses...">
            Check-out Sekarang
          </.button>
          <p class="text-sm mt-2">
            Check-out cukup tap, tanpa selfie. Lewat jam shift tidak otomatis jadi
            lembur — lembur lewat pengajuan.
          </p>
        </div>

        <div>
          <h2 class="text-lg font-semibold">Riwayat Absensi Saya</h2>
          <.table id="my-attendance-history" rows={@history}>
            <:col :let={a} label="Tanggal">{Calendar.strftime(a.attendance_date, "%d/%m/%Y")}</:col>
            <:col :let={a} label="Shift">{if a.shift, do: a.shift.name, else: "-"}</:col>
            <:col :let={a} label="Check-in">{Attendance.format_jakarta_time(a.check_in_at)}</:col>
            <:col :let={a} label="Check-out">{Attendance.format_jakarta_time(a.check_out_at)}</:col>
            <:col :let={a} label="Status">{Hris.Attendance.Attendance.status_label(a.status)}</:col>
            <:col :let={a} label="GPS">
              {Hris.Attendance.Attendance.gps_status_label(a.gps_status)}
            </:col>
          </.table>
          <p :if={@history == []} id="history-empty" class="text-sm">Belum ada riwayat absensi.</p>
        </div>

        <div>
          <h2 class="text-lg font-semibold">Ajukan Koreksi Absensi</h2>
          <p class="text-sm">
            Lupa check-in tidak otomatis alpha. Ajukan tanggal, jam yang benar
            (waktu Jakarta), dan alasan — HR yang menyetujui/menolak.
          </p>
          <.form for={@correction_form} id="correction-form" phx-submit="submit_correction">
            <.input field={@correction_form[:attendance_date]} type="date" label="Tanggal" />
            <.input
              field={@correction_form[:check_in_time]}
              type="time"
              label="Jam check-in yang benar"
            />
            <.input
              field={@correction_form[:check_out_time]}
              type="time"
              label="Jam check-out yang benar (opsional)"
            />
            <.input field={@correction_form[:reason]} type="text" label="Alasan" />
            <.button id="correction-submit" phx-disable-with="Mengirim...">
              Kirim Pengajuan Koreksi
            </.button>
          </.form>

          <.table :if={@corrections != []} id="my-corrections" rows={@corrections}>
            <:col :let={c} label="Tanggal">{Calendar.strftime(c.attendance_date, "%d/%m/%Y")}</:col>
            <:col :let={c} label="Jam diminta">
              {Attendance.format_jakarta_time(c.requested_check_in_at)}–{Attendance.format_jakarta_time(
                c.requested_check_out_at
              )}
            </:col>
            <:col :let={c} label="Alasan">{c.reason}</:col>
            <:col :let={c} label="Status">{Correction.status_label(c.status)}</:col>
            <:col :let={c} label="Catatan HR">{c.review_note || "-"}</:col>
          </.table>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
