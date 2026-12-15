defmodule HrisWeb.LemburSayaLive do
  @moduledoc """
  Lembur Saya (FR-05): karyawan mengajukan lembur sebelum dilaksanakan
  dan melihat status pengajuannya sendiri. Approval dua tahap atasan
  langsung → HR; tanpa atasan langsung masuk antrean HR dengan
  penanda. Angka tarif/batas akumulasi masih TBD (OI-05/OI-06/OI-09)
  — halaman ini menampilkan jam + mode tarif, bukan rupiah.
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
     |> assign(:page_title, "Lembur Saya")
     |> assign(:employee, employee)
     |> assign(:cap_configured?, Overtime.cap_configured?())
     |> assign(:cap_warning, nil)
     |> assign_form()
     |> load_requests()}
  end

  defp assign_form(socket, params \\ %{}) do
    today = Attendance.jakarta_today()

    defaults = %{
      "start_date" => Date.to_iso8601(today),
      "start_time" => "",
      "end_date" => Date.to_iso8601(today),
      "end_time" => "",
      "reason" => "",
      "rate_mode" => default_rate_mode(socket.assigns.employee),
      "day_type" => "biasa"
    }

    assign(socket, :form, to_form(Map.merge(defaults, params), as: :overtime))
  end

  defp default_rate_mode(%{status: "harian"}), do: "flat"
  defp default_rate_mode(_employee), do: "per_jam"

  defp load_requests(socket) do
    case socket.assigns.employee do
      nil -> assign(socket, :requests, [])
      employee -> assign(socket, :requests, Overtime.list_for_employee(employee.id))
    end
  end

  @impl true
  def handle_event("validate", %{"overtime" => params}, socket) do
    {:noreply,
     socket
     |> assign_form(params)
     |> assign(:cap_warning, cap_warning(socket.assigns.employee, params))}
  end

  def handle_event("submit", %{"overtime" => params}, socket) do
    employee = socket.assigns.employee

    with {:ok, planned_start_at} <- parse_jakarta(params["start_date"], params["start_time"]),
         {:ok, planned_end_at} <- parse_jakarta(params["end_date"], params["end_time"]) do
      attrs = %{
        planned_start_at: planned_start_at,
        planned_end_at: planned_end_at,
        reason: params["reason"],
        rate_mode: params["rate_mode"],
        day_type: params["day_type"]
      }

      case Overtime.create_request(employee, attrs) do
        {:ok, request} ->
          message =
            if Request.without_supervisor?(request) do
              "Pengajuan lembur terkirim, menunggu persetujuan HR (tanpa atasan langsung)."
            else
              "Pengajuan lembur terkirim, menunggu persetujuan atasan."
            end

          {:noreply,
           socket
           |> put_flash(:info, message)
           |> assign(:cap_warning, nil)
           |> assign_form()
           |> load_requests()}

        {:error, :overlap} ->
          {:noreply,
           socket
           |> put_flash(
             :error,
             "Pengajuan lembur tumpang tindih dengan pengajuan lain yang belum ditolak."
           )
           |> assign_form(params)}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> put_flash(:error, "Pengajuan lembur ditolak: #{changeset_errors(changeset)}")
           |> assign_form(params)}
      end
    else
      :error ->
        {:noreply,
         socket
         |> put_flash(:error, "Tanggal dan jam rencana lembur wajib diisi dengan benar.")
         |> assign_form(params)}
    end
  end

  defp cap_warning(nil, _params), do: nil

  defp cap_warning(employee, params) do
    with {:ok, planned_start_at} <- parse_jakarta(params["start_date"], params["start_time"]),
         {:ok, planned_end_at} <- parse_jakarta(params["end_date"], params["end_time"]),
         minutes when minutes > 0 <-
           div(DateTime.diff(planned_end_at, planned_start_at, :second), 60),
         {:over_cap, info} <- Overtime.cap_status(employee.id, planned_start_at, minutes) do
      info
    else
      _ -> nil
    end
  end

  defp parse_jakarta(date_string, time_string) do
    with {:ok, date} <- Date.from_iso8601(date_string || ""),
         {:ok, time} <- parse_time(time_string) do
      {:ok, date |> NaiveDateTime.new!(time) |> Attendance.jakarta_to_utc()}
    else
      _ -> :error
    end
  end

  defp parse_time(time_string) when is_binary(time_string) do
    case String.split(time_string, ":") do
      [hour, minute] ->
        Time.new(String.to_integer(hour), String.to_integer(minute), 0)

      [hour, minute, second] ->
        Time.new(String.to_integer(hour), String.to_integer(minute), String.to_integer(second))

      _ ->
        :error
    end
  rescue
    ArgumentError -> :error
  end

  defp parse_time(_other), do: :error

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
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/lembur-saya">
      <.header>
        Lembur Saya
        <:subtitle>
          FR-05 — ajukan lembur sebelum dilaksanakan; persetujuan atasan langsung, lalu HR.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi belum bisa mengajukan
          lembur. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-6">
        <p :if={!@cap_configured?} id="cap-not-configured-note" class="text-sm">
          Batas akumulasi lembur per bulan belum dikonfigurasi (angkanya TBD,
          OI-05), jadi belum ada batas yang ditegakkan. Tarif lembur juga
          belum diputuskan (OI-06/OI-09) — yang dicatat jam dan mode tarifnya.
        </p>

        <div :if={@cap_warning} id="cap-warning" class="alert alert-warning">
          <p>
            Peringatan batas akumulasi: total lembur bulan itu
            ({Overtime.format_minutes(@cap_warning.current_minutes)} disetujui + menunggu)
            ditambah rencana ini ({Overtime.format_minutes(@cap_warning.requested_minutes)})
            melewati batas {Overtime.format_minutes(@cap_warning.cap_minutes)} per bulan.
            Pengajuan tetap bisa dikirim, tetapi HR tidak bisa menyetujuinya
            selama melewati batas.
          </p>
        </div>

        <.form for={@form} id="overtime-form" phx-change="validate" phx-submit="submit">
          <div class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Tanggal mulai</span>
              <input
                type="date"
                name="overtime[start_date]"
                value={@form[:start_date].value}
                class="input input-bordered"
                required
              />
            </label>
            <label class="form-control">
              <span class="label-text">Jam mulai (WIB)</span>
              <input
                type="time"
                name="overtime[start_time]"
                value={@form[:start_time].value}
                class="input input-bordered"
                required
              />
            </label>
            <label class="form-control">
              <span class="label-text">Tanggal selesai</span>
              <input
                type="date"
                name="overtime[end_date]"
                value={@form[:end_date].value}
                class="input input-bordered"
                required
              />
            </label>
            <label class="form-control">
              <span class="label-text">Jam selesai (WIB)</span>
              <input
                type="time"
                name="overtime[end_time]"
                value={@form[:end_time].value}
                class="input input-bordered"
                required
              />
            </label>
            <label class="form-control">
              <span class="label-text">Mode tarif</span>
              <select
                name="overtime[rate_mode]"
                class="select select-bordered"
                disabled={@employee.status == "harian"}
              >
                <option value="per_jam" selected={@form[:rate_mode].value == "per_jam"}>
                  Per jam
                </option>
                <option value="flat" selected={@form[:rate_mode].value == "flat"}>Flat</option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Jenis hari</span>
              <select name="overtime[day_type]" class="select select-bordered">
                <option value="biasa" selected={@form[:day_type].value == "biasa"}>
                  Hari biasa
                </option>
                <option value="libur" selected={@form[:day_type].value == "libur"}>
                  Hari libur/Minggu
                </option>
              </select>
            </label>
          </div>
          <p :if={@employee.status == "harian"} id="harian-flat-note" class="text-sm mt-2">
            Karyawan Harian: mode tarif flat per jam (angkanya TBD, OI-09).
          </p>
          <input
            :if={@employee.status == "harian"}
            type="hidden"
            name="overtime[rate_mode]"
            value="flat"
          />
          <label class="form-control mt-3">
            <span class="label-text">Alasan lembur</span>
            <input
              type="text"
              name="overtime[reason]"
              value={@form[:reason].value}
              class="input input-bordered"
              required
            />
          </label>
          <.button id="submit-overtime" class="mt-3">Ajukan Lembur</.button>
        </.form>

        <div>
          <h2 class="text-lg font-semibold">Pengajuan Saya</h2>
          <p :if={@requests == []} id="overtime-empty" class="text-sm">
            Belum ada pengajuan lembur.
          </p>
          <div
            :for={r <- @requests}
            id={"overtime-request-#{r.id}"}
            class="card bg-base-200 p-4 space-y-1 mt-3"
          >
            <p class="font-semibold">
              {Attendance.format_jakarta_datetime(r.planned_start_at)} – {Attendance.format_jakarta_datetime(
                r.planned_end_at
              )} WIB
              ({Overtime.format_minutes(Request.planned_minutes(r))})
            </p>
            <p>Alasan: {r.reason}</p>
            <p class="text-sm">
              {Request.rate_mode_label(r.rate_mode)} · {Request.day_type_label(r.day_type)} ·
              Status: {Request.status_label(r.status)}
              <span :if={Request.without_supervisor?(r)} class="badge badge-outline">
                Tanpa atasan
              </span>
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
