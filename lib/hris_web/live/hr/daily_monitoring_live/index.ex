defmodule HrisWeb.Hr.DailyMonitoringLive.Index do
  @moduledoc """
  Panel pemantauan batas 21 hari karyawan Harian (FR-01e).

  Izin modul terkait ditegakkan server-side (Sprint 10). Dihitung langsung dari
  absensi: hari hadir = `attendance_date` berbeda per bulan kalender.
  Ambang: ≥17 hari mendekati batas, ≥21 melewati batas bulan ini,
  ≥21 bulan ini + bulan sebelumnya risiko konversi PKWTT
  (PP 35/2021 Pasal 10: ≥21 hari 3 bulan berturut-turut → PKWTT demi
  hukum), supaya HR memutuskan sebelum bulan ketiga.

  Batasan jujur: status karyawan tidak punya riwayat perubahan, jadi
  hitungan memakai status Harian saat ini.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Employees
  alias Hris.Overtime

  @impl true
  def mount(params, _session, socket) do
    reference_date = parse_month_param(params["bulan"]) || Attendance.jakarta_today()

    {:ok,
     socket
     |> assign(:page_title, "Pemantauan 21 Hari Harian")
     |> assign(:departments, Employees.list_departments())
     |> assign(:department_id, "")
     |> load(reference_date)}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    reference_date =
      parse_month_param(filter["bulan"]) || socket.assigns.reference_date

    {:noreply,
     socket
     |> assign(:department_id, filter["department_id"] || socket.assigns.department_id)
     |> load(reference_date)}
  end

  # Filter departemen (Sprint 11) diterapkan atas hasil
  # daily_monitoring/1 yang sama — pola yang sama dipakai context
  # Reports untuk laporan Harian 21, jadi layar dan file konsisten.
  defp load(socket, reference_date) do
    department_id = parse_department_id(socket.assigns.department_id)

    rows =
      reference_date
      |> Overtime.daily_monitoring()
      |> Enum.filter(fn row ->
        is_nil(department_id) or row.employee.department_id == department_id
      end)

    socket
    |> assign(:reference_date, reference_date)
    |> assign(:month_value, month_value(reference_date))
    |> assign(:rows, rows)
  end

  defp parse_department_id(value) do
    case Integer.parse(to_string(value || "")) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp parse_month_param(month) when is_binary(month) do
    case String.split(month, "-") do
      [year, month] ->
        with {year, ""} <- Integer.parse(year),
             {month, ""} <- Integer.parse(month),
             {:ok, date} <- Date.new(year, month, 1) do
          date
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_month_param(_other), do: nil

  defp month_value(date) do
    "#{date.year}-#{String.pad_leading(to_string(date.month), 2, "0")}"
  end

  defp month_label(date) do
    Calendar.strftime(date, "%m/%Y")
  end

  defp badge_class(:conversion_risk), do: "badge badge-error"
  defp badge_class(:over), do: "badge badge-warning"
  defp badge_class(:approaching), do: "badge badge-warning badge-outline"
  defp badge_class(:ok), do: "badge badge-outline"

  @impl true
  def render(assigns) do
    current_month = Date.beginning_of_month(assigns.reference_date)
    previous_month = current_month |> Date.add(-1) |> Date.beginning_of_month()
    two_months_ago = previous_month |> Date.add(-1) |> Date.beginning_of_month()

    assigns =
      assigns
      |> assign(:current_month_label, month_label(current_month))
      |> assign(:previous_month_label, month_label(previous_month))
      |> assign(:two_months_ago_label, month_label(two_months_ago))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/harian-21">
      <.header>
        Pemantauan 21 Hari Harian
        <:subtitle>
          FR-01e — hari hadir karyawan Harian per bulan dari absensi.
        </:subtitle>
      </.header>

      <div id="daily-monitoring-note" class="alert">
        <p>
          Perjanjian harian hanya untuk &lt;21 hari/bulan; ≥21 hari selama
          3 bulan berturut-turut membuat hubungan kerja demi hukum menjadi
          PKWTT (PP 35/2021 Pasal 10). Panel ini memperingatkan di ≥17 hari
          dan menandai risiko konversi bila ≥21 hari berjalan bulan ini dan
          bulan sebelumnya, supaya HR memutuskan sebelum bulan ketiga.
          Hitungan memakai status Harian saat ini (status tidak punya
          riwayat perubahan), jadi bulan lampau karyawan yang statusnya baru
          berubah bisa terbaca tidak persis.
        </p>
      </div>

      <.form for={%{}} id="daily-monitoring-filter" phx-change="filter" phx-submit="filter">
        <div class="flex flex-wrap gap-3 items-end">
          <label class="form-control">
            <span class="label-text">Bulan berjalan</span>
            <input
              type="month"
              name="filter[bulan]"
              value={@month_value}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Departemen</span>
            <select
              name="filter[department_id]"
              class="select select-bordered"
              id="daily-monitoring-department"
            >
              <option value="" selected={@department_id == ""}>Semua departemen</option>
              <option
                :for={department <- @departments}
                value={department.id}
                selected={@department_id == to_string(department.id)}
              >
                {department.name}
              </option>
            </select>
          </label>
        </div>
      </.form>

      <div class="mt-3">
        <.report_export_button
          :if={Hris.Authorization.can?(@current_scope.user, "reports.export")}
          id="unduh-laporan-harian21"
          report="harian21"
          params={%{"month" => @month_value, "department_id" => @department_id}}
        />
      </div>

      <.table id="daily-monitoring" rows={@rows}>
        <:col :let={row} label="Karyawan Harian">
          {row.employee.name} ({row.employee.employee_code})
        </:col>
        <:col :let={row} label="Departemen">
          {if row.employee.department, do: row.employee.department.name, else: "-"}
        </:col>
        <:col :let={row} label={"2 bulan lalu (#{@two_months_ago_label})"}>
          {row.two_months_ago_days} hari
        </:col>
        <:col :let={row} label={"Bulan lalu (#{@previous_month_label})"}>
          {row.previous_days} hari
        </:col>
        <:col :let={row} label={"Bulan ini (#{@current_month_label})"}>
          {row.current_days} hari
        </:col>
        <:col :let={row} label="Status">
          <span id={"monitoring-level-#{row.employee.id}"} class={badge_class(row.level)}>
            {Overtime.monitoring_level_label(row.level)}
          </span>
        </:col>
      </.table>
      <p :if={@rows == []} id="daily-monitoring-empty" class="text-sm">
        {if @department_id in [nil, ""],
          do: "Tidak ada karyawan Harian aktif.",
          else: "Tidak ada karyawan Harian aktif pada departemen ini."}
      </p>
    </Layouts.app>
    """
  end
end
