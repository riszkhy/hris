defmodule Hris.Attendance do
  @moduledoc """
  Context absensi (FR-03 check-in GPS + selfie, FR-04 koreksi).

  Aturan yang sudah diputuskan (BRD/SRS v0.3): check-in wajib GPS
  area pabrik + selfie (check-in saja), toleransi telat 10 menit
  dari jam mulai shift, check-out cukup tap tanpa selfie dan tidak
  menghasilkan lembur otomatis, lupa check-in tidak otomatis alpha
  (koreksi diajukan karyawan, disetujui/ditolak HR dengan audit).

  Keputusan desain Sprint 3 (konfigurasi/TBD, bukan keputusan bisnis):

  - **Zona waktu Asia/Jakarta** untuk tanggal absensi dan hitungan
    telat; timestamp disimpan UTC. Jakarta tetap UTC+7 tanpa DST,
    jadi konversi memakai offset tetap `+7 jam` di modul ini —
    satu tempat, mudah diganti `tzdata` bila kelak perlu zona lain.
  - **Atribusi tanggal shift malam (OI-04 TBD):**
    `attendance_date` adalah tanggal mulai shift. Check-in Malam
    23.00 pada 14 Des tercatat 14 Des; check-in/check-out lewat
    tengah malam (mis. 01.00 / 07.05 pada 15 Des) tetap milik
    absensi 14 Des. Aturan terpusat di `attendance_date_for/2` dan
    `resolve_shift/2` supaya bisa diubah tanpa migrasi ulang.
  - **Koordinat/radius pabrik (OI-11 TBD):** dari config/env, lihat
    `Hris.Attendance.Gps`. Belum dikonfigurasi = GPS dicatat,
    status `not_configured`, check-in diizinkan, HR melihat
    peringatan. Tidak ada koordinat karangan.
  - **Selfie (OI-13 TBD):** lewat `Hris.Attendance.Storage`;
    produksi S3-compatible, lokal hanya dev/test.
  - **Antrean offline tidak dibangun:** jawaban cek sinyal pabrik
    masih menunggu (UAT-11 bersyarat).
  """

  import Ecto.Query, warn: false

  alias Hris.Repo
  alias Hris.Attendance.{Attendance, Correction, Gps, Storage}
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Scheduling
  alias Hris.Scheduling.Shift

  @jakarta_offset_seconds 7 * 60 * 60
  @late_tolerance_seconds 10 * 60

  ## Zona waktu Asia/Jakarta (UTC+7 tetap, tanpa DST)

  @doc "Waktu sekarang UTC, terpotong ke detik (sesuai `utc_datetime`)."
  def utc_now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  @doc "Konversi DateTime UTC ke waktu dinding Asia/Jakarta (NaiveDateTime)."
  def to_jakarta(%DateTime{} = utc) do
    utc
    |> DateTime.add(@jakarta_offset_seconds, :second)
    |> DateTime.to_naive()
  end

  @doc "Konversi waktu dinding Asia/Jakarta (NaiveDateTime) ke DateTime UTC."
  def jakarta_to_utc(%NaiveDateTime{} = jakarta) do
    jakarta
    |> NaiveDateTime.add(-@jakarta_offset_seconds, :second)
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  @doc "Tanggal hari ini di Asia/Jakarta."
  def jakarta_today(now \\ utc_now()), do: now |> to_jakarta() |> NaiveDateTime.to_date()

  @doc "Format jam Asia/Jakarta untuk UI, mis. \"07.10\"."
  def format_jakarta_time(nil), do: "-"

  def format_jakarta_time(%DateTime{} = utc) do
    jakarta = to_jakarta(utc)

    "#{pad(jakarta.hour)}.#{pad(jakarta.minute)}"
  end

  def format_jakarta_datetime(nil), do: "-"

  def format_jakarta_datetime(%DateTime{} = utc) do
    jakarta = to_jakarta(utc)
    "#{Calendar.strftime(jakarta, "%d/%m/%Y")} #{pad(jakarta.hour)}.#{pad(jakarta.minute)}"
  end

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  ## Atribusi tanggal & resolusi shift (OI-04 TBD, terpusat di sini)

  @doc """
  Tanggal atribusi absensi untuk sebuah shift pada waktu Jakarta
  tertentu: tanggal **mulai** shift. Untuk shift menyeberang tengah
  malam, waktu dini hari sebelum jam selesai shift masih milik
  tanggal mulai kemarin. Ini aturan sementara OI-04 (TBD) — ubah di
  sini saja bila keputusan final berbeda.
  """
  def attendance_date_for(%Shift{} = shift, %NaiveDateTime{} = jakarta_now) do
    date = NaiveDateTime.to_date(jakarta_now)
    time = NaiveDateTime.to_time(jakarta_now)

    if Shift.crosses_midnight?(shift) and shift.end_time &&
         Time.compare(time, shift.end_time) == :lt do
      Date.add(date, -1)
    else
      date
    end
  end

  @doc """
  Tentukan penugasan shift + tanggal atribusi untuk check-in pada
  `now` (UTC). Kandidat tanggal atribusi hari ini dan kemarin
  (shift malam yang masih berjalan); dipilih yang jendela shiftnya
  memuat `now` atau paling dekat. Mengembalikan
  `{:ok, %{assignment, shift, attendance_date, shift_start}}` atau
  `{:error, :no_shift_assignment | :shift_hours_tbd}`.
  """
  def resolve_shift(employee_id, now \\ utc_now()) do
    jakarta_now = to_jakarta(now)
    today = NaiveDateTime.to_date(jakarta_now)

    candidates =
      for date <- [today, Date.add(today, -1)],
          assignment = Scheduling.assignment_for_employee_on(employee_id, date),
          assignment != nil do
        shift = assignment.shift
        {date, assignment, shift}
      end

    case candidates do
      [] ->
        {:error, :no_shift_assignment}

      _ ->
        scored =
          Enum.map(candidates, fn {date, assignment, shift} ->
            {score_candidate(shift, date, jakarta_now), date, assignment, shift}
          end)

        {_score, date, assignment, shift} = Enum.min_by(scored, &elem(&1, 0))

        if is_nil(shift.start_time) or is_nil(shift.end_time) do
          {:error, :shift_hours_tbd}
        else
          {:ok,
           %{
             assignment: assignment,
             shift: shift,
             attendance_date: date,
             shift_start: shift_start_jakarta(shift, date)
           }}
        end
    end
  end

  # Skor kecil = lebih cocok: di dalam jendela shift menang; di luar
  # jendela, yang paling dekat ke jam mulai/selesai menang. Tanggal
  # hari ini didahulukan saat seri (kandidat pertama).
  defp score_candidate(%Shift{start_time: nil}, _date, _now), do: {2, 0}

  defp score_candidate(%Shift{} = shift, date, jakarta_now) do
    start = shift_start_jakarta(shift, date)
    finish = NaiveDateTime.add(start, Shift.span_minutes(shift) * 60, :second)

    cond do
      NaiveDateTime.compare(jakarta_now, start) != :lt and
          NaiveDateTime.compare(jakarta_now, finish) != :gt ->
        {0, 0}

      NaiveDateTime.compare(jakarta_now, start) == :lt ->
        {1, NaiveDateTime.diff(start, jakarta_now, :second)}

      true ->
        {1, NaiveDateTime.diff(jakarta_now, finish, :second)}
    end
  end

  @doc "Waktu mulai shift (Jakarta, NaiveDateTime) pada tanggal atribusi."
  def shift_start_jakarta(%Shift{start_time: %Time{} = start}, %Date{} = date) do
    NaiveDateTime.new!(date, start)
  end

  @doc """
  Status telat: `tepat_waktu` bila check-in (Jakarta) ≤ jam mulai
  shift + 10 menit, selain itu `terlambat`. Batas inklusif:
  07.10.00 tepat waktu, 07.10.01 terlambat.
  """
  def lateness_status(%NaiveDateTime{} = check_in_jakarta, %NaiveDateTime{} = shift_start) do
    deadline = NaiveDateTime.add(shift_start, @late_tolerance_seconds, :second)

    if NaiveDateTime.compare(check_in_jakarta, deadline) == :gt do
      "terlambat"
    else
      "tepat_waktu"
    end
  end

  ## Check-in / check-out (FR-03)

  @doc """
  Check-in karyawan. `attrs`:

  - `:gps_lat`, `:gps_lng` (wajib, angka), `:gps_accuracy_m` opsional
  - `:selfie` — `%{binary, content_type}` wajib, jpg/png/webp maks 5 MB
  - `:now` — DateTime UTC (default sekarang; untuk test)

  Error: `:no_shift_assignment`, `:shift_hours_tbd`,
  `:gps_required`, `:outside_factory_area`, `:selfie_required`,
  `:selfie_invalid_type`, `:selfie_too_large`, `:already_checked_in`,
  atau changeset.
  """
  def check_in(%Employee{} = employee, attrs) do
    now = Map.get(attrs, :now) || utc_now()
    lat = Map.get(attrs, :gps_lat)
    lng = Map.get(attrs, :gps_lng)
    selfie = Map.get(attrs, :selfie)

    with :ok <- validate_gps_present(lat, lng),
         :ok <- Storage.validate_selfie(selfie),
         {:ok, resolved} <- resolve_shift(employee.id, now),
         {:ok, gps} <- validate_gps(lat, lng),
         :ok <- ensure_not_checked_in(employee.id, resolved.attendance_date) do
      key = Storage.selfie_key(employee.id, resolved.attendance_date, selfie.content_type)

      case Storage.put(key, selfie.binary, selfie.content_type) do
        :ok ->
          insert_attendance(employee, resolved, now, lat, lng, attrs, gps, key, selfie)

        {:error, reason} ->
          {:error, {:selfie_storage_failed, reason}}
      end
    end
  end

  defp insert_attendance(employee, resolved, now, lat, lng, attrs, gps, key, selfie) do
    status = lateness_status(to_jakarta(now), resolved.shift_start)

    result =
      %Attendance{}
      |> Attendance.changeset(%{
        employee_id: employee.id,
        shift_assignment_id: resolved.assignment.id,
        shift_id: resolved.shift.id,
        attendance_date: resolved.attendance_date,
        check_in_at: DateTime.truncate(now, :second),
        status: status,
        gps_lat: lat * 1.0,
        gps_lng: lng * 1.0,
        gps_accuracy_m: attrs[:gps_accuracy_m],
        gps_distance_m: gps.gps_distance_m,
        gps_status: gps.gps_status,
        gps_valid: gps.gps_valid,
        selfie_key: key,
        selfie_content_type: selfie.content_type
      })
      |> Repo.insert()

    case result do
      {:ok, attendance} ->
        {:ok, preload_attendance(attendance)}

      {:error, changeset} ->
        # Jangan tinggalkan selfie yatim bila insert gagal.
        Storage.delete(key)
        {:error, changeset}
    end
  end

  defp validate_gps_present(lat, lng) when is_number(lat) and is_number(lng) do
    if lat >= -90 and lat <= 90 and lng >= -180 and lng <= 180 do
      :ok
    else
      {:error, :gps_required}
    end
  end

  defp validate_gps_present(_, _), do: {:error, :gps_required}

  defp validate_gps(lat, lng) do
    case Gps.validate(lat, lng) do
      {:ok, gps} -> {:ok, gps}
      {:error, :outside_factory_area, _distance} -> {:error, :outside_factory_area}
    end
  end

  defp ensure_not_checked_in(employee_id, attendance_date) do
    if get_attendance_for(employee_id, attendance_date) do
      {:error, :already_checked_in}
    else
      :ok
    end
  end

  @doc """
  Check-out karyawan: cukup tap, tanpa selfie, tidak membuat lembur.
  Menutup absensi terbuka terakhir (termasuk shift malam yang
  menyeberang tengah malam). Error `:not_checked_in` bila tidak ada
  absensi terbuka, `:already_checked_out` bila absensi tanggal
  atribusi terkait sudah ditutup.
  """
  def check_out(%Employee{} = employee, attrs \\ %{}) do
    now = Map.get(attrs, :now) || utc_now()

    open =
      Attendance
      |> where([a], a.employee_id == ^employee.id)
      |> where([a], is_nil(a.check_out_at))
      |> order_by([a], desc: a.check_in_at)
      |> limit(1)
      |> Repo.one()

    cond do
      open ->
        open
        |> Attendance.changeset(%{check_out_at: DateTime.truncate(now, :second)})
        |> Repo.update()
        |> preload_result()

      already_checked_out_today?(employee.id, now) ->
        {:error, :already_checked_out}

      true ->
        {:error, :not_checked_in}
    end
  end

  defp already_checked_out_today?(employee_id, now) do
    case resolve_shift(employee_id, now) do
      {:ok, %{attendance_date: date}} ->
        match?(%Attendance{check_out_at: %DateTime{}}, get_attendance_for(employee_id, date))

      _ ->
        false
    end
  end

  @doc "Absensi karyawan pada tanggal atribusi tertentu, atau nil."
  def get_attendance_for(employee_id, %Date{} = date) do
    Attendance
    |> where([a], a.employee_id == ^employee_id and a.attendance_date == ^date)
    |> preload([:shift, :employee])
    |> Repo.one()
  end

  def get_attendance!(id) do
    Attendance |> Repo.get!(id) |> preload_attendance()
  end

  defp preload_attendance(attendance),
    do: Repo.preload(attendance, [:shift, employee: [:department]])

  defp preload_result({:ok, attendance}), do: {:ok, preload_attendance(attendance)}
  defp preload_result(other), do: other

  @doc """
  Keadaan absensi karyawan saat ini untuk UI Absensi Saya:
  `%{employee, assignment, shift, attendance_date, attendance,
  state}` dengan state `:belum_check_in | :sudah_check_in |
  :sudah_check_out | :tanpa_shift | :jam_shift_tbd`.
  """
  def today_status(%Employee{} = employee, now \\ utc_now()) do
    case resolve_shift(employee.id, now) do
      {:ok, resolved} ->
        attendance = get_attendance_for(employee.id, resolved.attendance_date)

        state =
          cond do
            is_nil(attendance) -> :belum_check_in
            is_nil(attendance.check_out_at) -> :sudah_check_in
            true -> :sudah_check_out
          end

        %{
          employee: employee,
          assignment: resolved.assignment,
          shift: resolved.shift,
          attendance_date: resolved.attendance_date,
          attendance: attendance,
          state: state
        }

      {:error, :shift_hours_tbd} ->
        %{
          employee: employee,
          assignment: nil,
          shift: nil,
          attendance_date: jakarta_today(now),
          attendance: nil,
          state: :jam_shift_tbd
        }

      {:error, :no_shift_assignment} ->
        %{
          employee: employee,
          assignment: nil,
          shift: nil,
          attendance_date: jakarta_today(now),
          attendance: nil,
          state: :tanpa_shift
        }
    end
  end

  @doc "Riwayat absensi seorang karyawan, terbaru dulu (hanya miliknya)."
  def list_for_employee(employee_id, limit \\ 31) do
    Attendance
    |> where([a], a.employee_id == ^employee_id)
    |> order_by([a], desc: a.attendance_date, desc: a.check_in_at)
    |> limit(^limit)
    |> preload([:shift])
    |> Repo.all()
  end

  @doc """
  Rekap absensi HR. Opsi: `:date` (tanggal atribusi) atau rentang
  `:date_from`/`:date_to` (Sprint 11 export), `:search` (nama/kode),
  `:department_id`, `:status`, `:limit`, `:order` (`:asc` kronologis
  untuk laporan; bawaan layar terbaru dulu).
  """
  def list_recap(opts \\ []) do
    Attendance
    |> join(:inner, [a], e in assoc(a, :employee))
    |> filter_recap_date(Keyword.get(opts, :date))
    |> filter_recap_range(Keyword.get(opts, :date_from), Keyword.get(opts, :date_to))
    |> filter_recap_search(Keyword.get(opts, :search))
    |> filter_recap_department(Keyword.get(opts, :department_id))
    |> filter_recap_status(Keyword.get(opts, :status))
    |> recap_order(Keyword.get(opts, :order))
    |> limit(^Keyword.get(opts, :limit, 200))
    |> preload([:shift, employee: [:department]])
    |> Repo.all()
  end

  defp filter_recap_date(query, %Date{} = date),
    do: where(query, [a], a.attendance_date == ^date)

  defp filter_recap_date(query, _), do: query

  defp filter_recap_range(query, %Date{} = from, %Date{} = to) do
    where(query, [a], a.attendance_date >= ^from and a.attendance_date <= ^to)
  end

  defp filter_recap_range(query, %Date{} = from, _to),
    do: where(query, [a], a.attendance_date >= ^from)

  defp filter_recap_range(query, _from, %Date{} = to),
    do: where(query, [a], a.attendance_date <= ^to)

  defp filter_recap_range(query, _from, _to), do: query

  defp recap_order(query, :asc),
    do: order_by(query, [a, e], asc: a.attendance_date, asc: e.name)

  defp recap_order(query, _order),
    do: order_by(query, [a, e], desc: a.attendance_date, asc: e.name)

  defp filter_recap_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" ->
        query

      term ->
        pattern = "%#{String.replace(term, ["%", "_"], "")}%"
        where(query, [a, e], ilike(e.name, ^pattern) or ilike(e.employee_code, ^pattern))
    end
  end

  defp filter_recap_search(query, _), do: query

  defp filter_recap_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [a, e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_recap_department(query, _), do: query

  defp filter_recap_status(query, status) when status in ~w(tepat_waktu terlambat dikoreksi),
    do: where(query, [a], a.status == ^status)

  defp filter_recap_status(query, _), do: query

  ## Koreksi absensi (FR-04)

  @doc """
  Ajukan koreksi absensi. `attrs`: `:attendance_date`,
  `:requested_check_in_at` / `:requested_check_out_at` (DateTime UTC;
  UI mengonversi dari waktu Jakarta), `:reason`.
  """
  def submit_correction(%Employee{} = employee, attrs) do
    attendance =
      case Map.get(attrs, :attendance_date) do
        %Date{} = date -> get_attendance_for(employee.id, date)
        _ -> nil
      end

    changeset =
      Correction.changeset(
        %Correction{},
        attrs
        |> Map.put(:employee_id, employee.id)
        |> Map.put(:attendance_id, attendance && attendance.id)
        |> Map.put(:status, "diajukan")
      )

    # Sprint 12 FR-10 (K1): koreksi + notifikasi pemegang
    # attendance.correct satu transaksi.
    Notifications.transact(fn ->
      case Repo.insert(changeset) do
        {:ok, correction} ->
          _ = Events.correction_submitted(correction)
          {:ok, Repo.preload(correction, employee: [:department])}

        {:error, changeset} ->
          {:error, changeset}
      end
    end)
  end

  def change_correction(%Correction{} = correction, attrs \\ %{}) do
    Correction.changeset(correction, attrs)
  end

  @doc "Antrean koreksi menunggu HR, terlama dulu."
  def list_pending_corrections do
    Correction
    |> where([c], c.status == "diajukan")
    |> order_by([c], asc: c.inserted_at)
    |> preload(employee: [:department])
    |> Repo.all()
  end

  @doc "Koreksi yang pernah diajukan seorang karyawan, terbaru dulu."
  def list_corrections_for_employee(employee_id, limit \\ 20) do
    Correction
    |> where([c], c.employee_id == ^employee_id)
    |> order_by([c], desc: c.inserted_at)
    |> limit(^limit)
    |> preload([:reviewed_by])
    |> Repo.all()
  end

  def get_correction!(id) do
    Correction |> Repo.get!(id) |> Repo.preload(employee: [:department])
  end

  @doc """
  Setujui koreksi (HR): absensi pada tanggal itu dibuat/diubah ke jam
  yang diminta, status telat dihitung ulang bila shift diketahui,
  audit tercatat (`corrected_by/at` di absensi, `reviewed_by/at` +
  snapshot nilai lama di koreksi). Satu transaksi.
  """
  def approve_correction(%Correction{status: "diajukan"} = correction, hr_user) do
    if not Hris.Authorization.can?(hr_user, "attendance.correct") do
      {:error, :unauthorized}
    else
      do_approve_correction(correction, hr_user)
    end
  end

  def approve_correction(%Correction{}, _hr_user), do: {:error, :already_reviewed}

  defp do_approve_correction(correction, hr_user) do
    # Sprint 12 FR-10 (K2): keputusan + notifikasi pemohon satu transaksi.
    Notifications.transact(fn ->
      employee = Repo.get!(Employee, correction.employee_id)
      existing = get_attendance_for(employee.id, correction.attendance_date)
      now = utc_now()

      attendance_attrs = %{
        employee_id: employee.id,
        attendance_date: correction.attendance_date,
        check_in_at: correction.requested_check_in_at,
        check_out_at: correction.requested_check_out_at,
        status: corrected_status(employee.id, correction),
        corrected_by_id: hr_user.id,
        corrected_at: now
      }

      attendance_result =
        if existing do
          existing
          |> Attendance.changeset(
            Map.merge(attendance_attrs, %{
              shift_assignment_id: existing.shift_assignment_id,
              shift_id: existing.shift_id
            })
          )
          |> Repo.update()
        else
          assignment =
            Scheduling.assignment_for_employee_on(employee.id, correction.attendance_date)

          %Attendance{}
          |> Attendance.changeset(
            Map.merge(attendance_attrs, %{
              shift_assignment_id: assignment && assignment.id,
              shift_id: assignment && assignment.shift_id,
              gps_status: "missing"
            })
          )
          |> Repo.insert()
        end

      case attendance_result do
        {:ok, attendance} ->
          {:ok, correction} =
            correction
            |> Correction.changeset(%{
              status: "disetujui",
              attendance_id: attendance.id,
              reviewed_by_id: hr_user.id,
              reviewed_at: now,
              previous_check_in_at: existing && existing.check_in_at,
              previous_check_out_at: existing && existing.check_out_at
            })
            |> Repo.update()

          _ = Events.correction_approved(correction, hr_user.id)
          {:ok, Repo.preload(correction, employee: [:department])}

        {:error, changeset} ->
          {:error, changeset}
      end
    end)
  end

  defp corrected_status(employee_id, correction) do
    assignment = Scheduling.assignment_for_employee_on(employee_id, correction.attendance_date)

    if assignment && assignment.shift.start_time do
      shift_start = shift_start_jakarta(assignment.shift, correction.attendance_date)
      lateness_status(to_jakarta(correction.requested_check_in_at), shift_start)
    else
      "dikoreksi"
    end
  end

  @doc "Tolak koreksi dengan alasan wajib; butuh izin attendance.correct."
  def reject_correction(%Correction{status: "diajukan"} = correction, hr_user, note) do
    cond do
      not Hris.Authorization.can?(hr_user, "attendance.correct") ->
        {:error, :unauthorized}

      is_binary(note) and String.trim(note) != "" ->
        Notifications.transact(fn ->
          with {:ok, updated} <-
                 correction
                 |> Correction.changeset(%{
                   status: "ditolak",
                   reviewed_by_id: hr_user.id,
                   reviewed_at: utc_now(),
                   review_note: String.trim(note)
                 })
                 |> Repo.update() do
            _ = Events.correction_rejected(updated, hr_user.id)
            {:ok, Repo.preload(updated, employee: [:department])}
          end
        end)

      true ->
        {:error, :review_note_required}
    end
  end

  def reject_correction(%Correction{}, _hr_user, _note), do: {:error, :already_reviewed}
end
