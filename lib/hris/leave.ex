defmodule Hris.Leave do
  @moduledoc """
  Context cuti & izin (FR-06) dan saldo/carryover cuti tahunan.

  Aturan yang sudah diputuskan (BRD/SRS v0.3): jatah cuti tahunan
  12 hari/tahun; sisa bisa dibawa ke tahun depan maks 12 hari dan
  hangus lewat 6 bulan tahun berikutnya (dipakai sebelum akhir Juni);
  cuti biasa approval atasan langsung → HR; izin mendadak cukup
  atasan; cuti sakit wajib lampiran surat dokter; selama probation
  (hanya calon Tetap/PKWTT) tidak dapat cuti, jatah mulai setelah
  lulus probation; penolakan di tahap mana pun mengakhiri pengajuan
  dengan alasan.

  Keputusan desain Sprint 5 (bukan keputusan bisnis baru):

  - Status mengikuti pola Sprint 4: `menunggu_atasan → menunggu_hr →
    disetujui | ditolak`, atasan di-snapshot saat pengajuan, tidak
    bisa menyetujui/menolak pengajuan sendiri. Karyawan tanpa atasan
    langsung masuk antrean HR dengan penanda — termasuk izin
    mendadak, yang dalam kasus itu diputuskan HR.
  - Hanya cuti `tahunan` yang memotong saldo; `sakit` dan
    `izin_mendadak` tidak. Pemotongan terjadi saat approval final
    dalam satu transaksi dengan kunci baris saldo; rincian bawaan vs
    jatah tahun berjalan dicatat di pengajuan. Tidak ada alur
    pembatalan (SRS tidak mewajibkan), jadi tidak ada pengembalian
    saldo.
  - Saldo diperiksa saat pengajuan (berdasarkan pemakaian yang sudah
    disetujui) dan diperiksa ulang saat approval final; kekurangan
    saldo ditolak jelas di kedua tahap.
  - Durasi dihitung hari kalender (`leave_days/2`) karena hari kerja
    masih TBD (OI-04); fungsi itu satu-satunya tempat hitungan, jadi
    hitungan hari kerja bisa menggantikannya tanpa migrasi ulang.
    Saldo yang dipotong adalah saldo tahun tanggal mulai cuti.
  - Karyawan Harian: hak cuti masih TBD (OI-09), pengajuan diblokir
    dengan pesan jelas, tidak diasumsikan dapat/tidak dapat. Syarat
    cuti selain probation juga TBD (OI-10): tidak ada pro-rata yang
    dikarang, jatah 12 hari penuh setelah probation.
  - Surat dokter memakai storage yang sama dengan selfie
    (`Hris.Attendance.Storage`, provider OI-13): gambar jpg/png/webp
    atau PDF, maks 5 MB, hanya HR dan karyawan pemilik yang membuka.
  """

  import Ecto.Query, warn: false

  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Employees.Employee
  alias Hris.Leave.{Balance, Request}
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Repo

  @annual_entitlement_days 12
  @max_carryover_days 12
  @attachment_content_types %{
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp",
    "application/pdf" => "pdf"
  }

  def annual_entitlement_days, do: @annual_entitlement_days
  def max_carryover_days, do: @max_carryover_days
  def attachment_content_types, do: Map.keys(@attachment_content_types)
  def attachment_max_bytes, do: Storage.max_bytes()

  @doc """
  Durasi cuti dalam hari. Saat ini hari kalender inklusif karena hari
  kerja masih TBD (OI-04) — ganti isi fungsi ini saja bila hitungan
  hari kerja sudah diputuskan.
  """
  def leave_days(%Date{} = start_date, %Date{} = end_date) do
    Date.diff(end_date, start_date) + 1
  end

  ## Saldo & carryover

  @doc """
  Saldo karyawan untuk `year`, dibuat bila belum ada: jatah 12 hari
  plus carryover dari sisa jatah tahun berjalan tahun sebelumnya
  (maks 12 hari, hangus 30 Juni `year`). Bawaan tahun sebelumnya
  yang tidak terpakai sudah hangus dan tidak dibawa lagi. Tanpa
  baris saldo tahun sebelumnya, carryover 0.

  Karyawan Harian tidak punya saldo selama hak cutinya TBD (OI-09):
  mengembalikan `{:error, :daily_leave_tbd}`.
  """
  def ensure_balance(%Employee{status: "harian"}, _year), do: {:error, :daily_leave_tbd}

  def ensure_balance(%Employee{} = employee, year) when is_integer(year) do
    case Repo.get_by(Balance, employee_id: employee.id, year: year) do
      %Balance{} = balance ->
        {:ok, balance}

      nil ->
        carryover =
          case Repo.get_by(Balance, employee_id: employee.id, year: year - 1) do
            nil -> 0
            previous -> min(@max_carryover_days, Balance.entitlement_remaining(previous))
          end

        %Balance{}
        |> Balance.changeset(%{
          employee_id: employee.id,
          year: year,
          entitlement_days: @annual_entitlement_days,
          carryover_days: carryover,
          carryover_expires_on: if(carryover > 0, do: Date.new!(year, 6, 30))
        })
        |> Repo.insert()
        |> case do
          {:ok, balance} ->
            {:ok, balance}

          {:error, _changeset} ->
            # Balapan dengan proses lain yang membuat baris yang sama.
            {:ok, Repo.get_by!(Balance, employee_id: employee.id, year: year)}
        end
    end
  end

  @doc """
  Ringkasan saldo untuk UI pada `today` (tanggal Jakarta): sisa
  bawaan (0 bila sudah hangus), sisa tahun berjalan, total tersedia,
  dan tanggal hangus bawaan.
  """
  def balance_summary(%Employee{} = employee, today \\ Attendance.jakarta_today()) do
    case ensure_balance(employee, today.year) do
      {:ok, balance} ->
        expired? = Balance.carryover_expired?(balance, today)
        carryover_remaining = if expired?, do: 0, else: Balance.carryover_remaining(balance)
        entitlement_remaining = Balance.entitlement_remaining(balance)

        {:ok,
         %{
           balance: balance,
           year: balance.year,
           entitlement_days: balance.entitlement_days,
           carryover_days: balance.carryover_days,
           carryover_remaining: carryover_remaining,
           carryover_expired?: expired?,
           carryover_expires_on: balance.carryover_expires_on,
           entitlement_remaining: entitlement_remaining,
           total_remaining: carryover_remaining + entitlement_remaining
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Baris saldo cuti semua karyawan aktif untuk laporan (Sprint 11
  FR-09), **baca-saja**: tidak pernah membuat baris saldo (berbeda
  dengan `balance_summary/2` yang memanggil `ensure_balance/2`).

  Karyawan aktif non-Harian tanpa baris saldo tahun `year` tampil
  dengan jatah tahunan penuh, terpakai 0, bawaan dihitung dari sisa
  jatah tahun sebelumnya bila barisnya ada (maks
  #{@max_carryover_days}, pola `ensure_balance/2`), dan
  `balance_created?: false`. Karyawan Harian tampil dengan
  `daily_tbd?: true` dan angka nil (OI-09). Sisa bawaan sesudah
  hangus (lewat 30 Juni `year`, terhadap `today`) = 0.

  Opsi: `:department_id`.
  """
  def list_balance_rows(year, opts \\ []) when is_integer(year) do
    today = Keyword.get(opts, :today, Attendance.jakarta_today())

    employees =
      Employee
      |> where([e], e.active == true)
      |> filter_balance_department(Keyword.get(opts, :department_id))
      |> order_by([e], asc: e.name)
      |> preload([:department])
      |> Repo.all()

    balances =
      Repo.all(
        from b in Balance,
          where: b.year in [^year, ^(year - 1)],
          select: {b.employee_id, b.year, b}
      )
      |> Map.new(fn {employee_id, balance_year, balance} ->
        {{employee_id, balance_year}, balance}
      end)

    Enum.map(employees, fn employee ->
      balance_row(employee, year, today, balances)
    end)
  end

  defp filter_balance_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_balance_department(query, _department_id), do: query

  defp balance_row(%Employee{status: "harian"} = employee, year, _today, _balances) do
    %{
      employee: employee,
      year: year,
      daily_tbd?: true,
      balance_created?: false,
      entitlement_days: nil,
      carryover_days: nil,
      carryover_used_days: nil,
      carryover_remaining: nil,
      carryover_expires_on: nil,
      used_days: nil,
      entitlement_remaining: nil,
      total_remaining: nil
    }
  end

  defp balance_row(employee, year, today, balances) do
    case Map.get(balances, {employee.id, year}) do
      %Balance{} = balance ->
        expired? = Balance.carryover_expired?(balance, today)
        carryover_remaining = if expired?, do: 0, else: Balance.carryover_remaining(balance)
        entitlement_remaining = Balance.entitlement_remaining(balance)

        %{
          employee: employee,
          year: year,
          daily_tbd?: false,
          balance_created?: true,
          entitlement_days: balance.entitlement_days,
          carryover_days: balance.carryover_days,
          carryover_used_days: balance.carryover_used_days,
          carryover_remaining: carryover_remaining,
          carryover_expires_on: balance.carryover_expires_on,
          used_days: balance.used_days,
          entitlement_remaining: entitlement_remaining,
          total_remaining: carryover_remaining + entitlement_remaining
        }

      nil ->
        carryover =
          case Map.get(balances, {employee.id, year - 1}) do
            nil -> 0
            previous -> min(@max_carryover_days, Balance.entitlement_remaining(previous))
          end

        expires_on = if carryover > 0, do: Date.new!(year, 6, 30)
        expired? = expires_on != nil and Date.compare(today, expires_on) == :gt
        carryover_remaining = if expired?, do: 0, else: carryover

        %{
          employee: employee,
          year: year,
          daily_tbd?: false,
          balance_created?: false,
          entitlement_days: @annual_entitlement_days,
          carryover_days: carryover,
          carryover_used_days: 0,
          carryover_remaining: carryover_remaining,
          carryover_expires_on: expires_on,
          used_days: 0,
          entitlement_remaining: @annual_entitlement_days,
          total_remaining: carryover_remaining + @annual_entitlement_days
        }
    end
  end

  @doc """
  Buat saldo tahun `year` untuk semua karyawan aktif non-Harian yang
  belum punya (dipakai job rollover awal tahun). Mengembalikan
  jumlah baris yang dibuat.
  """
  def rollover_year(year) when is_integer(year) do
    employees =
      Repo.all(
        from e in Employee,
          where: e.active == true and e.status != "harian",
          select: e
      )

    Enum.count(employees, fn employee ->
      existed? =
        Repo.exists?(from b in Balance, where: b.employee_id == ^employee.id and b.year == ^year)

      {:ok, _balance} = ensure_balance(employee, year)
      not existed?
    end)
  end

  @doc """
  Hitung bawaan yang hangus per `today` (untuk job kedaluwarsa awal
  Juli): total hari bawaan tahun ini yang tidak terpakai dan sudah
  lewat tanggal hangus. Kedaluwarsa ditegakkan dari tanggal di
  hitungan saldo, job ini memastikan baris saldo tahun berjalan ada
  dan melaporkan jumlah yang hangus. Mengembalikan
  `%{employees: n, expired_days: total}`.
  """
  def expire_carryover(today \\ Attendance.jakarta_today()) do
    _created = rollover_year(today.year)

    balances =
      Repo.all(
        from b in Balance,
          where: b.year == ^today.year and not is_nil(b.carryover_expires_on)
      )

    expired =
      Enum.filter(balances, &Balance.carryover_expired?(&1, today))

    %{
      employees: length(expired),
      expired_days: Enum.sum(Enum.map(expired, &Balance.carryover_remaining/1))
    }
  end

  # Rincian pemotongan cuti tahunan `start_date`..`end_date` dari
  # `balance`: hari sampai tanggal hangus bawaan memakai bawaan
  # lebih dulu, sisanya jatah tahun berjalan.
  # {:ok, %{carryover: n, entitlement: m}} | {:error, :insufficient_balance}
  defp deduction_plan(%Balance{} = balance, %Date{} = start_date, %Date{} = end_date) do
    total_days = leave_days(start_date, end_date)

    carryover_usable_days =
      case balance.carryover_expires_on do
        nil ->
          0

        expires_on ->
          if Date.compare(start_date, expires_on) == :gt do
            0
          else
            leave_days(start_date, Enum.min([end_date, expires_on], Date))
          end
      end

    carryover_used = min(Balance.carryover_remaining(balance), carryover_usable_days)
    entitlement_used = total_days - carryover_used

    if entitlement_used <= Balance.entitlement_remaining(balance) do
      {:ok, %{carryover: carryover_used, entitlement: entitlement_used}}
    else
      {:error, :insufficient_balance}
    end
  end

  ## Pengajuan

  @doc """
  Buat pengajuan cuti/izin untuk `employee`.

  `attrs`: `:leave_type` (`tahunan`/`sakit`/`izin_mendadak`),
  `:start_date`, `:end_date`, `:reason`, dan untuk sakit
  `:attachment` — `%{binary, content_type}` surat dokter wajib
  (jpg/png/webp/pdf, maks 5 MB).

  Ditolak jelas bila: karyawan Harian (`:daily_leave_tbd`, OI-09),
  masih probation (`:in_probation`), sakit tanpa surat dokter
  (`:doctor_note_required` / tipe / ukuran), saldo tahunan tidak
  cukup (`:insufficient_balance`), atau tanggal tumpang tindih
  pengajuan lain yang belum ditolak (`:overlap`, ditegakkan juga
  exclusion constraint database).
  """
  def create_request(%Employee{} = employee, attrs, today \\ Attendance.jakarta_today()) do
    leave_type = Map.get(attrs, :leave_type)
    start_date = Map.get(attrs, :start_date)
    end_date = Map.get(attrs, :end_date)
    attachment = Map.get(attrs, :attachment)

    with :ok <- ensure_not_daily(employee),
         :ok <- ensure_not_probation(employee, today),
         :ok <- validate_attachment(leave_type, attachment),
         {:ok, days} <- validate_dates(start_date, end_date),
         :ok <- ensure_balance_for_submission(employee, leave_type, start_date, end_date),
         :ok <- ensure_no_overlap(employee.id, start_date, end_date) do
      insert_request(employee, attrs, days, attachment)
    end
  end

  defp ensure_not_daily(%Employee{status: "harian"}), do: {:error, :daily_leave_tbd}
  defp ensure_not_daily(%Employee{}), do: :ok

  defp ensure_not_probation(employee, today) do
    if Employee.in_probation?(employee, today) do
      {:error, :in_probation}
    else
      :ok
    end
  end

  defp validate_dates(%Date{} = start_date, %Date{} = end_date) do
    if Date.compare(end_date, start_date) == :lt do
      {:error, :invalid_dates}
    else
      {:ok, leave_days(start_date, end_date)}
    end
  end

  defp validate_dates(_start_date, _end_date), do: {:error, :invalid_dates}

  defp ensure_balance_for_submission(_employee, leave_type, _start_date, _end_date)
       when leave_type != "tahunan",
       do: :ok

  defp ensure_balance_for_submission(employee, "tahunan", start_date, end_date) do
    with {:ok, balance} <- ensure_balance(employee, start_date.year),
         {:ok, _plan} <- deduction_plan(balance, start_date, end_date) do
      :ok
    end
  end

  defp ensure_no_overlap(employee_id, start_date, end_date) do
    overlaps? =
      Repo.exists?(
        from r in Request,
          where:
            r.employee_id == ^employee_id and r.status != "ditolak" and
              r.start_date <= ^end_date and r.end_date >= ^start_date
      )

    if overlaps?, do: {:error, :overlap}, else: :ok
  end

  defp insert_request(employee, attrs, days, attachment) do
    status = if employee.supervisor_id, do: "menunggu_atasan", else: "menunggu_hr"

    with {:ok, attachment_key} <- store_attachment(employee, attrs, attachment) do
      changeset =
        Request.changeset(%Request{}, %{
          employee_id: employee.id,
          supervisor_id: employee.supervisor_id,
          leave_type: Map.get(attrs, :leave_type),
          start_date: Map.get(attrs, :start_date),
          end_date: Map.get(attrs, :end_date),
          days: days,
          reason: Map.get(attrs, :reason),
          attachment_key: attachment_key,
          attachment_content_type: attachment && attachment.content_type,
          status: status
        })

      # Sprint 12 FR-10 (C1-C4): pengajuan + notifikasi antrean
      # satu transaksi; broadcast sesudah commit.
      result =
        Notifications.transact(fn ->
          case Repo.insert(changeset) do
            {:ok, request} ->
              _ = Events.leave_created(request)
              {:ok, preload_request(request)}

            {:error, changeset} ->
              {:error, changeset}
          end
        end)

      case result do
        {:ok, request} ->
          {:ok, request}

        {:error, changeset} ->
          # Jangan tinggalkan lampiran yatim bila insert gagal.
          if attachment_key, do: Storage.delete(attachment_key)
          {:error, changeset}
      end
    end
  end

  defp validate_attachment("sakit", nil), do: {:error, :doctor_note_required}

  defp validate_attachment("sakit", %{binary: binary, content_type: content_type}) do
    cond do
      not is_binary(binary) or byte_size(binary) == 0 -> {:error, :doctor_note_required}
      content_type not in attachment_content_types() -> {:error, :doctor_note_invalid_type}
      byte_size(binary) > attachment_max_bytes() -> {:error, :doctor_note_too_large}
      true -> :ok
    end
  end

  defp validate_attachment("sakit", _other), do: {:error, :doctor_note_required}
  defp validate_attachment(_leave_type, _attachment), do: :ok

  defp store_attachment(_employee, _attrs, nil), do: {:ok, nil}

  defp store_attachment(employee, attrs, %{binary: binary, content_type: content_type}) do
    ext = Map.get(@attachment_content_types, content_type, "bin")
    unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    date = Map.get(attrs, :start_date) || Attendance.jakarta_today()
    key = "doctor-notes/#{employee.id}/#{Date.to_iso8601(date)}/#{unique}.#{ext}"

    case Storage.put(key, binary, content_type) do
      :ok -> {:ok, key}
      {:error, reason} -> {:error, {:attachment_storage_failed, reason}}
    end
  end

  def change_request(%Request{} = request, attrs \\ %{}) do
    Request.changeset(request, attrs)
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
    |> order_by([r], desc: r.start_date, desc: r.id)
    |> Repo.all()
  end

  @doc """
  Antrean tahap 1: pengajuan bawahan langsung `supervisor_employee_id`
  yang menunggu atasan (termasuk izin mendadak, yang keputusannya
  final di tahap ini).
  """
  def list_supervisor_queue(supervisor_employee_id) do
    base_query()
    |> where([r], r.supervisor_id == ^supervisor_employee_id and r.status == "menunggu_atasan")
    |> order_by([r], asc: r.start_date, asc: r.id)
    |> Repo.all()
  end

  @doc "Antrean tahap 2 HR: pengajuan menunggu HR (termasuk tanpa atasan), terlama dulu."
  def list_hr_queue do
    base_query()
    |> where([r], r.status == "menunggu_hr")
    |> order_by([r], asc: r.start_date, asc: r.id)
    |> Repo.all()
  end

  @doc """
  Riwayat semua pengajuan untuk HR dengan filter opsional:
  `:status`, `:leave_type`, `:department_id`, rentang
  `:date_from`/`:date_to` semantik tumpang tindih periode
  (Sprint 11 export).
  """
  def list_requests(opts \\ []) do
    base_query()
    |> filter_status(Keyword.get(opts, :status))
    |> filter_leave_type(Keyword.get(opts, :leave_type))
    |> filter_department(Keyword.get(opts, :department_id))
    |> filter_date_range(Keyword.get(opts, :date_from), Keyword.get(opts, :date_to))
    |> order_by([r], desc: r.start_date, desc: r.id)
    |> Repo.all()
  end

  defp filter_status(query, status)
       when status in ~w(menunggu_atasan menunggu_hr disetujui ditolak) do
    where(query, [r], r.status == ^status)
  end

  defp filter_status(query, _status), do: query

  defp filter_leave_type(query, leave_type) when leave_type in ~w(tahunan sakit izin_mendadak) do
    where(query, [r], r.leave_type == ^leave_type)
  end

  defp filter_leave_type(query, _leave_type), do: query

  defp filter_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [_r, e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_department(query, _department_id), do: query

  defp filter_date_range(query, %Date{} = from, %Date{} = to) do
    where(query, [r], r.start_date <= ^to and r.end_date >= ^from)
  end

  defp filter_date_range(query, %Date{} = from, _to),
    do: where(query, [r], r.end_date >= ^from)

  defp filter_date_range(query, _from, %Date{} = to),
    do: where(query, [r], r.start_date <= ^to)

  defp filter_date_range(query, _from, _to), do: query

  ## Approval tahap 1 (atasan langsung)

  @doc """
  Atasan menyetujui pengajuan tahap 1. Cuti tahunan/sakit lanjut ke
  `menunggu_hr`; izin mendadak langsung `disetujui` (cukup atasan,
  SRS §4.3) tanpa memotong saldo.

  Hanya atasan snapshot pengajuan yang akunnya `user`; menyetujui
  pengajuan sendiri ditolak.
  """
  def approve_supervisor(%Request{} = request, %Employee{} = supervisor_employee, user) do
    with :ok <- ensure_stage(request, "menunggu_atasan"),
         :ok <- ensure_supervisor_actor(request, supervisor_employee, user) do
      status = if request.leave_type == "izin_mendadak", do: "disetujui", else: "menunggu_hr"

      Notifications.transact(fn ->
        with {:ok, updated} <-
               request
               |> Request.changeset(%{
                 status: status,
                 supervisor_decided_by_id: user.id,
                 supervisor_decided_at: Attendance.utc_now()
               })
               |> Repo.update() do
          _ = Events.leave_supervisor_approved(updated, user.id)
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
          _ = Events.leave_supervisor_rejected(updated, user.id)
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

  ## Approval tahap 2 (HR) / final tanpa atasan

  @doc """
  HR menyetujui pengajuan tahap 2 → `disetujui`.

  Butuh izin tahap HR (Sprint 10); menyetujui pengajuan sendiri ditolak (butuh HR
  lain). Untuk cuti tahunan, saldo dipotong dalam transaksi yang
  sama (baris saldo dikunci, diperiksa ulang): bawaan lebih dulu
  untuk hari sampai tanggal hangus, sisanya jatah tahun berjalan.
  Saldo tidak cukup → `{:error, :insufficient_balance}` dan
  pengajuan tetap menunggu HR. Izin mendadak tanpa atasan juga
  diputuskan di sini, dengan penanda tanpa atasan.
  """
  def approve_hr(%Request{} = request, hr_user) do
    with :ok <- ensure_stage(request, "menunggu_hr"),
         :ok <- ensure_hr_actor(request, hr_user) do
      # Sprint 12 FR-10 (C8): potong saldo + keputusan + notifikasi
      # pemohon satu transaksi; broadcast sesudah commit.
      Notifications.transact(fn ->
        case deduct_balance(request) do
          {:ok, deduction} ->
            request
            |> Request.changeset(%{
              status: "disetujui",
              hr_decided_by_id: hr_user.id,
              hr_decided_at: Attendance.utc_now(),
              carryover_days_used: deduction.carryover,
              entitlement_days_used: deduction.entitlement
            })
            |> Repo.update()
            |> case do
              {:ok, updated} ->
                _ = Events.leave_hr_approved(updated, hr_user.id)
                {:ok, preload_request(updated)}

              {:error, changeset} ->
                {:error, changeset}
            end

          {:error, reason} ->
            {:error, reason}
        end
      end)
    end
  end

  # Sakit/izin mendadak tidak memotong saldo tahunan.
  defp deduct_balance(%Request{leave_type: leave_type}) when leave_type != "tahunan" do
    {:ok, %{carryover: 0, entitlement: 0}}
  end

  defp deduct_balance(%Request{} = request) do
    employee = Repo.get!(Employee, request.employee_id)

    with {:ok, balance} <- ensure_balance(employee, request.start_date.year) do
      # Kunci baris saldo supaya dua approval bersamaan tidak
      # memotong saldo yang sama dua kali.
      balance =
        Repo.one!(from b in Balance, where: b.id == ^balance.id, lock: "FOR UPDATE")

      case deduction_plan(balance, request.start_date, request.end_date) do
        {:ok, plan} ->
          {:ok, _balance} =
            balance
            |> Balance.changeset(%{
              carryover_used_days: balance.carryover_used_days + plan.carryover,
              used_days: balance.used_days + plan.entitlement
            })
            |> Repo.update()

          {:ok, plan}

        {:error, reason} ->
          {:error, reason}
      end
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
          _ = Events.leave_hr_rejected(updated, hr_user.id)
          {:ok, preload_request(updated)}
        end
      end)
    end
  end

  defp ensure_hr_actor(request, hr_user) do
    employee = Repo.get(Employee, request.employee_id)
    actor_employee = Repo.get_by(Employee, user_id: hr_user.id)

    cond do
      not Hris.Authorization.can?(hr_user, "leave.approve_hr") -> {:error, :unauthorized}
      employee && employee.user_id == hr_user.id -> {:error, :cannot_approve_own}
      actor_employee && actor_employee.id == request.employee_id -> {:error, :cannot_approve_own}
      true -> :ok
    end
  end

  defp ensure_stage(%Request{status: status}, status), do: :ok
  defp ensure_stage(%Request{}, _expected), do: {:error, :invalid_status}

  defp ensure_reason(reason) when is_binary(reason) do
    if String.trim(reason) == "", do: {:error, :rejection_reason_required}, else: :ok
  end

  defp ensure_reason(_reason), do: {:error, :rejection_reason_required}
end
