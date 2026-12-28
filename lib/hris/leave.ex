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
  alias Hris.Leave.{Balance, Request, RequestHistory, TypeConfig, TypeConfigHistory}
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

  # Default cuti khusus FR-21 §3.1 (seed idempoten; HR bisa ubah di
  # konfigurasi, pengajuan lama memakai snapshot). Melahirkan 90 hari
  # = UU 13/2003 Pasal 82 (1,5 + 1,5 bulan). Perpanjangan + tahap
  # upah UU 4/2024 (UU KIA) ditandai [konfirmasi HR/ahli] di UI.
  @special_defaults %{
    "melahirkan" => %{
      max_days: 90,
      paid: true,
      evidence_required: true,
      approval_flow: "atasan_hr"
    },
    "keguguran" => %{
      max_days: 45,
      paid: true,
      evidence_required: true,
      approval_flow: "atasan_hr"
    },
    "pendampingan_persalinan" => %{
      max_days: 2,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_saja"
    },
    "pendampingan_keguguran" => %{
      max_days: 2,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_saja"
    },
    "menikah" => %{max_days: 3, paid: true, evidence_required: false, approval_flow: "atasan_hr"},
    "menikahkan_anak" => %{
      max_days: 2,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_hr"
    },
    "mengkhitankan_anak" => %{
      max_days: 2,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_hr"
    },
    "membaptiskan_anak" => %{
      max_days: 2,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_hr"
    },
    "berduka_keluarga_inti" => %{
      max_days: 2,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_saja"
    },
    "berduka_serumah" => %{
      max_days: 1,
      paid: true,
      evidence_required: false,
      approval_flow: "atasan_saja"
    }
  }

  @legal_references %{
    "melahirkan" =>
      "UU 13/2003 Pasal 82: istirahat 1,5 bulan sebelum + 1,5 bulan sesudah melahirkan (default 90 hari kalender). Perpanjangan s.d. 3 bulan berikutnya + tahap upah UU 4/2024 (UU KIA) [konfirmasi HR/ahli].",
    "keguguran" =>
      "UU 13/2003 Pasal 82 ayat (2): istirahat 1,5 bulan (default 45 hari kalender) atau sesuai surat keterangan dokter/bidan.",
    "pendampingan_persalinan" =>
      "UU 13/2003 Pasal 93 ayat (4) huruf e: 2 hari; tambahan s.d. 3 hari berikutnya bila disepakati [konfirmasi HR/ahli untuk dasar UU 4/2024 Pasal 6].",
    "pendampingan_keguguran" =>
      "UU 13/2003 Pasal 93 ayat (4) huruf e: 2 hari [konfirmasi HR/ahli untuk dasar UU 4/2024 Pasal 6].",
    "menikah" => "UU 13/2003 Pasal 93 ayat (4) huruf a: 3 hari, upah tetap dibayar.",
    "menikahkan_anak" => "UU 13/2003 Pasal 93 ayat (4) huruf b: 2 hari, upah tetap dibayar.",
    "mengkhitankan_anak" => "UU 13/2003 Pasal 93 ayat (4) huruf c: 2 hari, upah tetap dibayar.",
    "membaptiskan_anak" => "UU 13/2003 Pasal 93 ayat (4) huruf d: 2 hari, upah tetap dibayar.",
    "berduka_keluarga_inti" =>
      "UU 13/2003 Pasal 93 ayat (4) huruf f: 2 hari, upah tetap dibayar.",
    "berduka_serumah" => "UU 13/2003 Pasal 93 ayat (4) huruf g: 1 hari, upah tetap dibayar."
  }

  # Jenis yang boleh diajukan sesudah kejadian (backdate maks 7 hari).
  @backdate_types ~w(berduka_keluarga_inti berduka_serumah pendampingan_persalinan pendampingan_keguguran)
  @backdate_max_days 7
  # Tahap upah perpanjangan melahirkan [konfirmasi HR/ahli UU KIA].
  @extension_pay_stages [100, 100, 75, 75]

  def special_defaults, do: @special_defaults
  def legal_reference(leave_type), do: Map.get(@legal_references, leave_type)
  def extension_pay_stages, do: @extension_pay_stages
  def backdate_max_days, do: @backdate_max_days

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

  `attrs`: `:leave_type`, `:start_date`, `:end_date`, `:reason`,
  `:attachment` (`%{binary, content_type}`), khusus pendampingan
  persalinan `:agreed_extra_days` (0–3) + `:agreement_note`, dan
  `:created_by_id` bila dicatat HR atas nama.

  Jenis lama: Harian diblokir (`:daily_leave_tbd`, OI-09), probation
  diblokir (`:in_probation`), sakit wajib surat dokter, tahunan
  memotong saldo. Jenis khusus FR-21: probation/Harian TIDAK
  terblokir, tidak memotong saldo, durasi melebihi konfigurasi
  ditolak (`{:duration_exceeds_default, max}`) kecuali tambahan
  pendampingan persalinan yang disepakati; bukti wajib di depan
  untuk melahirkan/keguguran (`:evidence_required`), jenis lain
  boleh menyusul; berduka/pendampingan boleh backdate maks
  #{@backdate_max_days} hari (`submitted_late`).
  """
  def create_request(%Employee{} = employee, attrs, today \\ Attendance.jakarta_today()) do
    leave_type = Map.get(attrs, :leave_type)

    if Request.special?(leave_type) do
      create_special_request(employee, attrs, today)
    else
      start_date = Map.get(attrs, :start_date)
      end_date = Map.get(attrs, :end_date)
      attachment = Map.get(attrs, :attachment)

      with :ok <- ensure_not_daily(employee),
           :ok <- ensure_not_probation(employee, today),
           :ok <- validate_attachment(leave_type, attachment),
           {:ok, days} <- validate_dates(start_date, end_date),
           :ok <- ensure_balance_for_submission(employee, leave_type, start_date, end_date),
           :ok <- ensure_no_overlap(employee.id, start_date, end_date) do
        insert_request(employee, attrs, days, attachment, %{})
      end
    end
  end

  defp create_special_request(employee, attrs, today) do
    leave_type = Map.get(attrs, :leave_type)
    start_date = Map.get(attrs, :start_date)
    end_date = Map.get(attrs, :end_date)
    attachment = Map.get(attrs, :attachment)
    agreed_extra = Map.get(attrs, :agreed_extra_days) || 0

    with {:ok, config} <- fetch_active_config(leave_type),
         :ok <- validate_evidence_attachment(attachment),
         :ok <- ensure_evidence_present(config, attachment),
         {:ok, days} <- validate_dates(start_date, end_date),
         :ok <- validate_special_duration(config, days, agreed_extra, attrs),
         {:ok, submitted_late} <- validate_backdate(leave_type, start_date, today),
         :ok <- ensure_no_overlap(employee.id, start_date, end_date) do
      extra = %{
        config_snapshot:
          TypeConfig.snapshot(config, %{
            "legal_reference" => legal_reference(leave_type),
            "agreement_note" => Map.get(attrs, :agreement_note),
            "extension" => false
          }),
        evidence_status: if(attachment, do: "lengkap", else: "menyusul"),
        pay_stage: initial_pay_stage(leave_type),
        submitted_late: submitted_late,
        agreed_extra_days: agreed_extra,
        created_by_id: Map.get(attrs, :created_by_id)
      }

      insert_request(employee, attrs, days, attachment, extra)
    end
  end

  defp initial_pay_stage("melahirkan"),
    do: %{"stages" => [100, 100, 100], "basis" => "UU 13/2003 Pasal 82 (90 hari)"}

  defp initial_pay_stage("keguguran"),
    do: %{"stages" => [100], "basis" => "UU 13/2003 Pasal 82 ayat (2)"}

  defp initial_pay_stage(_leave_type), do: %{}

  defp validate_special_duration(config, days, agreed_extra, attrs) do
    cond do
      not is_integer(agreed_extra) or agreed_extra < 0 or agreed_extra > 3 ->
        {:error, :invalid_agreed_extra_days}

      agreed_extra > 0 and config.leave_type != "pendampingan_persalinan" ->
        {:error, :agreed_extra_not_allowed}

      agreed_extra > 0 and
          (is_nil(Map.get(attrs, :agreement_note)) or
             String.trim(to_string(Map.get(attrs, :agreement_note))) == "") ->
        {:error, :agreement_note_required}

      days > config.max_days + agreed_extra ->
        {:error, {:duration_exceeds_default, config.max_days + agreed_extra}}

      true ->
        :ok
    end
  end

  defp validate_backdate(leave_type, %Date{} = start_date, %Date{} = today) do
    cond do
      Date.compare(start_date, today) != :lt ->
        {:ok, false}

      leave_type in @backdate_types and Date.diff(today, start_date) <= @backdate_max_days ->
        {:ok, true}

      leave_type in @backdate_types ->
        {:error, :submitted_too_late}

      true ->
        {:error, :backdate_not_allowed}
    end
  end

  defp validate_backdate(_leave_type, _start_date, _today), do: {:error, :invalid_dates}

  defp ensure_evidence_present(%TypeConfig{evidence_required: true}, nil),
    do: {:error, :evidence_required}

  defp ensure_evidence_present(_config, _attachment), do: :ok

  defp validate_evidence_attachment(nil), do: :ok

  defp validate_evidence_attachment(%{binary: binary, content_type: content_type}) do
    cond do
      not is_binary(binary) or byte_size(binary) == 0 -> {:error, :evidence_required}
      content_type not in attachment_content_types() -> {:error, :evidence_invalid_type}
      byte_size(binary) > attachment_max_bytes() -> {:error, :evidence_too_large}
      true -> :ok
    end
  end

  defp validate_evidence_attachment(_other), do: {:error, :evidence_required}

  @doc """
  HR mencatat cuti khusus atas nama karyawan (FR-21 §3.3, pola K3):
  butuh `leave.approve_hr`; persetujuan tetap tidak bisa oleh
  karyawan pemilik sendiri. Tercatat `created_by_id` + riwayat.
  """
  def create_request_on_behalf(
        hr_user,
        %Employee{} = employee,
        attrs,
        today \\ Attendance.jakarta_today()
      ) do
    cond do
      not Hris.Authorization.can?(hr_user, "leave.approve_hr") ->
        {:error, :unauthorized}

      not Request.special?(Map.get(attrs, :leave_type)) ->
        {:error, :only_special_on_behalf}

      true ->
        create_request(employee, Map.put(attrs, :created_by_id, hr_user.id), today)
    end
  end

  @doc """
  Perpanjangan melahirkan/keguguran dari pengajuan asal yang
  disetujui (FR-21 §3.3): tertaut `parent_request_id`, wajib surat
  keterangan dokter, persetujuan HR langsung. Melahirkan total maks
  180 hari (90 + perpanjangan s.d. 3 bulan [konfirmasi HR/ahli UU
  KIA]); tahap upah perpanjangan #{inspect(@extension_pay_stages)}%
  [konfirmasi HR/ahli]. Tanpa surat dokter ditolak.
  """
  def create_extension(%Request{} = parent, attrs, today \\ Attendance.jakarta_today()) do
    start_date = Map.get(attrs, :start_date)
    end_date = Map.get(attrs, :end_date)
    attachment = Map.get(attrs, :attachment)
    employee = Repo.get!(Employee, parent.employee_id)

    with :ok <- ensure_extension_parent(parent),
         :ok <- validate_evidence_attachment(attachment),
         :ok <- ensure_extension_evidence(attachment),
         {:ok, days} <- validate_dates(start_date, end_date),
         :ok <- ensure_extension_dates(parent, start_date),
         :ok <- ensure_extension_total(parent, days),
         :ok <- ensure_no_overlap(employee.id, start_date, end_date) do
      config = get_type_config(parent.leave_type)

      extra = %{
        config_snapshot:
          TypeConfig.snapshot(config, %{
            "legal_reference" => legal_reference(parent.leave_type),
            "extension" => true,
            "parent_request_id" => parent.id
          }),
        evidence_status: "lengkap",
        pay_stage:
          if(parent.leave_type == "melahirkan",
            do: %{
              "stages" => @extension_pay_stages,
              "basis" => "Perpanjangan UU 4/2024 (UU KIA) [konfirmasi HR/ahli]"
            },
            else: %{"stages" => [100], "basis" => "Perpanjangan ber-surat dokter"}
          ),
        submitted_late: false,
        agreed_extra_days: 0,
        parent_request_id: parent.id,
        created_by_id: Map.get(attrs, :created_by_id),
        force_status: "menunggu_hr"
      }

      attrs =
        attrs
        |> Map.put(:leave_type, parent.leave_type)
        |> Map.put_new(:reason, "Perpanjangan #{Request.leave_type_label(parent.leave_type)}")

      _ = today
      insert_request(employee, attrs, days, attachment, extra)
    end
  end

  defp ensure_extension_parent(%Request{leave_type: type, status: "disetujui"})
       when type in ["melahirkan", "keguguran"],
       do: :ok

  defp ensure_extension_parent(_parent), do: {:error, :extension_parent_invalid}

  defp ensure_extension_evidence(nil), do: {:error, :evidence_required}
  defp ensure_extension_evidence(_attachment), do: :ok

  defp ensure_extension_dates(parent, %Date{} = start_date) do
    if Date.compare(start_date, parent.end_date) == :gt do
      :ok
    else
      {:error, :extension_must_follow_parent}
    end
  end

  defp ensure_extension_dates(_parent, _start_date), do: {:error, :invalid_dates}

  defp ensure_extension_total(%Request{leave_type: "melahirkan"} = parent, days) do
    if parent.days + days <= 180, do: :ok, else: {:error, {:duration_exceeds_default, 180}}
  end

  defp ensure_extension_total(_parent, _days), do: :ok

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

  defp ensure_no_overlap(employee_id, start_date, end_date, exclude_id \\ nil) do
    query =
      from r in Request,
        where:
          r.employee_id == ^employee_id and r.status not in ["ditolak", "dibatalkan"] and
            r.start_date <= ^end_date and r.end_date >= ^start_date

    query = if exclude_id, do: where(query, [r], r.id != ^exclude_id), else: query

    if Repo.exists?(query), do: {:error, :overlap}, else: :ok
  end

  defp insert_request(employee, attrs, days, attachment, extra) do
    status =
      Map.get(extra, :force_status) ||
        if(employee.supervisor_id, do: "menunggu_atasan", else: "menunggu_hr")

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
          status: status,
          config_snapshot: Map.get(extra, :config_snapshot, %{}),
          evidence_status:
            Map.get(
              extra,
              :evidence_status,
              if(attachment_key, do: "lengkap", else: "tidak_wajib")
            ),
          parent_request_id: Map.get(extra, :parent_request_id),
          pay_stage: Map.get(extra, :pay_stage, %{}),
          submitted_late: Map.get(extra, :submitted_late, false),
          agreed_extra_days: Map.get(extra, :agreed_extra_days, 0),
          created_by_id: Map.get(extra, :created_by_id)
        })

      result =
        Notifications.transact(fn ->
          case Repo.insert(changeset) do
            {:ok, request} ->
              insert_history!(
                request,
                Map.get(extra, :created_by_id),
                "dibuat",
                history_detail(request)
              )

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
          if attachment_key, do: Storage.delete(attachment_key)
          {:error, changeset}
      end
    end
  end

  defp history_detail(request) do
    cond do
      request.parent_request_id -> "Perpanjangan dari pengajuan ##{request.parent_request_id}"
      request.created_by_id -> "Dicatat HR atas nama karyawan"
      request.submitted_late -> "Diajukan sesudah kejadian"
      true -> nil
    end
  end

  defp insert_history!(request, actor_id, action, detail \\ nil) do
    {:ok, _history} =
      %RequestHistory{}
      |> RequestHistory.changeset(%{
        leave_request_id: request.id,
        action: action,
        detail: detail,
        actor_id: actor_id
      })
      |> Repo.insert()

    :ok
  end

  @doc "Riwayat pengajuan (terbaru dulu) untuk HR/pemilik."
  def list_history(request_id) do
    Repo.all(
      from h in RequestHistory,
        where: h.leave_request_id == ^request_id,
        order_by: [desc: h.inserted_at, desc: h.id],
        preload: [:actor]
    )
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
       when status in ~w(menunggu_atasan menunggu_hr disetujui ditolak dibatalkan) do
    where(query, [r], r.status == ^status)
  end

  defp filter_status(query, _status), do: query

  defp filter_leave_type(query, "khusus") do
    where(query, [r], r.leave_type in ^Request.special_types())
  end

  defp filter_leave_type(query, leave_type)
       when leave_type in ~w(tahunan sakit izin_mendadak melahirkan keguguran
                            pendampingan_persalinan pendampingan_keguguran menikah
                            menikahkan_anak mengkhitankan_anak membaptiskan_anak
                            berduka_keluarga_inti berduka_serumah) do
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
      status = if Events.supervisor_final?(request), do: "disetujui", else: "menunggu_hr"

      Notifications.transact(fn ->
        with {:ok, updated} <-
               request
               |> Request.changeset(%{
                 status: status,
                 supervisor_decided_by_id: user.id,
                 supervisor_decided_at: Attendance.utc_now()
               })
               |> Repo.update() do
          insert_history!(updated, user.id, "disetujui_atasan")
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
          insert_history!(updated, user.id, "ditolak_atasan", updated.rejection_reason)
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
                insert_history!(updated, hr_user.id, "disetujui_hr")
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
          insert_history!(updated, hr_user.id, "ditolak_hr", updated.rejection_reason)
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
  ## Konfigurasi cuti khusus (FR-21 §3.2)

  @doc """
  Seed konfigurasi default §3.1 idempoten: hanya menyisipkan jenis
  yang belum ada, tidak menimpa yang sudah diubah HR. Dipanggil
  migrasi, seeds, dan release bootstrap.
  """
  def seed_default_configs! do
    today = Attendance.jakarta_today()

    Enum.each(@special_defaults, fn {leave_type, defaults} ->
      %TypeConfig{}
      |> TypeConfig.changeset(
        Map.merge(defaults, %{leave_type: leave_type, effective_from: today, active: true})
      )
      |> Repo.insert(on_conflict: :nothing, conflict_target: :leave_type)
    end)

    list_type_configs()
  end

  @doc "Semua konfigurasi cuti khusus urut jenis default (seed bila kosong)."
  def list_type_configs do
    configs = Repo.all(from c in TypeConfig, preload: [:updated_by])
    by_type = Map.new(configs, &{&1.leave_type, &1})

    if map_size(by_type) < map_size(@special_defaults) do
      seed_default_configs!()
    else
      Enum.map(Request.special_types(), &Map.fetch!(by_type, &1))
    end
  end

  def get_type_config(leave_type) do
    case Repo.get_by(TypeConfig, leave_type: leave_type) do
      %TypeConfig{} = config ->
        config

      nil ->
        seed_default_configs!()
        Repo.get_by!(TypeConfig, leave_type: leave_type)
    end
  end

  defp fetch_active_config(leave_type) do
    config = get_type_config(leave_type)
    if config.active, do: {:ok, config}, else: {:error, :leave_type_inactive}
  end

  @doc """
  Ubah konfigurasi satu jenis (HR `leave.approve_hr`, alasan wajib,
  riwayat). Hanya berlaku pengajuan baru. Durasi di bawah default
  aturan tidak diblokir tetapi ditandai peringatan di layar dan
  teraudit di riwayat.
  """
  def update_type_config(hr_user, leave_type, attrs, reason) do
    cond do
      not Hris.Authorization.can?(hr_user, "leave.approve_hr") ->
        {:error, :unauthorized}

      is_nil(reason) or String.trim(to_string(reason)) == "" ->
        {:error, :change_reason_required}

      leave_type not in Request.special_types() ->
        {:error, :unknown_leave_type}

      true ->
        config = get_type_config(leave_type)
        old_values = TypeConfig.snapshot(config)

        changeset =
          TypeConfig.changeset(
            config,
            attrs
            |> Map.take([:max_days, :paid, :evidence_required, :approval_flow, :active])
            |> Map.merge(%{
              effective_from: Attendance.jakarta_today(),
              updated_by_id: hr_user.id,
              change_reason: String.trim(reason)
            })
          )

        Notifications.transact(fn ->
          with {:ok, updated} <- Repo.update(changeset) do
            {:ok, _history} =
              %TypeConfigHistory{}
              |> TypeConfigHistory.changeset(%{
                leave_type: leave_type,
                old_values: old_values,
                new_values: TypeConfig.snapshot(updated),
                reason: String.trim(reason),
                actor_id: hr_user.id
              })
              |> Repo.insert()

            {:ok, Repo.preload(updated, [:updated_by])}
          end
        end)
    end
  end

  def list_config_history(leave_type \\ nil) do
    query =
      from h in TypeConfigHistory,
        order_by: [desc: h.inserted_at, desc: h.id],
        preload: [:actor],
        limit: 100

    query =
      if leave_type, do: where(query, [h], h.leave_type == ^leave_type), else: query

    Repo.all(query)
  end

  @doc "True bila durasi konfigurasi di bawah default acuan aturan (peringatan layar)."
  def below_legal_default?(%TypeConfig{} = config) do
    case Map.get(@special_defaults, config.leave_type) do
      nil -> false
      defaults -> config.max_days < defaults.max_days
    end
  end

  ## Bukti menyusul (FR-21 §3.5)

  @doc "Panel HR: pengajuan cuti khusus bukti menyusul, terlama dulu."
  def list_pending_evidence do
    base_query()
    |> where([r], r.evidence_status == "menyusul" and r.status not in ["ditolak", "dibatalkan"])
    |> order_by([r], asc: r.inserted_at, asc: r.id)
    |> Repo.all()
  end

  @doc """
  Unggah bukti menyusul (pemilik atau HR `leave.approve_hr`):
  mengganti lampiran lama, status bukti lengkap, riwayat.
  """
  def upload_evidence(%Request{} = request, actor_user, attachment) do
    employee = Repo.get!(Employee, request.employee_id)

    cond do
      not (employee.user_id == actor_user.id or
               Hris.Authorization.can?(actor_user, "leave.approve_hr")) ->
        {:error, :unauthorized}

      request.status in ["ditolak", "dibatalkan"] ->
        {:error, :invalid_status}

      true ->
        with :ok <- validate_evidence_attachment(attachment),
             :ok <- ensure_extension_evidence(attachment),
             {:ok, key} <-
               store_attachment(employee, %{start_date: request.start_date}, attachment) do
          old_key = request.attachment_key

          result =
            Notifications.transact(fn ->
              with {:ok, updated} <-
                     request
                     |> Request.changeset(%{
                       attachment_key: key,
                       attachment_content_type: attachment.content_type,
                       evidence_status: "lengkap"
                     })
                     |> Repo.update() do
                insert_history!(updated, actor_user.id, "bukti_dilengkapi")
                {:ok, preload_request(updated)}
              end
            end)

          case result do
            {:ok, updated} ->
              if old_key && old_key != key, do: Storage.delete(old_key)
              {:ok, updated}

            {:error, _} = error ->
              Storage.delete(key)
              error
          end
        end
    end
  end

  @doc "HR menandai bukti lengkap/tidak wajib beralasan (panel bukti menyusul)."
  def set_evidence_status(hr_user, %Request{} = request, status, reason)
      when status in ["lengkap", "tidak_wajib", "menyusul"] do
    cond do
      not Hris.Authorization.can?(hr_user, "leave.approve_hr") ->
        {:error, :unauthorized}

      is_nil(reason) or String.trim(to_string(reason)) == "" ->
        {:error, :change_reason_required}

      true ->
        Notifications.transact(fn ->
          with {:ok, updated} <-
                 request
                 |> Request.changeset(%{evidence_status: status})
                 |> Repo.update() do
            insert_history!(updated, hr_user.id, "status_bukti_#{status}", String.trim(reason))
            {:ok, preload_request(updated)}
          end
        end)
    end
  end

  ## Ubah tanggal & pembatalan (FR-21 §3.3/§3.5)

  @doc """
  HR mengubah tanggal mulai cuti khusus sebelum persetujuan final
  (persalinan maju/mundur), beralasan + riwayat + kabar karyawan.
  Durasi dipertahankan (tanggal selesai bergeser sama).
  """
  def update_start_date_hr(hr_user, %Request{} = request, %Date{} = new_start, reason) do
    cond do
      not Hris.Authorization.can?(hr_user, "leave.approve_hr") ->
        {:error, :unauthorized}

      not Request.special?(request.leave_type) ->
        {:error, :only_special}

      request.status not in ["menunggu_atasan", "menunggu_hr"] ->
        {:error, :already_final}

      is_nil(reason) or String.trim(to_string(reason)) == "" ->
        {:error, :change_reason_required}

      true ->
        delta = Date.diff(new_start, request.start_date)
        new_end = Date.add(request.end_date, delta)

        with :ok <- ensure_no_overlap(request.employee_id, new_start, new_end, request.id) do
          Notifications.transact(fn ->
            with {:ok, updated} <-
                   request
                   |> Request.changeset(%{start_date: new_start, end_date: new_end})
                   |> Repo.update() do
              insert_history!(
                updated,
                hr_user.id,
                "tanggal_diubah",
                "#{request.start_date}..#{request.end_date} -> #{new_start}..#{new_end}: #{String.trim(reason)}"
              )

              _ = Events.leave_dates_changed(updated, hr_user.id)
              {:ok, preload_request(updated)}
            end
          end)
        end
    end
  end

  @doc """
  Batalkan cuti khusus beralasan: belum mulai boleh karyawan/HR,
  sudah berjalan hanya HR. Saldo tahunan tidak terpengaruh.
  """
  def cancel_request(
        %Request{} = request,
        actor_user,
        reason,
        today \\ Attendance.jakarta_today()
      ) do
    employee = Repo.get!(Employee, request.employee_id)
    hr? = Hris.Authorization.can?(actor_user, "leave.approve_hr")
    owner? = employee.user_id == actor_user.id

    cond do
      not Request.special?(request.leave_type) ->
        {:error, :only_special_cancellable}

      request.status in ["ditolak", "dibatalkan"] ->
        {:error, :invalid_status}

      is_nil(reason) or String.trim(to_string(reason)) == "" ->
        {:error, :cancellation_reason_required}

      Date.compare(request.end_date, today) == :lt ->
        {:error, :already_finished}

      not (hr? or owner?) ->
        {:error, :unauthorized}

      Date.compare(request.start_date, today) != :gt and not hr? ->
        {:error, :only_hr_can_cancel_running}

      true ->
        Notifications.transact(fn ->
          with {:ok, updated} <-
                 request
                 |> Request.changeset(%{
                   status: "dibatalkan",
                   cancelled_by_id: actor_user.id,
                   cancelled_at: Attendance.utc_now(),
                   cancellation_reason: String.trim(reason)
                 })
                 |> Repo.update() do
            insert_history!(updated, actor_user.id, "dibatalkan", String.trim(reason))
            _ = Events.leave_cancelled(updated, actor_user.id)
            {:ok, preload_request(updated)}
          end
        end)
    end
  end

  ## Privasi & akses (FR-21 §3.5/§7)

  @doc """
  Akses satu pengajuan: `:owner` | `:hr` (leave.view) |
  `:supervisor` (atasan snapshot, tanpa alasan/bukti) | `:none`.
  """
  def access(user, %Request{} = request) do
    employee = Repo.get(Employee, request.employee_id)
    actor_employee = Repo.get_by(Employee, user_id: user.id)

    cond do
      employee && employee.user_id == user.id -> :owner
      Hris.Authorization.can?(user, "leave.view") -> :hr
      actor_employee && actor_employee.id == request.supervisor_id -> :supervisor
      true -> :none
    end
  end

  @doc "Alasan bebas hanya untuk pemilik + HR; atasan tidak melihatnya."
  def visible_reason(user, %Request{} = request) do
    if access(user, request) in [:owner, :hr], do: request.reason, else: nil
  end

  @doc "Bukti hanya dibuka pemilik + HR (leave.view), tidak pernah atasan."
  def can_view_evidence?(user, %Request{} = request) do
    access(user, request) in [:owner, :hr]
  end

  ## Penanda absensi/laporan & payroll (FR-21 §3.1)

  @doc """
  Cuti khusus disetujui yang tumpang tindih rentang (penanda netral
  "Cuti khusus" di absensi/laporan, tanpa jenis persis).
  Opsi `:department_id`, `:employee_id`.
  """
  def approved_special_in_range(%Date{} = from, %Date{} = to, opts \\ []) do
    query =
      base_query()
      |> where(
        [r],
        r.status == "disetujui" and r.leave_type in ^Request.special_types() and
          r.start_date <= ^to and r.end_date >= ^from
      )
      |> order_by([r], asc: r.start_date, asc: r.id)

    query =
      case Keyword.get(opts, :employee_id) do
        nil -> query
        employee_id -> where(query, [r], r.employee_id == ^employee_id)
      end

    query =
      case Keyword.get(opts, :department_id) do
        nil -> query
        "" -> query
        department_id -> filter_department(query, department_id)
      end

    Repo.all(query)
  end

  @doc "Penanda netral cuti khusus bawahan langsung untuk atasan (tanpa jenis/alasan/bukti)."
  def list_supervisor_special_markers(supervisor_employee_id, %Date{} = from, %Date{} = to) do
    base_query()
    |> where(
      [r],
      r.supervisor_id == ^supervisor_employee_id and r.status == "disetujui" and
        r.leave_type in ^Request.special_types() and r.start_date <= ^to and
        r.end_date >= ^from
    )
    |> order_by([r], asc: r.start_date, asc: r.id)
    |> Repo.all()
  end

  @doc "Peringatan slip: karyawan cuti khusus di periode payroll (OI-74 belum diputuskan)."
  def special_leave_payroll_warning(employee_id, %Date{} = from, %Date{} = to) do
    case approved_special_in_range(from, to, employee_id: employee_id) do
      [] ->
        nil

      requests ->
        labels =
          requests
          |> Enum.map(fn r ->
            stage =
              case get_in(r.pay_stage || %{}, ["stages"]) do
                stages when is_list(stages) and stages != [] ->
                  " tahap upah #{Enum.map_join(stages, "/", &"#{&1}%")}" <>
                    if(r.parent_request_id, do: " [konfirmasi HR/ahli]", else: "")

                _ ->
                  ""
              end

            "#{Request.leave_type_label(r.leave_type)} #{r.start_date} s.d. #{r.end_date}#{stage}"
          end)
          |> Enum.join("; ")

        "Karyawan cuti khusus di periode ini (#{labels}) — periksa komponen harian makan/transport (OI-74)."
    end
  end

  @doc """
  Peringatan offboarding: cuti melahirkan/keguguran disetujui yang
  berjalan/akan berjalan sampai tanggal efektif (FR-21 §3.3).
  """
  def maternity_offboarding_warning(
        employee_id,
        %Date{} = effective_on,
        today \\ Attendance.jakarta_today()
      ) do
    requests =
      Repo.all(
        from r in Request,
          where:
            r.employee_id == ^employee_id and r.status == "disetujui" and
              r.leave_type in ["melahirkan", "keguguran"] and
              r.end_date >= ^today and r.start_date <= ^effective_on,
          order_by: [asc: r.start_date]
      )

    case requests do
      [] ->
        nil

      _ ->
        %{
          kind: :maternity_leave,
          title: "Karyawan sedang/akan cuti melahirkan atau istirahat keguguran",
          detail:
            "Peringatan keras: ibu yang cuti melahirkan/istirahat keguguran tidak dapat " <>
              "diberhentikan [konfirmasi HR/ahli untuk dasar UU 4/2024 Pasal 5]. " <>
              "Melanjutkan offboarding wajib alasan tercatat.",
          items:
            Enum.map(requests, fn r ->
              "#{Request.leave_type_label(r.leave_type)} #{r.start_date} s.d. #{r.end_date}"
            end)
        }
    end
  end

  ## Pengingat cuti khusus (FR-21 §6, worker harian)

  @doc """
  Pengingat harian kategori `cuti_khusus`, dedupe per pengajuan:
  bukti menyusul >14 hari (karyawan + HR), H-7 cuti melahirkan
  mulai (HR), H-3 kembali bekerja cuti khusus panjang >=30 hari
  (karyawan + HR). Email netral tanpa jenis sensitif.
  """
  def send_special_reminders(today \\ Attendance.jakarta_today()) do
    evidence = evidence_reminders(today)
    maternity = maternity_start_reminders(today)
    return_work = return_reminders(today)

    Notifications.merge_results([evidence, maternity, return_work])
  end

  defp evidence_reminders(today) do
    cutoff = Date.add(today, -14)

    requests =
      Repo.all(
        from r in Request,
          where:
            r.evidence_status == "menyusul" and r.status not in ["ditolak", "dibatalkan"] and
              fragment("?::date", r.inserted_at) <= ^cutoff,
          order_by: [asc: r.inserted_at]
      )

    results =
      Enum.flat_map(requests, fn request ->
        employee = Repo.get!(Employee, request.employee_id)
        label = Hris.Notifications.Templates.leave_notify_label(request)

        dates =
          Hris.Notifications.Templates.format_leave_dates(request.start_date, request.end_date)

        hr =
          Events.notify_permission_holders("leave.approve_hr", %{
            event_type: "leave_evidence_reminder",
            category: "cuti_khusus",
            title: "Bukti #{label} belum lengkap",
            body:
              "Bukti pengajuan #{label} tanggal #{dates} dari #{employee.name} menyusul lebih dari 14 hari.",
            email_body:
              "Bukti pengajuan cuti khusus tanggal #{dates} menyusul lebih dari 14 hari. Buka halaman Cuti untuk panel bukti menyusul.",
            path: "/hr/cuti",
            entity_type: "leave_request",
            entity_id: request.id,
            dedupe_key: "leave_evidence_reminder:hr:#{request.id}:#{today}"
          })

        {:ok, own} =
          Notifications.notify_employee(employee.id, %{
            event_type: "leave_evidence_reminder",
            category: "cuti_khusus",
            title: "Bukti #{label} belum lengkap",
            body:
              "Bukti pengajuan #{label} tanggal #{dates} Anda belum lengkap. Unggah lewat Cuti Saya.",
            email_body:
              "Bukti pengajuan cuti khusus tanggal #{dates} Anda belum lengkap. Unggah lewat Cuti Saya.",
            path: "/cuti-saya",
            entity_type: "leave_request",
            entity_id: request.id,
            dedupe_key: "leave_evidence_reminder:own:#{request.id}:#{today}"
          })

        [hr, Map.put(own, :skipped_without_account, 0)]
      end)

    Notifications.merge_results(results)
  end

  defp maternity_start_reminders(today) do
    start_on = Date.add(today, 7)

    requests =
      Repo.all(
        from r in Request,
          where:
            r.leave_type == "melahirkan" and r.status == "disetujui" and
              r.start_date == ^start_on,
          order_by: [asc: r.id]
      )

    results =
      Enum.map(requests, fn request ->
        employee = Repo.get!(Employee, request.employee_id)

        Events.notify_permission_holders("leave.approve_hr", %{
          event_type: "leave_maternity_start_reminder",
          category: "cuti_khusus",
          title: "Cuti melahirkan mulai 7 hari lagi",
          body:
            "Cuti melahirkan #{employee.name} mulai #{request.start_date}. Siapkan pengganti sementara.",
          email_body:
            "Cuti melahirkan seorang karyawan mulai #{request.start_date}. Buka halaman Cuti untuk rincian.",
          path: "/hr/cuti",
          entity_type: "leave_request",
          entity_id: request.id,
          dedupe_key: "leave_maternity_start_reminder:#{request.id}"
        })
      end)

    Notifications.merge_results(results)
  end

  defp return_reminders(today) do
    end_on = Date.add(today, 3)

    requests =
      Repo.all(
        from r in Request,
          where:
            r.status == "disetujui" and r.leave_type in ^Request.special_types() and
              r.days >= 30 and r.end_date == ^end_on,
          order_by: [asc: r.id]
      )

    results =
      Enum.flat_map(requests, fn request ->
        employee = Repo.get!(Employee, request.employee_id)
        label = Hris.Notifications.Templates.leave_notify_label(request)

        hr =
          Events.notify_permission_holders("leave.approve_hr", %{
            event_type: "leave_return_reminder",
            category: "cuti_khusus",
            title: "Kembali bekerja 3 hari lagi",
            body:
              "#{label} #{employee.name} selesai #{request.end_date}; karyawan kembali bekerja sesudahnya.",
            email_body:
              "Cuti khusus seorang karyawan selesai #{request.end_date}. Buka halaman Cuti untuk rincian.",
            path: "/hr/cuti",
            entity_type: "leave_request",
            entity_id: request.id,
            dedupe_key: "leave_return_reminder:hr:#{request.id}"
          })

        {:ok, own} =
          Notifications.notify_employee(employee.id, %{
            event_type: "leave_return_reminder",
            category: "cuti_khusus",
            title: "Kembali bekerja 3 hari lagi",
            body: "#{label} Anda selesai #{request.end_date}. Sampai jumpa kembali bekerja.",
            email_body:
              "Cuti khusus Anda selesai #{request.end_date}. Buka Cuti Saya untuk rincian.",
            path: "/cuti-saya",
            entity_type: "leave_request",
            entity_id: request.id,
            dedupe_key: "leave_return_reminder:own:#{request.id}"
          })

        [hr, Map.put(own, :skipped_without_account, 0)]
      end)

    Notifications.merge_results(results)
  end
end
