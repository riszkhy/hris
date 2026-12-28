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

  @doc """
  Konversi DateTime UTC ke waktu dinding Asia/Jakarta (NaiveDateTime).

  Sengaja TIDAK memakai `DateTime.add/4`: fungsi itu mengonsultasi
  time zone database global (`Tzdata.TimeZoneDatabase` dari config),
  yang belum start saat release eval/bootstrap boot — hasilnya
  crash `ArgumentError :time_zone_not_found` dan situs down.
  Jakarta offset tetap +7 tanpa DST, jadi cukup aritmetika unix.
  """
  def to_jakarta(%DateTime{} = utc) do
    naive =
      utc
      |> DateTime.to_unix(:microsecond)
      |> Kernel.+(@jakarta_offset_seconds * 1_000_000)
      |> DateTime.from_unix!(:microsecond)
      |> DateTime.to_naive()

    # Pertahankan presisi microsecond input (perilaku DateTime.add lama).
    %{naive | microsecond: {elem(naive.microsecond, 0), elem(utc.microsecond, 1)}}
  end

  @doc "Konversi waktu dinding Asia/Jakarta (NaiveDateTime) ke DateTime UTC."
  def jakarta_to_utc(%NaiveDateTime{} = jakarta) do
    jakarta
    |> NaiveDateTime.add(-@jakarta_offset_seconds, :second)
    # Database eksplisit UTCOnly: jangan bergantung tzdata yang
    # mungkin belum start (lihat to_jakarta/1).
    |> DateTime.from_naive!("Etc/UTC", Calendar.UTCOnlyTimeZoneDatabase)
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
    cond do
      not Hris.Authorization.can?(hr_user, "attendance.correct") ->
        {:error, :unauthorized}

      # Sprint 22 FR-20 §7.1: tidak boleh menyetujui koreksi sendiri.
      own_correction?(correction, hr_user) ->
        {:error, :own_correction}

      true ->
        do_approve_correction(correction, hr_user)
    end
  end

  def approve_correction(%Correction{}, _hr_user), do: {:error, :already_reviewed}

  @doc "True bila akun user terhubung ke karyawan pemohon koreksi."
  def own_correction?(%Correction{} = correction, %{id: user_id}) do
    case Repo.get(Employee, correction.employee_id) do
      %Employee{user_id: ^user_id} -> true
      _ -> false
    end
  end

  def own_correction?(_correction, _user), do: false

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

  ## Antrean koreksi massal + SLA (Sprint 22 FR-20 §7)

  # SLA usulan 2x24 jam (OI-70, diterima sebagai default usulan).
  @correction_sla_seconds 2 * 86_400
  @bulk_correction_limit 100

  def correction_sla_seconds, do: @correction_sla_seconds
  def bulk_correction_limit, do: @bulk_correction_limit

  @doc """
  Antrean koreksi menunggu dengan filter + penanda umur/SLA +
  pratinjau dampak per pengajuan (§7.1-7.3). Opsi: `:department_id`,
  `:date_from`, `:date_to` (tanggal absensi), `:age`
  (`"sla"`/`"belum_sla"`), `:search` (nama/kode), `:user` (penanda
  koreksi sendiri), `:now`.

  Mengembalikan `%{rows, summary}`; baris terlama dulu, summary
  atas SELURUH antrean (bukan hasil filter): menunggu, melewati
  SLA, umur terlama (hari), departemen terbanyak.
  """
  def correction_queue(opts \\ []) do
    now = Keyword.get(opts, :now) || utc_now()
    user = Keyword.get(opts, :user)

    all =
      Correction
      |> where([c], c.status == "diajukan")
      |> order_by([c], asc: c.inserted_at, asc: c.id)
      |> preload(employee: [:department])
      |> Repo.all()

    rows =
      all
      |> Enum.filter(&correction_matches_filter?(&1, opts, now))
      |> Enum.map(&correction_queue_row(&1, user, now))

    overdue = Enum.filter(all, &(age_seconds(&1.inserted_at, now) > @correction_sla_seconds))

    top_department =
      all
      |> Enum.group_by(fn c -> c.employee.department && c.employee.department.name end)
      |> Enum.reject(fn {name, _} -> is_nil(name) end)
      |> Enum.map(fn {name, list} -> {name, length(list)} end)
      |> Enum.sort_by(fn {_name, count} -> -count end)
      |> List.first()

    %{
      rows: rows,
      summary: %{
        waiting: length(all),
        overdue_sla: length(overdue),
        oldest_days:
          case all do
            [] -> 0
            [oldest | _] -> div(age_seconds(oldest.inserted_at, now), 86_400)
          end,
        top_department: top_department
      }
    }
  end

  defp correction_matches_filter?(correction, opts, now) do
    department_id = parse_id(Keyword.get(opts, :department_id))
    date_from = Keyword.get(opts, :date_from)
    date_to = Keyword.get(opts, :date_to)
    search = Keyword.get(opts, :search)

    (is_nil(department_id) or correction.employee.department_id == department_id) and
      (is_nil(date_from) or Date.compare(correction.attendance_date, date_from) != :lt) and
      (is_nil(date_to) or Date.compare(correction.attendance_date, date_to) != :gt) and
      age_matches?(correction, Keyword.get(opts, :age), now) and
      search_matches?(correction.employee, search)
  end

  defp age_matches?(correction, "sla", now),
    do: age_seconds(correction.inserted_at, now) > @correction_sla_seconds

  defp age_matches?(correction, "belum_sla", now),
    do: age_seconds(correction.inserted_at, now) <= @correction_sla_seconds

  defp age_matches?(_correction, _age, _now), do: true

  defp search_matches?(_employee, search) when search in [nil, ""], do: true

  defp search_matches?(employee, search) do
    term = String.downcase(String.trim(search))

    String.contains?(String.downcase(employee.name), term) or
      String.contains?(String.downcase(employee.employee_code || ""), term)
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp age_seconds(%DateTime{} = inserted_at, %DateTime{} = now),
    do: max(DateTime.diff(now, inserted_at, :second), 0)

  @doc "Label umur antrean: \"<1 jam\", \"5 jam\", \"3 hari 2 jam\"."
  def age_label(seconds) when seconds < 3_600, do: "<1 jam"
  def age_label(seconds) when seconds < 86_400, do: "#{div(seconds, 3_600)} jam"

  def age_label(seconds) do
    days = div(seconds, 86_400)
    hours = div(rem(seconds, 86_400), 3_600)
    if hours > 0, do: "#{days} hari #{hours} jam", else: "#{days} hari"
  end

  defp correction_queue_row(correction, user, now) do
    assignment =
      Scheduling.assignment_for_employee_on(correction.employee_id, correction.attendance_date)

    age = age_seconds(correction.inserted_at, now)

    %{
      correction: correction,
      age_seconds: age,
      age_label: age_label(age),
      overdue_sla?: age > @correction_sla_seconds,
      shift: assignment && assignment.shift,
      result_status: corrected_status(correction.employee_id, correction),
      payroll_marker: correction_payroll_marker(correction.attendance_date),
      own?: user != nil and own_correction?(correction, user)
    }
  end

  @doc """
  Penanda payroll untuk tanggal koreksi (§7.2): periode run terbit
  (slip tidak berubah, perlu penyesuaian koreksi periode lalu),
  periode run draf yang sudah digenerate (generate ulang agar
  terpakai), atau tidak ada.
  """
  def correction_payroll_marker(%Date{} = date) do
    runs =
      Repo.all(
        from r in "payroll_runs",
          where: r.period_start <= ^date and r.period_end >= ^date,
          select: %{id: r.id, status: r.status, payday_date: r.payday_date}
      )

    published = Enum.find(runs, &(&1.status == "published"))

    draft_generated =
      Enum.find(runs, fn run ->
        run.status == "draft" and
          Repo.exists?(from p in "payslips", where: p.payroll_run_id == ^run.id)
      end)

    cond do
      published ->
        %{
          kind: :published,
          run_id: published.id,
          payday_date: published.payday_date,
          message:
            "Periode payroll sudah terbit (gajian #{published.payday_date}) — " <>
              "slip tidak berubah; buat penyesuaian koreksi periode lalu di run berikutnya."
        }

      draft_generated ->
        %{
          kind: :draft_generated,
          run_id: draft_generated.id,
          payday_date: draft_generated.payday_date,
          message:
            "Masuk periode run draf yang sudah digenerate (gajian " <>
              "#{draft_generated.payday_date}) — generate ulang run itu agar terpakai."
        }

      true ->
        %{kind: :none, run_id: nil, payday_date: nil, message: nil}
    end
  end

  @doc """
  Pratinjau dampak aksi massal atas koreksi terpilih (§7.1):
  baris pratinjau + hitungan koreksi sendiri / periode terbit /
  run draf tergenerate. Maks #{@bulk_correction_limit} pengajuan.
  """
  def preview_bulk_corrections(ids, user, now \\ utc_now()) do
    ids = ids |> Enum.map(&parse_id/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if length(ids) > @bulk_correction_limit do
      {:error, :too_many}
    else
      corrections =
        Correction
        |> where([c], c.id in ^ids)
        |> order_by([c], asc: c.inserted_at, asc: c.id)
        |> preload(employee: [:department])
        |> Repo.all()

      rows = Enum.map(corrections, &correction_queue_row(&1, user, now))

      {:ok,
       %{
         rows: rows,
         total: length(rows),
         own_count: Enum.count(rows, & &1.own?),
         published_period_count: Enum.count(rows, &(&1.payroll_marker.kind == :published)),
         draft_generated_count: Enum.count(rows, &(&1.payroll_marker.kind == :draft_generated)),
         already_reviewed_count: Enum.count(rows, &(&1.correction.status != "diajukan"))
       }}
    end
  end

  @doc """
  Setujui koreksi terpilih satu per satu dalam transaksinya sendiri
  (§7.1): satu gagal tidak membatalkan yang lain, hasil per baris.
  Koreksi sendiri dilewati dengan sebab; notifikasi per pengajuan.
  """
  def bulk_approve_corrections(ids, user) do
    bulk_decide_corrections(ids, user, :approve, nil)
  end

  @doc "Tolak koreksi terpilih dengan alasan bersama wajib; hasil per baris."
  def bulk_reject_corrections(ids, user, note) do
    if is_binary(note) and String.trim(note) != "" do
      bulk_decide_corrections(ids, user, :reject, String.trim(note))
    else
      {:error, :review_note_required}
    end
  end

  defp bulk_decide_corrections(ids, user, action, note) do
    ids = ids |> Enum.map(&parse_id/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    cond do
      not Hris.Authorization.can?(user, "attendance.correct") ->
        {:error, :unauthorized}

      length(ids) > @bulk_correction_limit ->
        {:error, :too_many}

      ids == [] ->
        {:error, :none_selected}

      true ->
        results =
          Enum.map(ids, fn id ->
            correction =
              Correction
              |> where([c], c.id == ^id)
              |> preload(employee: [:department])
              |> Repo.one()

            bulk_decide_one(correction, id, user, action, note)
          end)

        {:ok,
         %{
           results: results,
           approved: Enum.count(results, &(&1.outcome == :approved)),
           rejected: Enum.count(results, &(&1.outcome == :rejected)),
           skipped: Enum.count(results, &(&1.outcome in [:skipped_own, :already_reviewed])),
           failed: Enum.count(results, &(&1.outcome == :failed))
         }}
    end
  end

  defp bulk_decide_one(nil, id, _user, _action, _note) do
    %{
      id: id,
      employee_name: "-",
      attendance_date: nil,
      outcome: :failed,
      message: "Pengajuan tidak ditemukan.",
      payroll_marker: nil
    }
  end

  defp bulk_decide_one(correction, _id, user, action, note) do
    marker = correction_payroll_marker(correction.attendance_date)

    base = %{
      id: correction.id,
      employee_name: correction.employee.name,
      attendance_date: correction.attendance_date,
      payroll_marker: marker
    }

    cond do
      correction.status != "diajukan" ->
        Map.merge(base, %{
          outcome: :already_reviewed,
          message: "Sudah diproses (#{Correction.status_label(correction.status)})."
        })

      action == :approve and own_correction?(correction, user) ->
        Map.merge(base, %{
          outcome: :skipped_own,
          message: "Koreksi sendiri tidak boleh disetujui sendiri — dilewati."
        })

      action == :approve ->
        case approve_correction(correction, user) do
          {:ok, _} ->
            Map.merge(base, %{
              outcome: :approved,
              message: approved_message(marker)
            })

          {:error, :already_reviewed} ->
            Map.merge(base, %{outcome: :already_reviewed, message: "Sudah diproses orang lain."})

          {:error, _other} ->
            Map.merge(base, %{outcome: :failed, message: "Gagal menyetujui, coba lagi."})
        end

      true ->
        case reject_correction(correction, user, note) do
          {:ok, _} ->
            Map.merge(base, %{outcome: :rejected, message: "Ditolak beralasan."})

          {:error, :already_reviewed} ->
            Map.merge(base, %{outcome: :already_reviewed, message: "Sudah diproses orang lain."})

          {:error, _other} ->
            Map.merge(base, %{outcome: :failed, message: "Gagal menolak, coba lagi."})
        end
    end
  end

  defp approved_message(%{kind: :published, message: message}),
    do: "Disetujui. " <> message

  defp approved_message(%{kind: :draft_generated, message: message}),
    do: "Disetujui. " <> message

  defp approved_message(_marker), do: "Disetujui, absensi diperbarui."

  @doc """
  Ringkasan antrean koreksi untuk panel dashboard (§7.3, gate
  attendance.view di pemanggil): menunggu, melewati SLA, umur
  terlama (hari).
  """
  def correction_queue_summary(now \\ utc_now()) do
    %{summary: summary} = correction_queue(now: now)
    summary
  end

  @doc """
  Ringkasan mingguan antrean koreksi yang masih menunggu sesudah
  pengingat ketiga (>6 hari) ke pemegang attendance.correct
  (§7.3): hitungan + terlama, tanpa nama di email, dedupe per
  minggu ISO, berhenti saat tidak ada yang menua.
  """
  def send_weekly_correction_summary(today, now \\ utc_now()) do
    stale =
      Repo.all(
        from c in Correction,
          where: c.status == "diajukan",
          order_by: [asc: c.inserted_at]
      )
      |> Enum.filter(&(age_seconds(&1.inserted_at, now) > 6 * 86_400))

    if stale == [] do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      {iso_year, iso_week} = :calendar.iso_week_number(Date.to_erl(today))
      oldest_days = div(age_seconds(hd(stale).inserted_at, now), 86_400)
      waiting = Repo.aggregate(from(c in Correction, where: c.status == "diajukan"), :count)

      body =
        "#{length(stale)} koreksi absensi masih menunggu lebih dari 6 hari " <>
          "(terlama #{oldest_days} hari; total antrean #{waiting}). " <>
          "Buka antrean koreksi untuk memproses massal dari pratinjau dampak."

      Events.notify_permission_holders("attendance.correct", %{
        event_type: "correction_queue_weekly_summary",
        category: "pengingat",
        title: "Ringkasan mingguan antrean koreksi absensi",
        body: body,
        email_body: body,
        path: "/hr/absensi",
        entity_type: nil,
        entity_id: nil,
        dedupe_key: "correction_queue_weekly:#{iso_year}-W#{iso_week}"
      })
    end
  end
end
