defmodule Hris.Loans do
  @moduledoc """
  Kasbon/pinjaman karyawan (FR-25 Sprint 24 tahap 2,
  spesifikasi 30 Des 2026 + default usulan disetujui Riszkhy).

  - Konfigurasi batas HR (`loans.manage`, permission sudah ada
    tahap 1): nominal maks, maks kelipatan gaji pokok, tenor
    maks, masa kerja minimum, maks aktif bersamaan — semua
    kosong default = belum dikonfigurasi, tampil jujur, tidak
    dikarang (OI-81). Terisi -> pengajuan/persetujuan di atas
    batas ditolak. Tanpa bunga (OI-82).
  - Pengajuan karyawan (Harian/probation boleh default) atau HR
    input atas nama ditandai `input_by_hr`: nominal, alasan
    wajib hanya terlihat `loans.manage` + pemilik (atasan
    TIDAK melihat alasan/nominal, tidak ada akses kasbon untuk
    atasan), tenor bulan, usulan mulai potong periode.
    Simulasi jadwal rata, sisa pembulatan cicilan terakhir.
  - Persetujuan dua orang: HR periksa -> `loans.manage` kedua
    setujui cair (pemeriksa != penyetuju, anti kasbon sendiri);
    ubah nominal/tenor disetujui beralasan, jadwal hitung
    ulang; tolak beralasan; riwayat siapa/kapan/alasan.
  - Kesepakatan tertulis PP 36/2021 Pasal 63: ringkasan unduhan
    (nominal, tenor, jadwal, klausul sisa saat keluar, batas
    50%), karyawan menekan "Saya setuju dipotong" tercatat
    siapa/kapan dan/atau unggah tanda tangan basah jalur
    dokumen; mana yang wajib konfigurasi HR, default
    persetujuan aplikasi + arsip ringkasan ([konfirmasi
    HR/ahli] OI-83 apakah elektronik cukup).
  - Pencairan manual tanggal + metode + bukti opsional; aktif
    hanya sesudah cair. Batal sebelum cair beralasan; tidak
    bisa dihapus; sesudah cair hanya lunas/dihapuskan
    berpersetujuan kedua beralasan.
  - Cicilan otomatis via `Hris.Payroll`: baris penyesuaian
    kategori `cicilan_kasbon` pengurang `taxable: false`,
    label "Cicilan kasbon (ke-n dari tenor)", idempoten satu
    cicilan tidak masuk dua run, sisa berkurang hanya run
    terbit, run batal/hapus/karyawan dikecualikan -> kembali
    menunggu. Batas 50% Pasal 65 keras di payroll: cicilan
    menyusut sampai batas, selisih bergeser periode berikut,
    jadwal memanjang status `menunggak_jadwal` + notifikasi
    HR, tanpa denda/bunga.
  - Pelunasan dipercepat: pembayaran luar slip tercatat bukti
    opsional atau potong lebih besar run berikut; jadwal
    menyusut dari belakang; sisa nol = lunas.
  - Offboarding: sisa kasbon penanda merah + nominal, pilihan
    penyelesaian dicatat HR (potong terakhir maks 50%,
    tunai/transfer, jadwal lanjut, dihapuskan persetujuan
    kedua); TIDAK otomatis memotong pesangon/kompensasi.
  - Notifikasi kategori `kasbon`, email tanpa nominal/alasan.
    Laporan aktif + sisa, potongan per periode, menunggak,
    ekspor teraudit tanpa alasan.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Authorization
  alias Hris.Documents
  alias Hris.Employees.Employee
  alias Hris.Loans.{AccessLog, Config, History, Loan, Repayment}
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Payroll.SalaryConfig
  alias Hris.Repo

  @committed_statuses ~w(menunggu_kesepakatan siap_cair aktif menunggak_jadwal)

  def can_manage?(user), do: Authorization.can?(user, "loans.manage")
  def committed_statuses, do: @committed_statuses

  ## Konfigurasi batas

  @doc """
  Pastikan baris konfigurasi singleton ada (kosong = belum
  dikonfigurasi), TANPA tanggal/Tzdata (bootstrap boot —
  pelajaran Sprint 23). Suntingan HR tidak ditimpa.
  """
  def seed_default_config! do
    %Config{}
    |> Config.changeset(%{singleton_key: "default", agreement_mode: "aplikasi"})
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:singleton_key])

    get_config()
  end

  def get_config do
    Repo.get_by(Config, singleton_key: "default") ||
      %Config{singleton_key: "default", agreement_mode: "aplikasi"}
  end

  @doc "Ubah konfigurasi batas + mode kesepakatan (hanya loans.manage). Kosong = belum dikonfigurasi."
  def update_config(actor, attrs) do
    if can_manage?(actor) do
      config = seed_default_config!()

      attrs =
        attrs
        |> stringify_keys()
        |> Map.take(
          ~w(max_amount max_salary_multiple max_tenor_months min_tenure_months max_active_loans agreement_mode)
        )
        |> normalize_config_attrs()
        |> Map.put("updated_by_id", actor.id)

      config |> Config.changeset(attrs) |> Repo.update()
    else
      {:error, :unauthorized}
    end
  end

  defp normalize_config_attrs(attrs) do
    Enum.reduce(
      ~w(max_amount max_salary_multiple max_tenor_months min_tenure_months max_active_loans),
      attrs,
      fn key, acc ->
        case Map.get(acc, key) do
          value when value in [nil, ""] -> Map.put(acc, key, nil)
          _value -> acc
        end
      end
    )
  end

  ## Jadwal / simulasi

  @doc "Periode gajian (tanggal 25) `months` bulan sesudah `period`."
  def add_periods(%Date{} = period, months) when is_integer(months) do
    total = period.year * 12 + (period.month - 1) + months
    Date.new!(div(total, 12), rem(total, 12) + 1, 25)
  end

  @doc "Periode cicilan terakhir menurut jadwal awal."
  def planned_end_period(%Loan{} = loan) do
    add_periods(loan.start_period, Loan.final_tenor(loan) - 1)
  end

  @doc """
  Simulasi jadwal cicilan rata: sisa pembulatan di cicilan
  terakhir. `[%{number, period, amount, remaining_after}]`.
  """
  def schedule(amount, tenor, %Date{} = start_period)
      when is_integer(amount) and amount > 0 and is_integer(tenor) and tenor > 0 do
    base = div(amount, tenor)
    remainder = amount - base * tenor

    {rows, _remaining} =
      Enum.map_reduce(1..tenor, amount, fn number, remaining ->
        installment = if number == tenor, do: base + remainder, else: base
        remaining_after = remaining - installment

        {%{
           number: number,
           period: add_periods(start_period, number - 1),
           amount: installment,
           remaining_after: remaining_after
         }, remaining_after}
      end)

    rows
  end

  def schedule(_amount, _tenor, _start_period), do: []

  @doc "Jadwal final kasbon (nominal/tenor disetujui bila ada)."
  def loan_schedule(%Loan{} = loan) do
    schedule(Loan.final_amount(loan), Loan.final_tenor(loan), loan.start_period)
  end

  @doc """
  Nominal cicilan berikutnya menurut jadwal: rata dasar,
  cicilan terakhir memuat sisa pembulatan/selisih batas 50%
  yang bergeser, pembayaran luar menyusutkan dari belakang,
  ditambah potong-lebih-besar bila diminta. Tidak pernah
  melebihi sisa.
  """
  def planned_installment_amount(%Loan{} = loan) do
    base = Loan.base_installment(loan)
    remainder = Loan.final_amount(loan) - base * Loan.final_tenor(loan)
    outstanding = loan.outstanding_amount

    core = if outstanding <= base + remainder, do: outstanding, else: base
    min(outstanding, core + loan.extra_next_amount)
  end

  ## Baca kasbon

  defp preload_loan(nil), do: nil

  defp preload_loan(%Loan{} = loan) do
    repayments_query =
      from r in Repayment,
        order_by: [asc: r.inserted_at, asc: r.id],
        preload: [:payroll_run, :recorded_by, :payroll_adjustment]

    Repo.preload(loan, [
      :employee,
      :submitted_by,
      :reviewed_by,
      :approved_by,
      :agreement_agreed_by,
      :signature_uploaded_by,
      :disbursed_by,
      :extra_next_by,
      :cancelled_by,
      :writeoff_requested_by,
      :writeoff_approved_by,
      :exit_settlement_by,
      history: :actor,
      repayments: repayments_query
    ])
  end

  defp loan_query do
    from l in Loan, order_by: [desc: l.inserted_at, desc: l.id]
  end

  def get_loan(id) do
    case parse_id(id) do
      nil -> nil
      int -> Loan |> Repo.get(int) |> preload_loan()
    end
  end

  def get_loan!(id), do: Loan |> Repo.get!(id) |> preload_loan()

  @doc "Kasbon milik karyawan, terbaru dulu (panel karyawan)."
  def list_for_employee(employee_id) do
    loan_query()
    |> where([l], l.employee_id == ^employee_id)
    |> Repo.all()
    |> Enum.map(&preload_loan/1)
  end

  @doc "Antrean HR/Finance: menunggu pemeriksaan/persetujuan/kesepakatan/siap cair."
  def list_queue do
    loan_query()
    |> where([l], l.status in ^Loan.waiting_statuses())
    |> order_by([l], asc: l.inserted_at, asc: l.id)
    |> Repo.all()
    |> Enum.map(&preload_loan/1)
  end

  @doc "Kasbon aktif + menunggak jadwal beserta sisa (panel HR)."
  def list_active do
    loan_query()
    |> where([l], l.status in ^Loan.active_statuses())
    |> order_by([l], asc: l.disbursed_on, asc: l.id)
    |> Repo.all()
    |> Enum.map(&preload_loan/1)
  end

  def list_overdue do
    loan_query()
    |> where([l], l.status == "menunggak_jadwal")
    |> Repo.all()
    |> Enum.map(&preload_loan/1)
  end

  @doc "Semua kasbon untuk panel HR, filter status opsional."
  def list_loans(opts \\ []) do
    query = loan_query()

    query =
      case Keyword.get(opts, :status) do
        status when status in [nil, ""] -> query
        status -> where(query, [l], l.status == ^status)
      end

    query |> Repo.all() |> Enum.map(&preload_loan/1)
  end

  @doc "Cicilan yang batas 50%-nya terpicu (menunggu di run draf atau sudah terpotong menyusut)."
  def list_capped_installments(limit \\ 50) do
    Repo.all(
      from r in Repayment,
        join: l in Loan,
        on: l.id == r.loan_id,
        where:
          r.kind == "cicilan_payroll" and r.capped == true and r.status in ["menunggu", "terbit"],
        order_by: [desc: r.period_payday, desc: r.id],
        limit: ^limit,
        preload: [:payroll_run, loan: {l, [:employee]}]
    )
  end

  ## Akses berkas (satu fungsi)

  @doc """
  Satu fungsi keputusan akses kasbon/berkas (FR-25): `:manage`
  pemegang loans.manage, `:owner` pemilik, else `:none`.
  Atasan TIDAK pernah lolos (beda reimbursement). Akun
  nonaktif tidak pernah lolos.
  """
  def access(actor, loan)

  def access(%User{status: "aktif"} = actor, %Loan{} = loan) do
    employee = loan_employee(loan)

    cond do
      can_manage?(actor) -> :manage
      employee && employee.user_id == actor.id -> :owner
      true -> :none
    end
  end

  def access(_actor, _loan), do: :none

  def can_view_file?(actor, loan), do: access(actor, loan) != :none

  defp loan_employee(%Loan{employee: %Employee{} = employee}), do: employee
  defp loan_employee(%Loan{employee_id: id}), do: Repo.get(Employee, id)

  @doc "Audit akses berkas kasbon; controller memanggil sebelum byte dikirim."
  def record_access(actor, %Loan{} = loan, kind, action) do
    employee = loan_employee(loan)

    %AccessLog{}
    |> AccessLog.changeset(%{
      loan_id: loan.id,
      employee_id: loan.employee_id,
      employee_name: employee && employee.name,
      employee_code: employee && employee.employee_code,
      kind: kind,
      action: action,
      actor_id: actor && actor.id
    })
    |> Repo.insert()
  end

  def list_access_logs(limit \\ 100) do
    Repo.all(
      from log in AccessLog,
        order_by: [desc: log.inserted_at, desc: log.id],
        limit: ^limit,
        preload: [:actor]
    )
  end

  ## Pengajuan

  @doc """
  Ajukan kasbon untuk `employee` oleh `actor`. `opts`:
  `input_by_hr: true` (actor wajib loans.manage, ditandai)
  atau pengajuan sendiri. `today` untuk uji. Batas konfigurasi
  yang terisi ditegakkan; kosong = belum dikonfigurasi.
  """
  def create_loan(actor, %Employee{} = employee, attrs, opts \\ []) do
    input_by_hr = Keyword.get(opts, :input_by_hr, false)
    today = Keyword.get(opts, :today, Attendance.jakarta_today())
    attrs = stringify_keys(attrs)
    config = get_config()

    with :ok <- ensure_submitter(actor, employee, input_by_hr),
         :ok <- ensure_employee_active(employee),
         {:ok, amount} <- parse_amount(attrs["amount"]),
         {:ok, tenor} <- parse_tenor(attrs["tenor_months"]),
         :ok <- ensure_amount_covers_tenor(amount, tenor),
         :ok <- ensure_reason(attrs["reason"]),
         {:ok, start_period} <- parse_start_period(attrs["start_period"], today),
         :ok <- ensure_within_config(config, employee, amount, tenor, today, nil) do
      loan_attrs = %{
        employee_id: employee.id,
        amount: amount,
        reason: String.trim(to_string(attrs["reason"])),
        tenor_months: tenor,
        start_period: start_period,
        status: "menunggu_pemeriksaan",
        input_by_hr: input_by_hr,
        submitted_by_id: actor.id,
        outstanding_amount: 0
      }

      Notifications.transact(fn ->
        with {:ok, loan} <- %Loan{} |> Loan.changeset(loan_attrs) |> Repo.insert(),
             :ok <- insert_history(loan, "diajukan", nil, loan.status, nil, actor) do
          _ = Events.loan_submitted(loan, actor.id)
          {:ok, preload_loan(loan)}
        end
      end)
    end
  end

  defp ensure_submitter(actor, _employee, true) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_submitter(%User{status: "aktif", id: id}, %Employee{user_id: id}, false), do: :ok
  defp ensure_submitter(_actor, _employee, false), do: {:error, :not_own_loan}

  defp ensure_employee_active(%Employee{active: true}), do: :ok
  defp ensure_employee_active(_employee), do: {:error, :employee_inactive}

  defp ensure_amount_covers_tenor(amount, tenor) when amount >= tenor, do: :ok
  defp ensure_amount_covers_tenor(_amount, _tenor), do: {:error, :amount_below_tenor}

  # Batas terisi ditegakkan, kosong dilewati (belum
  # dikonfigurasi). `exclude_loan_id` saat persetujuan ulang
  # hitung maks aktif (kasbon ini sendiri tidak dihitung).
  defp ensure_within_config(config, employee, amount, tenor, today, exclude_loan_id) do
    cond do
      config.max_amount && amount > config.max_amount ->
        {:error, {:over_max_amount, config.max_amount}}

      config.max_tenor_months && tenor > config.max_tenor_months ->
        {:error, {:over_max_tenor, config.max_tenor_months}}

      config.min_tenure_months &&
          tenure_months(employee, today) < config.min_tenure_months ->
        {:error, {:tenure_below_min, config.min_tenure_months, tenure_months(employee, today)}}

      true ->
        with :ok <- ensure_salary_multiple(config, employee, amount),
             :ok <- ensure_max_active(config, employee, exclude_loan_id) do
          :ok
        end
    end
  end

  defp ensure_salary_multiple(%Config{max_salary_multiple: nil}, _employee, _amount), do: :ok

  defp ensure_salary_multiple(config, employee, amount) do
    basic =
      case Repo.get_by(SalaryConfig, employee_id: employee.id) do
        %SalaryConfig{basic_salary: basic} when is_integer(basic) and basic > 0 -> basic
        _other -> nil
      end

    if is_nil(basic) do
      {:error, :basic_salary_not_configured}
    else
      max_allowed =
        config.max_salary_multiple
        |> Decimal.mult(Decimal.new(basic))
        |> Decimal.round(0, :floor)
        |> Decimal.to_integer()

      if amount > max_allowed do
        {:error, {:over_salary_multiple, config.max_salary_multiple, max_allowed}}
      else
        :ok
      end
    end
  end

  defp ensure_max_active(%Config{max_active_loans: nil}, _employee, _exclude_id), do: :ok

  defp ensure_max_active(config, employee, exclude_loan_id) do
    query =
      from l in Loan,
        where: l.employee_id == ^employee.id and l.status in ^@committed_statuses

    query =
      if exclude_loan_id,
        do: where(query, [l], l.id != ^exclude_loan_id),
        else: query

    if Repo.aggregate(query, :count) >= config.max_active_loans do
      {:error, {:over_max_active, config.max_active_loans}}
    else
      :ok
    end
  end

  @doc "Masa kerja bulan penuh hire_date s.d. today."
  def tenure_months(%Employee{hire_date: %Date{} = hire_date}, %Date{} = today) do
    months = (today.year - hire_date.year) * 12 + (today.month - hire_date.month)
    months = if today.day < hire_date.day, do: months - 1, else: months
    max(months, 0)
  end

  def tenure_months(_employee, _today), do: 0

  defp parse_start_period(value, today) do
    period =
      case value do
        %Date{} = date ->
          Date.new!(date.year, date.month, 25)

        value when is_binary(value) ->
          case String.split(String.trim(value), "-") do
            [year, month] ->
              with {year, ""} <- Integer.parse(year),
                   {month, ""} <- Integer.parse(month),
                   true <- month in 1..12 do
                Date.new!(year, month, 25)
              else
                _other -> nil
              end

            [year, month, _day] ->
              case Date.from_iso8601(String.trim(value)) do
                {:ok, date} -> Date.new!(date.year, date.month, 25)
                :error -> parse_start_period("#{year}-#{month}", today)
              end

            _other ->
              nil
          end

        _other ->
          nil
      end

    min_start =
      if today.day > 25 do
        add_periods(Date.new!(today.year, today.month, 25), 1)
      else
        Date.new!(today.year, today.month, 25)
      end

    cond do
      is_nil(period) -> {:error, :start_period_invalid}
      Date.compare(period, min_start) == :lt -> {:error, {:start_period_past, min_start}}
      true -> {:ok, period}
    end
  end

  @doc "Periode mulai potong paling awal yang masuk akal untuk form (gajian 25)."
  def default_start_period(today \\ Attendance.jakarta_today()) do
    if today.day > 25 do
      add_periods(Date.new!(today.year, today.month, 25), 1)
    else
      Date.new!(today.year, today.month, 25)
    end
  end

  ## Persetujuan dua orang

  @doc "HR memeriksa pengajuan (loans.manage, bukan kasbon sendiri) -> menunggu penyetuju kedua."
  def review_loan(%Loan{} = loan, user) do
    with :ok <- ensure_manage_not_own(loan, user),
         :ok <- ensure_status(loan, ["menunggu_pemeriksaan"]) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_loan(loan, %{
                 status: "menunggu_persetujuan",
                 reviewed_by_id: user.id,
                 reviewed_at: Attendance.utc_now()
               }),
             :ok <-
               insert_history(updated, "diperiksa", loan.status, updated.status, nil, user) do
          _ = Events.loan_reviewed(updated, user.id)
          {:ok, preload_loan(updated)}
        end
      end)
    end
  end

  @doc """
  Penyetuju kedua (`loans.manage`, bukan pemeriksa, bukan
  kasbon sendiri) menyetujui pencairan. `attrs`:
  approved_amount/approved_tenor_months opsional (kosong =
  diajukan; berubah wajib change_reason, jadwal hitung ulang,
  batas konfigurasi tetap ditegakkan).
  """
  def approve_loan(%Loan{} = loan, user, attrs \\ %{}) do
    attrs = stringify_keys(attrs)
    employee = loan_employee(loan)
    config = get_config()
    today = Attendance.jakarta_today()

    with :ok <- ensure_manage_not_own(loan, user),
         :ok <- ensure_status(loan, ["menunggu_persetujuan"]),
         :ok <- ensure_not_reviewer(loan, user),
         {:ok, approved_amount, approved_tenor, change_reason} <-
           parse_approval(loan, attrs),
         :ok <- ensure_amount_covers_tenor(approved_amount, approved_tenor),
         :ok <-
           ensure_within_config(
             config,
             employee,
             approved_amount,
             approved_tenor,
             today,
             loan.id
           ) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_loan(loan, %{
                 status: "menunggu_kesepakatan",
                 approved_by_id: user.id,
                 approved_at: Attendance.utc_now(),
                 approved_amount: approved_amount,
                 approved_tenor_months: approved_tenor,
                 change_reason: change_reason,
                 agreement_mode: config.agreement_mode
               }),
             :ok <-
               insert_history(
                 updated,
                 "disetujui",
                 loan.status,
                 updated.status,
                 change_reason,
                 user
               ) do
          _ = Events.loan_approved(updated, user.id)
          {:ok, preload_loan(updated)}
        end
      end)
    end
  end

  defp parse_approval(loan, attrs) do
    with {:ok, amount} <- parse_optional_amount(attrs["approved_amount"], loan.amount),
         {:ok, tenor} <- parse_optional_tenor(attrs["approved_tenor_months"], loan.tenor_months) do
      changed? = amount != loan.amount or tenor != loan.tenor_months
      reason = trim_or_nil(attrs["change_reason"])

      cond do
        changed? and is_nil(reason) -> {:error, :change_reason_required}
        changed? -> {:ok, amount, tenor, reason}
        true -> {:ok, amount, tenor, nil}
      end
    end
  end

  @doc "Tolak beralasan wajib pada tahap pemeriksaan/persetujuan (bukan kasbon sendiri)."
  def reject_loan(%Loan{} = loan, user, reason) do
    with :ok <- ensure_manage_not_own(loan, user),
         :ok <- ensure_status(loan, ["menunggu_pemeriksaan", "menunggu_persetujuan"]),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_loan(loan, %{
                 status: "ditolak",
                 rejection_reason: String.trim(reason)
               }),
             :ok <-
               insert_history(
                 updated,
                 "ditolak",
                 loan.status,
                 "ditolak",
                 String.trim(reason),
                 user
               ) do
          _ = Events.loan_rejected(updated, user.id)
          {:ok, preload_loan(updated)}
        end
      end)
    end
  end

  defp ensure_not_reviewer(%Loan{reviewed_by_id: reviewed_by_id}, user) do
    if reviewed_by_id && reviewed_by_id == user.id do
      {:error, :reviewer_cannot_approve}
    else
      :ok
    end
  end

  ## Kesepakatan tertulis

  @doc """
  Kesepakatan terpenuhi menurut mode snapshot: aplikasi =
  persetujuan aplikasi; tanda_tangan = unggahan tanda tangan;
  keduanya = dua-duanya.
  """
  def agreement_satisfied?(%Loan{} = loan) do
    case loan.agreement_mode || "aplikasi" do
      "aplikasi" ->
        not is_nil(loan.agreement_agreed_at)

      "tanda_tangan" ->
        not is_nil(loan.signature_storage_key)

      "keduanya" ->
        not is_nil(loan.agreement_agreed_at) and not is_nil(loan.signature_storage_key)

      _other ->
        false
    end
  end

  @doc "Karyawan menekan \"Saya setuju dipotong\" (pemilik saja, tercatat siapa/kapan)."
  def agree_agreement(%Loan{} = loan, user) do
    employee = loan_employee(loan)

    cond do
      loan.status not in ["menunggu_kesepakatan", "siap_cair"] ->
        {:error, :invalid_status}

      not (employee && employee.user_id == user.id) ->
        {:error, :not_own_loan}

      not is_nil(loan.agreement_agreed_at) ->
        {:error, :agreement_already_agreed}

      true ->
        Notifications.transact(fn ->
          with {:ok, updated} <-
                 update_loan(loan, %{
                   agreement_agreed_by_id: user.id,
                   agreement_agreed_at: Attendance.utc_now()
                 }),
               :ok <-
                 insert_history(
                   updated,
                   "kesepakatan_disetujui",
                   loan.status,
                   updated.status,
                   nil,
                   user
                 ),
               {:ok, advanced} <- maybe_advance_to_ready(updated, user) do
            _ = Events.loan_agreement_done(advanced, user.id)
            {:ok, preload_loan(advanced)}
          end
        end)
    end
  end

  @doc """
  Unggah tanda tangan basah (pemilik atau loans.manage) jalur
  dokumen FR-11: validasi magic bytes 10 MB, IS3 privat,
  blokir produksi bila storage bukan S3. Opsional pada mode
  aplikasi, wajib pada mode tanda_tangan/keduanya.
  """
  def upload_signature(%Loan{} = loan, user, file) do
    cond do
      loan.status in ["ditolak", "dibatalkan", "dihapuskan"] ->
        {:error, :invalid_status}

      access(user, loan) == :none ->
        {:error, :unauthorized}

      true ->
        with :ok <- ensure_storage_ready(),
             {:ok, validated} <- Documents.validate_file(file) do
          storage_key = storage_key(loan.employee_id, "tanda-tangan", validated.content_type)

          store_and_insert(storage_key, validated, fn ->
            Notifications.transact(fn ->
              with {:ok, updated} <-
                     update_loan(loan, %{
                       signature_storage_key: storage_key,
                       signature_filename: validated.filename,
                       signature_content_type: validated.content_type,
                       signature_byte_size: byte_size(validated.binary),
                       signature_sha256: sha256_hex(validated.binary),
                       signature_uploaded_by_id: user.id,
                       signature_uploaded_at: Attendance.utc_now()
                     }),
                   :ok <-
                     insert_history(
                       updated,
                       "tanda_tangan_diunggah",
                       loan.status,
                       updated.status,
                       nil,
                       user
                     ),
                   {:ok, advanced} <- maybe_advance_to_ready(updated, user) do
                if advanced.status == "siap_cair" and loan.status != "siap_cair" do
                  _ = Events.loan_agreement_done(advanced, user.id)
                end

                {:ok, preload_loan(advanced)}
              end
            end)
          end)
        end
    end
  end

  # Sesudah kesepakatan terpenuhi: siap cair (pencairan manual
  # oleh loans.manage kedua tahap tetap dicatat terpisah).
  defp maybe_advance_to_ready(%Loan{status: "menunggu_kesepakatan"} = loan, user) do
    if agreement_satisfied?(loan) do
      with {:ok, updated} <- update_loan(loan, %{status: "siap_cair"}),
           :ok <- insert_history(updated, "siap_cair", loan.status, "siap_cair", nil, user) do
        {:ok, updated}
      end
    else
      {:ok, loan}
    end
  end

  defp maybe_advance_to_ready(%Loan{} = loan, _user), do: {:ok, loan}

  @doc """
  Ringkasan kesepakatan tertulis untuk diunduh/diarsipkan:
  nominal, tenor, jadwal potong, klausul sisa saat hubungan
  kerja berakhir, batas 50% Pasal 65, tanpa bunga. Tanpa
  alasan keperluan (minim data). Akses pemilik/loans.manage
  lewat controller + audit.
  """
  def agreement_text(%Loan{} = loan) do
    employee = loan_employee(loan)
    amount = Loan.final_amount(loan)
    tenor = Loan.final_tenor(loan)

    schedule_lines =
      loan
      |> loan_schedule()
      |> Enum.map_join("\n", fn row ->
        "  Cicilan ke-#{row.number} dari #{tenor} — periode gajian " <>
          "#{format_date(row.period)}: #{format_rupiah(row.amount)} " <>
          "(sisa sesudahnya #{format_rupiah(row.remaining_after)})"
      end)

    agreed_line =
      if loan.agreement_agreed_at do
        "Persetujuan aplikasi: sudah ditekan \"Saya setuju dipotong\" pada " <>
          "#{format_datetime(loan.agreement_agreed_at)} WIB."
      else
        "Persetujuan aplikasi: belum ditekan."
      end

    signature_line =
      if loan.signature_storage_key do
        "Tanda tangan basah: sudah diunggah" <>
          if(loan.signature_uploaded_at,
            do: " pada #{format_datetime(loan.signature_uploaded_at)} WIB.",
            else: "."
          )
      else
        "Tanda tangan basah: belum diunggah."
      end

    """
    KESEPAKATAN TERTULIS KASBON / PINJAMAN KARYAWAN
    (PP 36/2021 Pasal 63 — potongan utang/cicilan utang pekerja)

    Karyawan: #{employee && employee.name} (#{employee && employee.employee_code})
    Nominal kasbon: #{format_rupiah(amount)}
    Tenor: #{tenor} bulan, tanpa bunga
    Mulai potong: periode gajian #{format_date(loan.start_period)}

    Jadwal potong lewat slip gaji:
    #{schedule_lines}

    Ketentuan:
    1. Cicilan dipotong dari upah tiap periode gajian sesuai jadwal di
       atas, tampil di slip sebagai "Cicilan kasbon (ke-n dari tenor)".
    2. Jumlah keseluruhan pemotongan Pasal 63 paling banyak 50% dari
       setiap pembayaran upah (PP 36/2021 Pasal 65). Bila batas itu
       terlampaui, cicilan dikurangi sampai batasnya dan selisihnya
       bergeser ke periode berikutnya, tanpa denda dan tanpa bunga;
       slip dan panel HR menampilkan peringatan.
    3. Pelunasan dipercepat dapat dilakukan dengan pembayaran di luar
       slip yang tercatat atau potongan lebih besar pada run berikut.
    4. Bila hubungan kerja berakhir sebelum lunas, sisa kasbon dicatat
       di panel offboarding dan pilihan penyelesaiannya dicatat HR
       (potong pembayaran terakhir paling banyak 50%, bayar
       tunai/transfer, jadwal lanjut di luar payroll, atau dihapuskan
       perusahaan dengan persetujuan kedua). Sistem tidak otomatis
       memotong pesangon/kompensasi.
    5. Kasbon tidak dapat dihapus; sesudah cair hanya berakhir lunas
       atau dihapuskan dengan persetujuan kedua beralasan.

    #{agreed_line}
    #{signature_line}

    Catatan: apakah persetujuan elektronik di aplikasi ini diterima
    perusahaan sebagai kesepakatan tertulis Pasal 63, atau tetap perlu
    tanda tangan di atas kertas yang diarsipkan, menunggu konfirmasi
    HR/ahli [konfirmasi HR/ahli]. Ringkasan ini arsip kesepakatan.
    """
  end

  ## Pencairan + batal

  @doc """
  Catat pencairan manual (tanggal + metode + bukti opsional):
  hanya siap_cair, loans.manage, bukan kasbon sendiri. Aktif
  hanya sesudah cair tercatat; sistem tidak mentransfer uang.
  """
  def disburse_loan(%Loan{} = loan, user, attrs, file \\ nil) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_manage_not_own(loan, user),
         :ok <- ensure_status(loan, ["siap_cair"]),
         {:ok, disbursed_on} <- parse_paid_on(attrs["disbursed_on"], :disbursed_on),
         :ok <- ensure_method(attrs["disbursement_method"]),
         {:ok, validated} <- validate_optional_proof(file) do
      if validated do
        storage_key = storage_key(loan.employee_id, "bukti-cair", validated.content_type)

        store_and_insert(storage_key, validated, fn ->
          do_disburse(loan, user, disbursed_on, attrs, %{
            disbursement_proof_storage_key: storage_key,
            disbursement_proof_filename: validated.filename,
            disbursement_proof_content_type: validated.content_type,
            disbursement_proof_byte_size: byte_size(validated.binary),
            disbursement_proof_sha256: sha256_hex(validated.binary)
          })
        end)
      else
        do_disburse(loan, user, disbursed_on, attrs, %{})
      end
    end
  end

  defp do_disburse(loan, user, disbursed_on, attrs, proof_attrs) do
    Notifications.transact(fn ->
      updates =
        Map.merge(proof_attrs, %{
          status: "aktif",
          disbursed_on: disbursed_on,
          disbursement_method: String.trim(to_string(attrs["disbursement_method"])),
          disbursed_by_id: user.id,
          outstanding_amount: Loan.final_amount(loan)
        })

      with {:ok, updated} <- update_loan(loan, updates),
           :ok <-
             insert_history(
               updated,
               "dicairkan",
               loan.status,
               "aktif",
               String.trim(to_string(attrs["disbursement_method"])),
               user
             ),
           {:ok, refreshed} <-
             refresh_schedule_status(updated, default_start_period(disbursed_on), user) do
        _ = Events.loan_disbursed(refreshed, user.id)
        {:ok, preload_loan(refreshed)}
      end
    end)
  end

  @doc """
  Batalkan sebelum cair beralasan wajib: pemilik/penginput HR
  atau loans.manage. Sesudah cair tidak bisa batal — hanya
  lunas/dihapuskan. Tidak ada hapus kasbon.
  """
  def cancel_loan(%Loan{} = loan, user, reason) do
    employee = loan_employee(loan)

    cond do
      loan.status not in Loan.waiting_statuses() ->
        {:error, :invalid_status}

      not ((employee && employee.user_id == user.id) or loan.submitted_by_id == user.id or
               can_manage?(user)) ->
        {:error, :unauthorized}

      true ->
        with :ok <- ensure_reason(reason) do
          Notifications.transact(fn ->
            with {:ok, updated} <-
                   update_loan(loan, %{
                     status: "dibatalkan",
                     cancelled_reason: String.trim(reason),
                     cancelled_by_id: user.id,
                     cancelled_at: Attendance.utc_now()
                   }),
                 :ok <-
                   insert_history(
                     updated,
                     "dibatalkan",
                     loan.status,
                     "dibatalkan",
                     String.trim(reason),
                     user
                   ) do
              _ = Events.loan_cancelled(updated, user.id)
              {:ok, preload_loan(updated)}
            end
          end)
        end
    end
  end

  ## Pelunasan dipercepat

  @doc """
  Catat pembayaran di luar slip (tunai/transfer, bukti
  opsional) oleh pemilik atau loans.manage. Jadwal menyusut
  dari belakang; sisa nol = lunas. Ditolak bila cicilan
  sedang menunggu di run draf (sisa bisa dobel potong).
  """
  def record_external_payment(%Loan{} = loan, user, attrs, file \\ nil) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_owner_or_manage(loan, user),
         :ok <- ensure_status(loan, Loan.active_statuses()),
         :ok <- ensure_no_waiting_installment(loan),
         {:ok, amount} <- parse_amount(attrs["amount"]),
         :ok <- ensure_not_over_outstanding(loan, amount),
         {:ok, paid_on} <- parse_paid_on(attrs["paid_on"], :paid_on),
         :ok <- ensure_method(attrs["method"]),
         {:ok, validated} <- validate_optional_proof(file) do
      if validated do
        storage_key = storage_key(loan.employee_id, "bukti-bayar", validated.content_type)

        store_and_insert(storage_key, validated, fn ->
          do_external_payment(loan, user, amount, paid_on, attrs, %{
            proof_storage_key: storage_key,
            proof_filename: validated.filename,
            proof_content_type: validated.content_type,
            proof_byte_size: byte_size(validated.binary),
            proof_sha256: sha256_hex(validated.binary)
          })
        end)
      else
        do_external_payment(loan, user, amount, paid_on, attrs, %{})
      end
    end
  end

  defp do_external_payment(loan, user, amount, paid_on, attrs, proof_attrs) do
    Notifications.transact(fn ->
      repayment_attrs =
        Map.merge(proof_attrs, %{
          loan_id: loan.id,
          kind: "pembayaran_luar",
          status: "terbit",
          amount: amount,
          paid_on: paid_on,
          method: String.trim(to_string(attrs["method"])),
          note: trim_or_nil(attrs["note"]),
          recorded_by_id: user.id
        })

      with {:ok, _repayment} <-
             %Repayment{} |> Repayment.changeset(repayment_attrs) |> Repo.insert(),
           {:ok, updated} <-
             update_loan(loan, %{
               outstanding_amount: loan.outstanding_amount - amount,
               extra_next_amount: min(loan.extra_next_amount, loan.outstanding_amount - amount)
             }),
           :ok <-
             insert_history(
               updated,
               "pembayaran_luar",
               loan.status,
               updated.status,
               trim_or_nil(attrs["note"]) || String.trim(to_string(attrs["method"])),
               user
             ),
           {:ok, settled} <- settle_if_zero(updated, user),
           {:ok, refreshed} <-
             refresh_schedule_status(settled, default_start_period(paid_on), user) do
        if refreshed.status == "lunas", do: Events.loan_paid_off(refreshed, user.id)
        {:ok, preload_loan(refreshed)}
      end
    end)
  end

  @doc """
  Minta potong lebih besar pada run berikut (pemilik atau
  loans.manage, alasan wajib; nominal 0 membatalkan). Berlaku
  pada cicilan payroll berikutnya yang dibuat, tetap tunduk
  batas 50% Pasal 65.
  """
  def set_extra_next(%Loan{} = loan, user, attrs) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_owner_or_manage(loan, user),
         :ok <- ensure_status(loan, Loan.active_statuses()),
         {:ok, amount} <- parse_extra_amount(attrs["extra_next_amount"]),
         :ok <- ensure_not_over_outstanding(loan, amount),
         :ok <- ensure_extra_reason(amount, attrs["extra_next_reason"]) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_loan(loan, %{
                 extra_next_amount: amount,
                 extra_next_reason: trim_or_nil(attrs["extra_next_reason"]),
                 extra_next_by_id: user.id
               }),
             :ok <-
               insert_history(
                 updated,
                 "potong_lebih_besar",
                 loan.status,
                 updated.status,
                 trim_or_nil(attrs["extra_next_reason"]),
                 user
               ) do
          {:ok, preload_loan(updated)}
        end
      end)
    end
  end

  defp parse_extra_amount(value) when value in [nil, "", 0, "0"], do: {:ok, 0}
  defp parse_extra_amount(value), do: parse_amount(value)

  defp ensure_extra_reason(0, _reason), do: :ok
  defp ensure_extra_reason(_amount, reason), do: ensure_reason(reason)

  defp ensure_not_over_outstanding(loan, amount) do
    if amount > loan.outstanding_amount,
      do: {:error, {:over_outstanding, loan.outstanding_amount}},
      else: :ok
  end

  defp settle_if_zero(%Loan{outstanding_amount: 0, status: status} = loan, user)
       when status in ["aktif", "menunggak_jadwal"] do
    with {:ok, updated} <-
           update_loan(loan, %{status: "lunas", extra_next_amount: 0, extra_next_reason: nil}),
         :ok <- insert_history(updated, "lunas", loan.status, "lunas", nil, user) do
      {:ok, updated}
    end
  end

  defp settle_if_zero(%Loan{} = loan, _user), do: {:ok, loan}

  ## Penghapusan berpersetujuan kedua

  @doc "Ajukan penghapusan sisa kasbon beralasan (loans.manage, bukan kasbon sendiri)."
  def request_writeoff(%Loan{} = loan, user, reason) do
    with :ok <- ensure_manage_not_own(loan, user),
         :ok <- ensure_status(loan, Loan.active_statuses()),
         :ok <- ensure_no_waiting_installment(loan),
         :ok <- ensure_reason(reason),
         :ok <- ensure_no_pending_writeoff(loan) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_loan(loan, %{
                 writeoff_reason: String.trim(reason),
                 writeoff_requested_by_id: user.id,
                 writeoff_requested_at: Attendance.utc_now()
               }),
             :ok <-
               insert_history(
                 updated,
                 "penghapusan_diajukan",
                 loan.status,
                 updated.status,
                 String.trim(reason),
                 user
               ) do
          _ = Events.loan_writeoff_requested(updated, user.id)
          {:ok, preload_loan(updated)}
        end
      end)
    end
  end

  @doc """
  Setujui penghapusan: loans.manage kedua, bukan pengaju,
  bukan kasbon sendiri. Sisa menjadi baris penghapusan
  terbit, status dihapuskan. Tidak bisa dihapus diam-diam.
  """
  def approve_writeoff(%Loan{} = loan, user) do
    cond do
      is_nil(loan.writeoff_requested_at) ->
        {:error, :no_writeoff_request}

      loan.writeoff_requested_by_id == user.id ->
        {:error, :writeoff_requester_cannot_approve}

      true ->
        with :ok <- ensure_manage_not_own(loan, user),
             :ok <- ensure_status(loan, Loan.active_statuses()),
             :ok <- ensure_no_waiting_installment(loan) do
          Notifications.transact(fn ->
            with {:ok, _repayment} <-
                   %Repayment{}
                   |> Repayment.changeset(%{
                     loan_id: loan.id,
                     kind: "penghapusan",
                     status: "terbit",
                     amount: loan.outstanding_amount,
                     paid_on: Attendance.jakarta_today(),
                     method: "dihapuskan perusahaan",
                     note: loan.writeoff_reason,
                     recorded_by_id: user.id
                   })
                   |> Repo.insert(),
                 {:ok, updated} <-
                   update_loan(loan, %{
                     status: "dihapuskan",
                     outstanding_amount: 0,
                     extra_next_amount: 0,
                     extra_next_reason: nil,
                     writeoff_approved_by_id: user.id,
                     writeoff_approved_at: Attendance.utc_now()
                   }),
                 :ok <-
                   insert_history(
                     updated,
                     "dihapuskan",
                     loan.status,
                     "dihapuskan",
                     loan.writeoff_reason,
                     user
                   ) do
              _ = Events.loan_writeoff_approved(updated, user.id)
              {:ok, preload_loan(updated)}
            end
          end)
        end
    end
  end

  @doc "Batalkan pengajuan penghapusan yang belum disetujui (pengaju atau loans.manage)."
  def cancel_writeoff_request(%Loan{} = loan, user) do
    cond do
      is_nil(loan.writeoff_requested_at) ->
        {:error, :no_writeoff_request}

      not (can_manage?(user) or loan.writeoff_requested_by_id == user.id) ->
        {:error, :unauthorized}

      true ->
        Notifications.transact(fn ->
          with {:ok, updated} <-
                 update_loan(loan, %{
                   writeoff_reason: nil,
                   writeoff_requested_by_id: nil,
                   writeoff_requested_at: nil
                 }),
               :ok <-
                 insert_history(
                   updated,
                   "penghapusan_diajukan",
                   loan.status,
                   updated.status,
                   "Pengajuan penghapusan dibatalkan",
                   user
                 ) do
            {:ok, preload_loan(updated)}
          end
        end)
    end
  end

  defp ensure_no_pending_writeoff(%Loan{writeoff_requested_at: nil}), do: :ok
  defp ensure_no_pending_writeoff(_loan), do: {:error, :writeoff_already_requested}

  ## Offboarding

  @doc """
  Penanda sisa kasbon karyawan untuk panel offboarding:
  `%{loans, count, total_outstanding}` atau nil bila tidak ada
  sisa. Hanya untuk layar HR (memuat nominal).
  """
  def offboarding_marker(employee_id) do
    loans =
      loan_query()
      |> where(
        [l],
        l.employee_id == ^employee_id and l.status in ^Loan.active_statuses() and
          l.outstanding_amount > 0
      )
      |> Repo.all()
      |> Enum.map(&preload_loan/1)

    if loans == [] do
      nil
    else
      %{
        loans: loans,
        count: length(loans),
        total_outstanding: Enum.sum(Enum.map(loans, & &1.outstanding_amount))
      }
    end
  end

  @doc """
  Catat pilihan penyelesaian sisa kasbon saat karyawan keluar
  (loans.manage, catatan wajib). Pilihan dihapuskan sekaligus
  mengajukan penghapusan yang tetap butuh persetujuan kedua.
  Sistem TIDAK otomatis memotong pesangon/kompensasi.
  """
  def record_exit_settlement(%Loan{} = loan, user, attrs) do
    attrs = stringify_keys(attrs)
    choice = attrs["exit_settlement_choice"]
    note = trim_or_nil(attrs["exit_settlement_note"])

    cond do
      not can_manage?(user) ->
        {:error, :unauthorized}

      loan.status not in Loan.active_statuses() ->
        {:error, :invalid_status}

      choice not in Loan.exit_choices() ->
        {:error, :exit_choice_invalid}

      is_nil(note) ->
        {:error, :exit_note_required}

      true ->
        Notifications.transact(fn ->
          updates = %{
            exit_settlement_choice: choice,
            exit_settlement_note: note,
            exit_settlement_by_id: user.id,
            exit_settlement_at: Attendance.utc_now()
          }

          updates =
            if choice == "dihapuskan" and is_nil(loan.writeoff_requested_at) do
              Map.merge(updates, %{
                writeoff_reason: note,
                writeoff_requested_by_id: user.id,
                writeoff_requested_at: Attendance.utc_now()
              })
            else
              updates
            end

          with {:ok, updated} <- update_loan(loan, updates),
               :ok <-
                 insert_history(
                   updated,
                   "penyelesaian_keluar",
                   loan.status,
                   updated.status,
                   "#{Loan.exit_choice_label(choice)} — #{note}",
                   user
                 ) do
            _ = Events.loan_exit_settlement(updated, user.id)
            {:ok, preload_loan(updated)}
          end
        end)
    end
  end

  ## Integrasi payroll (dipanggil Hris.Payroll di transaksinya)

  @doc "Cicilan menunggu (di run draf mana pun) untuk kasbon ini, atau nil."
  def waiting_installment(loan_id) do
    Repo.one(
      from r in Repayment,
        where: r.loan_id == ^loan_id and r.kind == "cicilan_payroll" and r.status == "menunggu",
        preload: [:payroll_run, :payroll_adjustment]
    )
  end

  defp ensure_no_waiting_installment(%Loan{} = loan) do
    if waiting_installment(loan.id),
      do: {:error, :installment_in_draft_run},
      else: :ok
  end

  @doc """
  Kasbon jatuh tempo cicilan pada run gajian `payday` untuk
  karyawan ber-slip: aktif/menunggak, sisa > 0, mulai potong
  sudah tiba, belum ada cicilan menunggu di run mana pun
  (satu cicilan tidak masuk dua run), dan belum terpotong
  pada periode ini/berikutnya (run mundur tidak dobel).
  """
  def due_loans(employee_ids, %Date{} = payday) do
    waiting_loan_ids =
      Repo.all(
        from r in Repayment,
          where: r.kind == "cicilan_payroll" and r.status == "menunggu",
          select: r.loan_id
      )

    settled_loan_ids =
      Repo.all(
        from r in Repayment,
          where:
            r.kind == "cicilan_payroll" and r.status == "terbit" and
              r.period_payday >= ^payday,
          select: r.loan_id
      )

    Repo.all(
      from l in Loan,
        where:
          l.status in ^Loan.active_statuses() and l.outstanding_amount > 0 and
            l.start_period <= ^payday and l.employee_id in ^employee_ids and
            l.id not in ^waiting_loan_ids and l.id not in ^settled_loan_ids,
        order_by: [asc: l.employee_id, asc: l.disbursed_on, asc: l.id],
        preload: [:employee]
    )
  end

  @doc "Kasbon jatuh tempo karyawan ber-slip yang belum masuk run ini (memblokir pengajuan run)."
  def pending_for_run(employee_ids, %Date{} = payday, run_id) do
    in_run_loan_ids =
      Repo.all(
        from r in Repayment,
          where:
            r.kind == "cicilan_payroll" and r.status == "menunggu" and
              r.payroll_run_id == ^run_id,
          select: r.loan_id
      )

    employee_ids
    |> due_loans(payday)
    |> Enum.reject(&(&1.id in in_run_loan_ids))
  end

  @doc "Catat cicilan masuk run draf (riwayat saja, sisa belum berkurang)."
  def record_entered_run!(%Loan{} = loan, run, actor) do
    :ok =
      insert_history(
        loan,
        "cicilan_masuk_run",
        loan.status,
        loan.status,
        "Run payroll gajian #{Date.to_iso8601(run.payday_date)}",
        actor
      )

    :ok
  end

  @doc "Catat cicilan dilepas dari run (run dihapus/dikecualikan/tanpa slip): kembali menunggu."
  def record_released_from_run!(%Loan{} = loan, run, actor, reason) do
    :ok =
      insert_history(
        loan,
        "cicilan_dilepas_dari_run",
        loan.status,
        loan.status,
        "#{reason} (run gajian #{Date.to_iso8601(run.payday_date)})",
        actor
      )

    :ok
  end

  @doc """
  Cicilan terpotong karena run payroll terbit. Dipanggil di
  dalam transaksi publish `Hris.Payroll`: sisa berkurang
  sekarang (bukan saat draf), status lunas/menunggak/aktif
  diperbarui, batas 50% terpicu + menunggak mengabari HR.
  """
  def settle_installment!(%Repayment{} = repayment, run, actor) do
    loan = Repo.get!(Loan, repayment.loan_id)
    outstanding = max(loan.outstanding_amount - repayment.amount, 0)

    {:ok, updated} =
      update_loan(loan, %{
        outstanding_amount: outstanding,
        installments_paid_count: loan.installments_paid_count + 1,
        extra_next_amount: 0,
        extra_next_reason: nil,
        extra_next_by_id: nil
      })

    :ok =
      insert_history(
        updated,
        "cicilan_terpotong",
        loan.status,
        updated.status,
        "Cicilan ke-#{repayment.installment_number} run gajian " <>
          "#{Date.to_iso8601(run.payday_date)} terbit",
        actor
      )

    if repayment.capped do
      :ok =
        insert_history(
          updated,
          "batas50_terpicu",
          updated.status,
          updated.status,
          "Cicilan dikurangi batas 50% PP 36/2021 Pasal 65; selisih bergeser " <>
            "ke periode berikutnya, tanpa denda/bunga",
          actor
        )

      _ = Events.loan_installment_capped(updated, repayment, actor && actor.id)
    end

    {:ok, settled} = settle_if_zero(updated, actor)
    {:ok, refreshed} = refresh_schedule_status(settled, add_periods(run.payday_date, 1), actor)

    if refreshed.status == "lunas", do: Events.loan_paid_off(refreshed, actor && actor.id)
    refreshed
  end

  # Jadwal memanjang = sisa masih ada tetapi periode tersisa
  # sampai akhir jadwal awal tidak cukup untuk cicilan rata
  # berikutnya (batas 50%/periode terlewat). Status
  # menunggak_jadwal + notifikasi HR sekali per peralihan,
  # tanpa denda/bunga. Kembali aktif bila pelunasan
  # dipercepat membuat jadwal cukup lagi.
  defp refresh_schedule_status(%Loan{status: status} = loan, next_period, user)
       when status in ["aktif", "menunggak_jadwal"] do
    overdue? = schedule_overdue?(loan, next_period)
    new_status = if overdue?, do: "menunggak_jadwal", else: "aktif"

    if new_status == loan.status do
      {:ok, loan}
    else
      with {:ok, updated} <- update_loan(loan, %{status: new_status}),
           :ok <-
             insert_history(
               updated,
               "menunggak_jadwal",
               loan.status,
               new_status,
               if(overdue?,
                 do: "Jadwal memanjang melewati tenor awal; tanpa denda/bunga",
                 else: "Jadwal kembali cukup sesudah pelunasan dipercepat"
               ),
               user
             ) do
        if overdue?, do: Events.loan_overdue_schedule(updated, user && user.id)
        {:ok, updated}
      end
    end
  end

  defp refresh_schedule_status(%Loan{} = loan, _next_period, _user), do: {:ok, loan}

  defp schedule_overdue?(%Loan{outstanding_amount: 0}, _next_period), do: false

  defp schedule_overdue?(%Loan{} = loan, next_period) do
    base = Loan.base_installment(loan)
    remainder = Loan.final_amount(loan) - base * Loan.final_tenor(loan)

    periods_needed =
      if loan.outstanding_amount <= base + remainder do
        1
      else
        # Cicilan rata penuh + satu cicilan ekor.
        div(loan.outstanding_amount - remainder + base - 1, base)
      end

    periods_available =
      months_between(next_period, planned_end_period(loan)) + 1

    periods_needed > max(periods_available, 0)
  end

  defp months_between(%Date{} = from, %Date{} = to) do
    (to.year - from.year) * 12 + (to.month - from.month)
  end

  ## Panel + laporan

  @doc "Panel dashboard: hitungan + total sisa agregat, tanpa nominal per orang."
  def dashboard_panel do
    %{
      waiting_review: count_status("menunggu_pemeriksaan"),
      waiting_approval: count_status("menunggu_persetujuan"),
      waiting_agreement: count_status("menunggu_kesepakatan"),
      ready_to_disburse: count_status("siap_cair"),
      active: count_status("aktif"),
      overdue: count_status("menunggak_jadwal"),
      capped_waiting:
        Repo.aggregate(
          from(r in Repayment,
            where: r.kind == "cicilan_payroll" and r.capped == true and r.status == "menunggu"
          ),
          :count
        ),
      total_outstanding:
        (Repo.one(
           from l in Loan,
             where: l.status in ^Loan.active_statuses(),
             select: coalesce(sum(l.outstanding_amount), 0)
         ) || 0)
        |> Decimal.new()
        |> Decimal.to_integer()
    }
  end

  defp count_status(status) do
    Repo.aggregate(from(l in Loan, where: l.status == ^status), :count)
  end

  @doc """
  Data laporan kasbon rentang periode gajian: aktif + sisa
  (keadaan kini), potongan cicilan terbit per periode dalam
  rentang, menunggak jadwal. Tanpa alasan keperluan.
  """
  def report_data(%Date{} = from, %Date{} = to) do
    active = list_active()

    deductions =
      Repo.all(
        from r in Repayment,
          join: l in Loan,
          on: l.id == r.loan_id,
          where:
            r.kind == "cicilan_payroll" and r.status == "terbit" and
              r.period_payday >= ^from and r.period_payday <= ^to,
          order_by: [asc: r.period_payday, asc: r.id],
          preload: [:payroll_run, loan: {l, [:employee]}]
      )

    %{
      active: active,
      deductions: deductions,
      overdue: Enum.filter(active, &(&1.status == "menunggak_jadwal"))
    }
  end

  ## Helper

  defp update_loan(loan, attrs), do: loan |> Loan.changeset(attrs) |> Repo.update()

  defp insert_history(loan, event, from_status, to_status, reason, actor) do
    case %History{}
         |> History.changeset(%{
           loan_id: loan.id,
           event: event,
           from_status: from_status,
           to_status: to_status,
           reason: reason,
           actor_id: actor && actor.id
         })
         |> Repo.insert() do
      {:ok, _history} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp ensure_status(%Loan{status: status}, allowed) do
    if status in allowed, do: :ok, else: {:error, :invalid_status}
  end

  defp ensure_manage_not_own(loan, user) do
    employee = loan_employee(loan)

    cond do
      not can_manage?(user) -> {:error, :unauthorized}
      employee && employee.user_id == user.id -> {:error, :cannot_approve_own}
      true -> :ok
    end
  end

  defp ensure_owner_or_manage(loan, user) do
    if access(user, loan) == :none, do: {:error, :unauthorized}, else: :ok
  end

  defp ensure_reason(reason) do
    if is_binary(reason) and String.trim(reason) != "",
      do: :ok,
      else: {:error, :reason_required}
  end

  defp ensure_method(method) do
    if is_binary(method) and String.trim(method) != "",
      do: :ok,
      else: {:error, :method_required}
  end

  defp parse_amount(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp parse_amount(value) when is_binary(value) do
    cleaned = value |> String.replace(~r/[^0-9]/, "")

    case Integer.parse(cleaned) do
      {amount, ""} when amount > 0 -> {:ok, amount}
      _other -> {:error, :amount_invalid}
    end
  end

  defp parse_amount(_value), do: {:error, :amount_invalid}

  defp parse_tenor(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp parse_tenor(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {tenor, ""} when tenor > 0 -> {:ok, tenor}
      _other -> {:error, :tenor_invalid}
    end
  end

  defp parse_tenor(_value), do: {:error, :tenor_invalid}

  defp parse_optional_amount(value, default) when value in [nil, ""], do: {:ok, default}

  defp parse_optional_amount(value, _default) do
    case parse_amount(value) do
      {:ok, amount} -> {:ok, amount}
      {:error, _} -> {:error, :amount_invalid}
    end
  end

  defp parse_optional_tenor(value, default) when value in [nil, ""], do: {:ok, default}

  defp parse_optional_tenor(value, _default) do
    case parse_tenor(value) do
      {:ok, tenor} -> {:ok, tenor}
      {:error, _} -> {:error, :tenor_invalid}
    end
  end

  defp parse_paid_on(value, field) do
    date =
      case value do
        %Date{} = date ->
          date

        value when is_binary(value) ->
          value |> String.trim() |> Date.from_iso8601() |> elem_or_nil()

        _other ->
          nil
      end

    cond do
      is_nil(date) -> {:error, :"#{field}_invalid"}
      Date.compare(date, Attendance.jakarta_today()) == :gt -> {:error, :"#{field}_future"}
      true -> {:ok, date}
    end
  end

  defp elem_or_nil({:ok, value}), do: value
  defp elem_or_nil(_other), do: nil

  defp validate_optional_proof(nil), do: {:ok, nil}

  defp validate_optional_proof(file) do
    with :ok <- ensure_storage_ready() do
      Documents.validate_file(file)
    end
  end

  @doc "Pagar produksi jalur dokumen: upload diblokir bila storage bukan S3."
  def storage_blocked?, do: Documents.storage_blocked?()

  defp ensure_storage_ready do
    if storage_blocked?(), do: {:error, :storage_not_configured}, else: :ok
  end

  defp sha256_hex(binary), do: :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)

  defp storage_key(employee_id, kind, content_type) do
    ext =
      Map.get(
        %{
          "image/jpeg" => "jpg",
          "image/png" => "png",
          "image/webp" => "webp",
          "application/pdf" => "pdf"
        },
        content_type,
        "bin"
      )

    unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    "kasbon/#{employee_id}/#{kind}/#{unique}.#{ext}"
  end

  defp store_and_insert(storage_key, validated, insert_fun) do
    case Storage.put(storage_key, validated.binary, validated.content_type) do
      :ok ->
        try do
          case insert_fun.() do
            {:ok, loan} ->
              {:ok, loan}

            {:error, reason} ->
              Storage.delete(storage_key)
              {:error, reason}
          end
        rescue
          error ->
            Storage.delete(storage_key)
            reraise error, __STACKTRACE__
        end

      {:error, reason} ->
        {:error, {:storage_failed, reason}}
    end
  end

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(_value), do: nil

  defp format_rupiah(amount) when is_integer(amount) do
    digits =
      amount
      |> abs()
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1.")
      |> String.reverse()

    "Rp #{digits}"
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp format_date(_other), do: "-"

  defp format_datetime(%DateTime{} = datetime) do
    datetime |> Attendance.to_jakarta() |> Calendar.strftime("%d/%m/%Y %H.%M")
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, ""} -> int
      _other -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end

  defp stringify_keys(_attrs), do: %{}
end
