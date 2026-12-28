defmodule Hris.Overtime do
  @moduledoc """
  Context lembur (FR-05) dan pemantauan batas 21 hari Harian (FR-01e).

  Aturan yang sudah diputuskan (BRD/SRS v0.3): lembur hanya dari
  pengajuan sebelum dilaksanakan, approval dua tahap berurutan atasan
  langsung → HR, penolakan di tahap mana pun mengakhiri pengajuan
  dengan alasan, check-out lewat jam shift tidak membuat lembur,
  hanya lembur `disetujui` yang terhitung. Tarif per jam dan flat
  sama-sama didukung; Harian flat per jam dengan angka berbeda; tarif
  libur/Minggu lebih tinggi; maks akumulasi per bulan.

  Keputusan desain Sprint 4 (spesifikasi disetujui 15 Des 2026):

  - Status `menunggu_atasan → menunggu_hr → disetujui | ditolak`
    (meluruskan inkonsistensi SRS §4.2).
  - Karyawan tanpa atasan langsung langsung masuk `menunggu_hr`
    dengan penanda tanpa atasan, tidak terblokir.
  - Tidak bisa menyetujui/menolak pengajuan sendiri di tahap mana
    pun, ditegakkan di context ini.
  - Angka tarif/kelipatan/batas akumulasi masih TBD
    (OI-05/OI-06/OI-09): konfigurasi kosong tidak menegakkan apa-apa
    dan tampil "belum dikonfigurasi". Sprint ini menyimpan jam +
    mode tarif; rupiah dihitung Sprint 7. Batas akumulasi dari env
    `OVERTIME_MONTHLY_CAP_MINUTES`: terisi → peringatan saat
    pengajuan yang melewati batas, penolakan keras saat approval HR.
  - Panel 21 hari dihitung langsung dari `attendances` (hari hadir =
    `attendance_date` berbeda per bulan kalender, status Harian saat
    ini — status tidak punya riwayat perubahan). Ambang: ≥17 hari
    mendekati batas, ≥21 melewati batas bulan ini, ≥21 bulan ini +
    bulan sebelumnya risiko konversi PKWTT (PP 35/2021 Pasal 10).
  """

  import Ecto.Query, warn: false

  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Overtime.Request
  alias Hris.Repo

  @pending_statuses ~w(menunggu_atasan menunggu_hr)
  @counted_statuses ~w(menunggu_atasan menunggu_hr disetujui)

  ## Konfigurasi TBD (OI-05/OI-06/OI-09)

  @doc """
  Batas akumulasi lembur per bulan dalam menit, atau nil bila belum
  dikonfigurasi (OI-05 TBD). Sprint 22 §4.1: versi tarif database
  berlaku hari pengajuan menang; env menjadi fallback.
  """
  def monthly_cap_minutes do
    Hris.Payroll.resolved_overtime_rates(Attendance.jakarta_today()).monthly_cap_minutes
  end

  def cap_configured?, do: is_integer(monthly_cap_minutes())

  @doc """
  Status batas akumulasi untuk rencana lembur `minutes` menit mulai
  `planned_start_at` (UTC; bulan dihitung waktu Jakarta).

  Mengembalikan `:not_configured` (konfigurasi kosong, tidak ada yang
  ditegakkan), `:ok`, atau `{:over_cap, info}` bila total bulan itu
  (disetujui + menunggu) ditambah rencana ini melewati batas.
  """
  def cap_status(employee_id, %DateTime{} = planned_start_at, minutes, exclude_id \\ nil) do
    case monthly_cap_minutes() do
      nil ->
        :not_configured

      cap ->
        current =
          monthly_minutes(employee_id, planned_start_at, @counted_statuses, exclude_id)

        if current + minutes > cap do
          {:over_cap, %{cap_minutes: cap, current_minutes: current, requested_minutes: minutes}}
        else
          :ok
        end
    end
  end

  @doc "Total menit lembur karyawan pada bulan Jakarta dari `reference` (UTC) untuk status tertentu."
  def monthly_minutes(employee_id, %DateTime{} = reference, statuses, exclude_id \\ nil) do
    {month_start_utc, next_month_start_utc} = jakarta_month_bounds_utc(reference)

    query =
      from r in Request,
        where:
          r.employee_id == ^employee_id and r.status in ^statuses and
            r.planned_start_at >= ^month_start_utc and
            r.planned_start_at < ^next_month_start_utc,
        select: {r.planned_start_at, r.planned_end_at}

    query = if exclude_id, do: where(query, [r], r.id != ^exclude_id), else: query

    query
    |> Repo.all()
    |> Enum.reduce(0, fn {start_at, end_at}, acc ->
      acc + div(DateTime.diff(end_at, start_at, :second), 60)
    end)
  end

  @doc "Total menit lembur DISETUJUI karyawan pada bulan Jakarta dari `reference` (UTC)."
  def approved_monthly_minutes(employee_id, %DateTime{} = reference, exclude_id \\ nil) do
    monthly_minutes(employee_id, reference, ["disetujui"], exclude_id)
  end

  @doc """
  Total menit disetujui per karyawan untuk bulan `month` ("YYYY-MM",
  waktu Jakarta). Mengembalikan `[%{employee, minutes}]` terurut nama.
  Opsi `:department_id` (Sprint 11 export) membatasi departemen.
  """
  def approved_totals_by_employee(month, opts \\ []) do
    case month_bounds_utc(month) do
      nil ->
        []

      {month_start_utc, next_month_start_utc} ->
        from(r in Request,
          join: e in Employee,
          on: e.id == r.employee_id,
          where:
            r.status == "disetujui" and r.planned_start_at >= ^month_start_utc and
              r.planned_start_at < ^next_month_start_utc,
          order_by: [asc: e.name],
          select: {e, r.planned_start_at, r.planned_end_at}
        )
        |> filter_totals_department(Keyword.get(opts, :department_id))
        |> Repo.all()
        |> Enum.group_by(fn {employee, _s, _e} -> employee end)
        |> Enum.map(fn {employee, rows} ->
          minutes =
            Enum.reduce(rows, 0, fn {_e, start_at, end_at}, acc ->
              acc + div(DateTime.diff(end_at, start_at, :second), 60)
            end)

          %{employee: employee, minutes: minutes}
        end)
        |> Enum.sort_by(& &1.employee.name)
        |> Enum.map(fn row ->
          %{row | employee: Repo.preload(row.employee, :department)}
        end)
    end
  end

  defp filter_totals_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [_r, e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_totals_department(query, _department_id), do: query

  # Batas bulan kalender Jakarta yang memuat `reference` (UTC),
  # dikembalikan sebagai {awal_bulan_utc, awal_bulan_berikutnya_utc}.
  defp jakarta_month_bounds_utc(%DateTime{} = reference) do
    jakarta_date = reference |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
    month_bounds_utc({jakarta_date.year, jakarta_date.month})
  end

  defp month_bounds_utc(month) when is_binary(month) do
    case String.split(month, "-") do
      [year, month] ->
        with {year, ""} <- Integer.parse(year),
             {month, ""} <- Integer.parse(month),
             true <- month in 1..12 do
          month_bounds_utc({year, month})
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp month_bounds_utc({year, month}) do
    start_date = Date.new!(year, month, 1)
    next_date = start_date |> Date.add(32) |> Date.beginning_of_month()

    {
      Attendance.jakarta_to_utc(NaiveDateTime.new!(start_date, ~T[00:00:00])),
      Attendance.jakarta_to_utc(NaiveDateTime.new!(next_date, ~T[00:00:00]))
    }
  end

  defp month_bounds_utc(_other), do: nil

  @doc "Format durasi menit untuk UI, mis. \"2 jam 30 menit\"."
  def format_minutes(minutes) when is_integer(minutes) and minutes >= 0 do
    hours = div(minutes, 60)
    rest = rem(minutes, 60)

    cond do
      hours > 0 and rest > 0 -> "#{hours} jam #{rest} menit"
      hours > 0 -> "#{hours} jam"
      true -> "#{rest} menit"
    end
  end

  ## Pengajuan

  @doc """
  Buat pengajuan lembur untuk `employee`.

  `attrs`: `:planned_start_at` dan `:planned_end_at` (DateTime UTC),
  `:reason`, `:rate_mode` (`per_jam`/`flat`; Harian dipaksa `flat`),
  `:day_type` (`biasa`/`libur`).

  Atasan di-snapshot dari `employee.supervisor_id`; tanpa atasan,
  pengajuan langsung `menunggu_hr`. Waktu tumpang tindih dengan
  pengajuan lain yang belum ditolak ditolak (`{:error, :overlap}`,
  ditegakkan juga exclusion constraint database).
  """
  def create_request(%Employee{} = employee, attrs) do
    rate_mode = if employee.status == "harian", do: "flat", else: Map.get(attrs, :rate_mode)
    status = if employee.supervisor_id, do: "menunggu_atasan", else: "menunggu_hr"

    attrs =
      attrs
      |> Map.put(:employee_id, employee.id)
      |> Map.put(:supervisor_id, employee.supervisor_id)
      |> Map.put(:rate_mode, rate_mode)
      |> Map.put(:status, status)

    changeset = Request.changeset(%Request{}, attrs)

    cond do
      not changeset.valid? ->
        {:error, changeset}

      overlaps_existing?(employee.id, attrs.planned_start_at, attrs.planned_end_at) ->
        {:error, :overlap}

      true ->
        # Sprint 12 FR-10 (L1/L2): pengajuan + notifikasi antrean
        # satu transaksi; broadcast sesudah commit.
        Notifications.transact(fn ->
          case Repo.insert(changeset) do
            {:ok, request} ->
              _ = Events.overtime_created(request)
              {:ok, preload_request(request)}

            {:error, changeset} ->
              {:error, changeset}
          end
        end)
    end
  end

  def change_request(%Request{} = request, attrs \\ %{}) do
    Request.changeset(request, attrs)
  end

  defp overlaps_existing?(employee_id, start_at, end_at) do
    Repo.exists?(
      from r in Request,
        where:
          r.employee_id == ^employee_id and r.status != "ditolak" and
            r.planned_start_at < ^end_at and r.planned_end_at > ^start_at
    )
  end

  def get_request!(id) do
    Request |> Repo.get!(id) |> preload_request()
  end

  defp preload_request(request) do
    Repo.preload(request, [
      :supervisor,
      :supervisor_decided_by,
      :hr_decided_by,
      employee: [:department, :position]
    ])
  end

  defp base_query do
    from r in Request,
      join: e in Employee,
      on: e.id == r.employee_id,
      preload: [
        :supervisor,
        :supervisor_decided_by,
        :hr_decided_by,
        employee: [:department, :position]
      ]
  end

  @doc "Pengajuan milik seorang karyawan, terbaru dulu (hanya miliknya)."
  def list_for_employee(employee_id) do
    base_query()
    |> where([r], r.employee_id == ^employee_id)
    |> order_by([r], desc: r.planned_start_at, desc: r.id)
    |> Repo.all()
  end

  @doc "Antrean tahap 1: pengajuan bawahan langsung `supervisor_employee_id` yang menunggu atasan."
  def list_supervisor_queue(supervisor_employee_id) do
    base_query()
    |> where([r], r.supervisor_id == ^supervisor_employee_id and r.status == "menunggu_atasan")
    |> order_by([r], asc: r.planned_start_at, asc: r.id)
    |> Repo.all()
  end

  @doc "Antrean tahap 2 HR: pengajuan menunggu HR (termasuk tanpa atasan), terlama dulu."
  def list_hr_queue do
    base_query()
    |> where([r], r.status == "menunggu_hr")
    |> order_by([r], asc: r.planned_start_at, asc: r.id)
    |> Repo.all()
  end

  @doc """
  Riwayat semua pengajuan untuk HR dengan filter opsional:
  `:status`, `:month` ("YYYY-MM" waktu Jakarta), `:department_id`.
  """
  def list_requests(opts \\ []) do
    base_query()
    |> filter_status(Keyword.get(opts, :status))
    |> filter_month(Keyword.get(opts, :month))
    |> filter_department(Keyword.get(opts, :department_id))
    |> order_by([r], desc: r.planned_start_at, desc: r.id)
    |> Repo.all()
  end

  defp filter_status(query, status) when status in @counted_statuses or status == "ditolak" do
    where(query, [r], r.status == ^status)
  end

  defp filter_status(query, _status), do: query

  defp filter_month(query, month) do
    case month_bounds_utc(month) do
      {start_utc, next_utc} ->
        where(query, [r], r.planned_start_at >= ^start_utc and r.planned_start_at < ^next_utc)

      nil ->
        query
    end
  end

  defp filter_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [_r, e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_department(query, _department_id), do: query

  ## Approval tahap 1 (atasan langsung)

  @doc """
  Atasan menyetujui pengajuan tahap 1 → `menunggu_hr`.

  Hanya atasan snapshot pengajuan (`supervisor_employee`) yang akunnya
  `user`; menyetujui pengajuan sendiri ditolak.
  """
  def approve_supervisor(%Request{} = request, %Employee{} = supervisor_employee, user) do
    with :ok <- ensure_stage(request, "menunggu_atasan"),
         :ok <- ensure_supervisor_actor(request, supervisor_employee, user) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               request
               |> Request.changeset(%{
                 status: "menunggu_hr",
                 supervisor_decided_by_id: user.id,
                 supervisor_decided_at: Attendance.utc_now()
               })
               |> Repo.update() do
          _ = Events.overtime_supervisor_approved(updated, user.id)
          {:ok, preload_request(updated)}
        end
      end)
    end
  end

  @doc "Atasan menolak pengajuan tahap 1 dengan alasan wajib → `ditolak` (tidak sampai ke HR)."
  def reject_supervisor(%Request{} = request, %Employee{} = supervisor_employee, user, reason) do
    with :ok <- ensure_stage(request, "menunggu_atasan"),
         :ok <- ensure_supervisor_actor(request, supervisor_employee, user),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               request
               |> Request.changeset(%{
                 status: "ditolak",
                 supervisor_decided_by_id: user.id,
                 supervisor_decided_at: Attendance.utc_now(),
                 rejection_reason: String.trim(reason)
               })
               |> Repo.update() do
          _ = Events.overtime_supervisor_rejected(updated, user.id)
          {:ok, preload_request(updated)}
        end
      end)
    end
  end

  defp ensure_supervisor_actor(request, supervisor_employee, user) do
    cond do
      supervisor_employee.id == request.employee_id -> {:error, :cannot_approve_own}
      supervisor_employee.id != request.supervisor_id -> {:error, :not_supervisor}
      supervisor_employee.user_id != user.id -> {:error, :not_supervisor}
      true -> :ok
    end
  end

  ## Approval tahap 2 (HR)

  @doc """
  HR menyetujui pengajuan tahap 2 → `disetujui`.

  Butuh izin tahap HR (Sprint 10); menyetujui pengajuan sendiri ditolak (butuh HR
  lain). Bila batas akumulasi terkonfigurasi dan total disetujui
  bulan itu ditambah pengajuan ini melewati batas, ditolak keras
  `{:error, :over_monthly_cap}`.
  """
  def approve_hr(%Request{} = request, hr_user) do
    with :ok <- ensure_stage(request, "menunggu_hr"),
         :ok <- ensure_hr_actor(request, hr_user),
         :ok <- ensure_within_cap(request) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               request
               |> Request.changeset(%{
                 status: "disetujui",
                 hr_decided_by_id: hr_user.id,
                 hr_decided_at: Attendance.utc_now()
               })
               |> Repo.update() do
          _ = Events.overtime_hr_approved(updated, hr_user.id)
          {:ok, preload_request(updated)}
        end
      end)
    end
  end

  @doc "HR menolak pengajuan tahap 2 dengan alasan wajib → `ditolak`."
  def reject_hr(%Request{} = request, hr_user, reason) do
    with :ok <- ensure_stage(request, "menunggu_hr"),
         :ok <- ensure_hr_actor(request, hr_user),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               request
               |> Request.changeset(%{
                 status: "ditolak",
                 hr_decided_by_id: hr_user.id,
                 hr_decided_at: Attendance.utc_now(),
                 rejection_reason: String.trim(reason)
               })
               |> Repo.update() do
          _ = Events.overtime_hr_rejected(updated, hr_user.id)
          {:ok, preload_request(updated)}
        end
      end)
    end
  end

  defp ensure_hr_actor(request, hr_user) do
    employee = Repo.get(Employee, request.employee_id)
    actor_employee = Repo.get_by(Employee, user_id: hr_user.id)

    cond do
      not Hris.Authorization.can?(hr_user, "overtime.approve_hr") -> {:error, :unauthorized}
      employee && employee.user_id == hr_user.id -> {:error, :cannot_approve_own}
      actor_employee && actor_employee.id == request.employee_id -> {:error, :cannot_approve_own}
      true -> :ok
    end
  end

  defp ensure_within_cap(request) do
    case monthly_cap_minutes() do
      nil ->
        :ok

      cap ->
        approved =
          approved_monthly_minutes(request.employee_id, request.planned_start_at, request.id)

        if approved + Request.planned_minutes(request) > cap do
          {:error, :over_monthly_cap}
        else
          :ok
        end
    end
  end

  defp ensure_stage(%Request{status: status}, status), do: :ok
  defp ensure_stage(%Request{}, _expected), do: {:error, :invalid_status}

  defp ensure_reason(reason) when is_binary(reason) do
    if String.trim(reason) == "", do: {:error, :rejection_reason_required}, else: :ok
  end

  defp ensure_reason(_reason), do: {:error, :rejection_reason_required}

  @doc "Status yang masih menunggu keputusan (untuk label/antrean)."
  def pending_statuses, do: @pending_statuses

  ## Pemantauan batas 21 hari Harian (FR-01e)

  @doc """
  Panel pemantauan 21 hari untuk bulan dari `reference_date`
  (tanggal Jakarta, default hari ini).

  Mengembalikan daftar per karyawan Harian aktif:
  `%{employee, current_days, previous_days, two_months_ago_days, level}`
  dengan `level` `:ok | :approaching | :over | :conversion_risk`.
  Hari hadir = `attendance_date` berbeda per bulan kalender dari
  absensi terkini (koreksi disetujui ikut terhitung), memakai status
  Harian saat ini (status tidak punya riwayat perubahan).
  """
  def daily_monitoring(reference_date \\ Attendance.jakarta_today()) do
    current_month = Date.beginning_of_month(reference_date)
    previous_month = current_month |> Date.add(-1) |> Date.beginning_of_month()
    two_months_ago = previous_month |> Date.add(-1) |> Date.beginning_of_month()
    range_end = current_month |> Date.add(32) |> Date.beginning_of_month()

    employees =
      Repo.all(
        from e in Employee,
          where: e.status == "harian" and e.active == true,
          order_by: [asc: e.name],
          preload: [:department]
      )

    counts = attendance_day_counts(Enum.map(employees, & &1.id), two_months_ago, range_end)

    employees
    |> Enum.map(fn employee ->
      current = Map.get(counts, {employee.id, current_month}, 0)
      previous = Map.get(counts, {employee.id, previous_month}, 0)
      two_ago = Map.get(counts, {employee.id, two_months_ago}, 0)

      %{
        employee: employee,
        current_days: current,
        previous_days: previous,
        two_months_ago_days: two_ago,
        level: monitoring_level(current, previous)
      }
    end)
    |> Enum.sort_by(fn row -> {-row.current_days, row.employee.name} end)
  end

  defp monitoring_level(current, previous) do
    cond do
      current >= 21 and previous >= 21 -> :conversion_risk
      current >= 21 -> :over
      current >= 17 -> :approaching
      true -> :ok
    end
  end

  @doc "Label level pemantauan 21 hari untuk UI."
  def monitoring_level_label(:conversion_risk), do: "Risiko konversi PKWTT"
  def monitoring_level_label(:over), do: "Melewati batas bulan ini"
  def monitoring_level_label(:approaching), do: "Mendekati batas"
  def monitoring_level_label(:ok), do: "Aman"

  # %{{employee_id, awal_bulan} => jumlah attendance_date berbeda}
  defp attendance_day_counts([], _from, _until), do: %{}

  defp attendance_day_counts(employee_ids, from_date, until_date) do
    from(a in AttendanceRecord,
      where:
        a.employee_id in ^employee_ids and a.attendance_date >= ^from_date and
          a.attendance_date < ^until_date,
      distinct: [a.employee_id, a.attendance_date],
      select: {a.employee_id, a.attendance_date}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {employee_id, date}, acc ->
      key = {employee_id, Date.beginning_of_month(date)}
      Map.update(acc, key, 1, &(&1 + 1))
    end)
  end
end
