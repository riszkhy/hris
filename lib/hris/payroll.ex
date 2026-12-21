defmodule Hris.Payroll do
  @moduledoc """
  Payroll & slip gaji (FR-07, Prioritas 2, SRS §4.5).

  Komponen: gaji pokok + tunjangan + uang makan + uang transport
  (makan/transport per hari hadir) + lembur disetujui − BPJS − PPh 21.
  Cut-off 21 bulan lalu – 20 bulan ini, gajian + slip tanggal 25.
  Karyawan Harian: upah per hari hadir + lembur flat, BPJS wajib
  minimal JKK + JKM (porsi perusahaan).

  Semua nominal rupiah bulat (integer); pembulatan setengah ke atas
  per komponen. Angka perusahaan tidak dikarang: konfigurasi gaji
  per karyawan diisi HR (`Hris.Payroll.SalaryConfig`, kosong != nol),
  tarif lembur/kelipatan libur dari konfigurasi (OI-05/OI-06/OI-09).
  Karyawan yang konfigurasi wajibnya belum lengkap tidak dibuatkan
  slip dan dilaporkan; baris lembur yang tarif/kelipatannya belum
  dikonfigurasi ditandai `incomplete` + peringatan dan run tidak bisa
  diterbitkan — tidak dibayar diam-diam dengan tarif dasar.

  BPJS memakai tarif referensi standar yang terkonfigurasi
  (`config :hris, :payroll`, satuan basis poin) — bukan keputusan
  perusahaan. BPJS selama probation/kontrak (OI-08) adalah toggle
  konfigurasi. PPh 21 manual oleh HR (default 0, mesin TER tidak
  dibangun): dikoreksi HR pada jendela koreksi 21–25.
  """
  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Payroll.{Correction, Payslip, Run, SalaryConfig}
  alias Hris.Repo

  # Tarif referensi BPJS standar (basis poin: 100 = 1%). Terkonfigurasi
  # lewat `config :hris, :payroll, bpjs: %{...}` / env (runtime.exs).
  @bpjs_reference %{
    kesehatan_employee_bp: 100,
    kesehatan_employer_bp: 400,
    kesehatan_wage_cap: 12_000_000,
    jht_employee_bp: 200,
    jht_employer_bp: 370,
    jp_employee_bp: 100,
    jp_employer_bp: 200,
    jp_wage_cap: 10_547_400,
    jkk_employer_bp: 24,
    jkm_employer_bp: 30
  }

  @correctable_fields [
    :basic_salary,
    :allowance,
    :meal_amount,
    :transport_amount,
    :daily_wage_amount,
    :overtime_amount,
    :bpjs_employee_total,
    :pph21_amount
  ]

  ## Konfigurasi

  @doc "Konfigurasi payroll efektif (referensi BPJS + config aplikasi + tarif lembur)."
  def config do
    payroll = Application.get_env(:hris, :payroll, [])
    overtime = Application.get_env(:hris, :overtime, [])

    %{
      bpjs: Map.merge(@bpjs_reference, Map.new(Keyword.get(payroll, :bpjs, %{}))),
      # Toggle OI-08: default referensi true, belum diputuskan perusahaan.
      bpjs_for_probation: Keyword.get(payroll, :bpjs_for_probation, true),
      bpjs_for_contract: Keyword.get(payroll, :bpjs_for_contract, true),
      overtime_rate_per_hour: Keyword.get(overtime, :rate_per_hour),
      overtime_flat_rate: Keyword.get(overtime, :flat_rate),
      overtime_daily_flat_per_hour: Keyword.get(overtime, :daily_flat_per_hour),
      overtime_holiday_multiplier: Keyword.get(overtime, :holiday_multiplier)
    }
  end

  def correctable_fields, do: @correctable_fields

  @doc "Format rupiah bulat: `format_rupiah(5_828_000)` -> `\"Rp 5.828.000\"`."
  def format_rupiah(amount) when is_integer(amount) do
    sign = if amount < 0, do: "-", else: ""

    digits =
      amount
      |> abs()
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1.")
      |> String.reverse()

    "#{sign}Rp #{digits}"
  end

  ## Periode

  @doc """
  Periode cut-off untuk gajian tanggal 25 pada `year`/`month`:
  21 bulan lalu – 20 bulan ini. Contoh gajian 25 Nov 2026 dihitung
  dari absensi 21 Okt – 20 Nov 2026.
  """
  def period_for_payday(year, month) when month in 1..12 do
    payday = Date.new!(year, month, 25)
    period_end = Date.new!(year, month, 20)

    period_start =
      if month == 1,
        do: Date.new!(year - 1, 12, 21),
        else: Date.new!(year, month - 1, 21)

    %{period_start: period_start, period_end: period_end, payday_date: payday}
  end

  @doc "True bila `date` (tanggal atribusi absensi) masuk periode cut-off run."
  def in_period?(%Run{} = run, %Date{} = date) do
    Date.compare(date, run.period_start) != :lt and Date.compare(date, run.period_end) != :gt
  end

  ## Konfigurasi gaji per karyawan

  def get_salary_config(employee_id) do
    Repo.get_by(SalaryConfig, employee_id: employee_id)
  end

  def change_salary_config(%SalaryConfig{} = config, attrs \\ %{}) do
    SalaryConfig.changeset(config, attrs)
  end

  @doc "Simpan (buat/perbarui) konfigurasi gaji karyawan oleh HR."
  def upsert_salary_config(%Employee{} = employee, attrs) do
    config = get_salary_config(employee.id) || %SalaryConfig{employee_id: employee.id}

    config
    |> SalaryConfig.changeset(attrs)
    |> Repo.insert_or_update()
  end

  @doc """
  Alasan konfigurasi gaji karyawan belum lengkap untuk payroll.
  Kosong = lengkap. Isi 0 eksplisit dianggap lengkap (komponen
  memang tidak ada); kolom kosong berarti belum diisi HR.
  """
  def missing_config_reasons(%Employee{status: "harian"}, nil),
    do: ["konfigurasi gaji belum diisi (upah harian, tarif makan, tarif transport)"]

  def missing_config_reasons(%Employee{status: "harian"}, %SalaryConfig{} = config) do
    []
    |> require_field(config.daily_wage, "upah harian belum diisi")
    |> require_field(config.meal_daily_rate, "tarif uang makan belum diisi")
    |> require_field(config.transport_daily_rate, "tarif uang transport belum diisi")
  end

  def missing_config_reasons(%Employee{}, nil),
    do: ["konfigurasi gaji belum diisi (gaji pokok, tunjangan, tarif makan, tarif transport)"]

  def missing_config_reasons(%Employee{}, %SalaryConfig{} = config) do
    []
    |> require_field(config.basic_salary, "gaji pokok belum diisi")
    |> require_field(config.allowance, "tunjangan belum diisi")
    |> require_field(config.meal_daily_rate, "tarif uang makan belum diisi")
    |> require_field(config.transport_daily_rate, "tarif uang transport belum diisi")
  end

  defp require_field(reasons, nil, message), do: reasons ++ [message]
  defp require_field(reasons, _value, _message), do: reasons

  ## Run

  def list_runs do
    Repo.all(from r in Run, order_by: [desc: r.payday_date])
  end

  def get_run!(id) do
    Run
    |> Repo.get!(id)
    |> Repo.preload(payslips: [:employee, corrections: :corrected_by])
  end

  # Catatan RBAC Sprint 10: user nil = panggilan internal/sistem
  # (test, skrip) dan melewati cek izin; semua jalur UI selalu
  # mengirim user login sehingga izin ditegakkan di sana.
  @doc "Buat run draf untuk gajian tanggal 25 pada tahun/bulan tersebut."
  def create_run(year, month, user) do
    if user && not Hris.Authorization.can?(user, "payroll.manage") do
      {:error, :unauthorized}
    else
      do_create_run(year, month, user)
    end
  end

  defp do_create_run(year, month, user) do
    period = period_for_payday(year, month)

    %Run{}
    |> Run.changeset(Map.merge(period, %{status: "draft", created_by_id: user && user.id}))
    |> Repo.insert()
  end

  @doc """
  Karyawan aktif yang belum punya slip di run ini karena konfigurasi
  gaji belum lengkap: `[%{employee: ..., reasons: [...]}]`.
  """
  def missing_config_employees(%Run{} = run) do
    payslip_employee_ids =
      Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id, select: p.employee_id)

    Employee
    |> where([e], e.active == true)
    |> order_by([e], asc: e.name)
    |> Repo.all()
    |> Enum.reject(&(&1.id in payslip_employee_ids))
    |> Enum.map(fn employee ->
      %{
        employee: employee,
        reasons: missing_config_reasons(employee, get_salary_config(employee.id))
      }
    end)
    |> Enum.reject(&(&1.reasons == []))
  end

  @doc """
  Generate (atau generate ulang) slip draf dari absensi + lembur
  disetujui dalam cut-off. Hanya run draf; generate ulang menghapus
  slip draf lama beserta koreksinya. Karyawan berkonfigurasi belum
  lengkap dilewati dan dilaporkan, bukan diisi nol diam-diam.
  """
  def generate_payslips(%Run{status: "published"}, _user), do: {:error, :published}

  def generate_payslips(%Run{} = run, user) do
    if user && not Hris.Authorization.can?(user, "payroll.manage") do
      {:error, :unauthorized}
    else
      do_generate_payslips(run)
    end
  end

  defp do_generate_payslips(run) do
    cfg = config()

    employees =
      Employee
      |> where([e], e.active == true)
      |> order_by([e], asc: e.name)
      |> Repo.all()

    Repo.transaction(fn ->
      Repo.delete_all(from p in Payslip, where: p.payroll_run_id == ^run.id)

      results =
        Enum.map(employees, fn employee ->
          salary = get_salary_config(employee.id)

          case missing_config_reasons(employee, salary) do
            [] ->
              attrs = calculate_payslip(run, employee, salary, cfg)
              {:ok, payslip} = %Payslip{} |> Payslip.changeset(attrs) |> Repo.insert()
              {:generated, payslip}

            reasons ->
              {:missing, %{employee: employee, reasons: reasons}}
          end
        end)

      generated = for {:generated, payslip} <- results, do: payslip
      missing = for {:missing, entry} <- results, do: entry

      %{
        generated: length(generated),
        incomplete: Enum.count(generated, & &1.incomplete),
        missing: missing
      }
    end)
  end

  @doc """
  Terbitkan run: slip terlihat karyawan, run immutable. Ditolak bila
  belum ada slip atau masih ada slip incomplete (tarif/kelipatan
  belum dikonfigurasi).
  """
  def publish_run(%Run{status: "published"}, _user), do: {:error, :published}

  def publish_run(%Run{} = run, user) do
    payslips = Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id)

    cond do
      user && not Hris.Authorization.can?(user, "payroll.publish") ->
        {:error, :unauthorized}

      payslips == [] ->
        {:error, :no_payslips}

      Enum.any?(payslips, & &1.incomplete) ->
        {:error, :incomplete_payslips}

      true ->
        # Sprint 12 FR-10 (P1): publish + notifikasi per pemilik
        # slip (tanpa nominal) satu transaksi; karyawan tanpa akun
        # aktif dilewati terhitung di log.
        Notifications.transact(fn ->
          with {:ok, published} <-
                 run
                 |> Run.changeset(%{
                   status: "published",
                   published_at: DateTime.utc_now(:second),
                   published_by_id: user && user.id
                 })
                 |> Repo.update() do
            notified = Events.payslips_published(published, payslips)

            Logger.info(
              "Slip terbit run #{published.id}: notifikasi dibuat #{notified.created}, " <>
                "dilewati tanpa akun aktif #{notified.skipped_without_account}"
            )

            {:ok, published}
          end
        end)
    end
  end

  @doc """
  Koreksi komponen slip draf oleh HR (jendela 21–25): setiap field
  yang berubah tercatat audit (lama/baru/pelaku/alasan), bruto dan
  bersih dihitung ulang. Slip terbit tidak bisa dikoreksi. Koreksi
  komponen upah tidak menghitung ulang BPJS — koreksi
  `bpjs_employee_total` secara eksplisit bila perlu (rincian BPJS
  tetap hasil generate).
  """
  def correct_payslip(%Payslip{} = payslip, attrs, user, reason \\ nil) do
    run = Repo.get!(Run, payslip.payroll_run_id)

    cond do
      user && not Hris.Authorization.can?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status == "published" ->
        {:error, :published}

      true ->
        changes =
          for field <- @correctable_fields,
              value = parse_amount(attrs, field),
              not is_nil(value),
              value != Map.fetch!(payslip, field) do
            {field, Map.fetch!(payslip, field), value}
          end

        cond do
          Enum.any?(changes, fn {_field, _old, new} -> new < 0 end) ->
            {:error, :negative_amount}

          changes == [] ->
            {:ok, payslip}

          true ->
            Repo.transaction(fn ->
              updated_attrs =
                changes
                |> Map.new(fn {field, _old, new} -> {field, new} end)
                |> recompute_totals(payslip)

              {:ok, updated} = payslip |> Payslip.changeset(updated_attrs) |> Repo.update()

              for {field, old, new} <- changes do
                {:ok, _} =
                  %Correction{}
                  |> Correction.changeset(%{
                    payslip_id: payslip.id,
                    field: Atom.to_string(field),
                    old_value: old,
                    new_value: new,
                    reason: reason,
                    corrected_by_id: user && user.id
                  })
                  |> Repo.insert()
              end

              updated
            end)
        end
    end
  end

  defp recompute_totals(changes, payslip) do
    merged = Map.merge(Map.take(payslip, @correctable_fields), changes)

    gross =
      merged.basic_salary + merged.allowance + merged.meal_amount + merged.transport_amount +
        merged.daily_wage_amount + merged.overtime_amount

    Map.merge(changes, %{
      gross_amount: gross,
      net_amount: gross - merged.bpjs_employee_total - merged.pph21_amount
    })
  end

  defp parse_amount(attrs, field) do
    case Map.get(attrs, Atom.to_string(field), Map.get(attrs, field)) do
      nil ->
        nil

      "" ->
        nil

      value when is_integer(value) ->
        value

      value when is_binary(value) ->
        case Integer.parse(String.trim(value)) do
          {amount, ""} -> amount
          _ -> nil
        end

      _ ->
        nil
    end
  end

  ## Slip karyawan

  @doc "Slip terbit milik karyawan, terbaru dulu. Draf tidak pernah tampil."
  def list_published_payslips_for_employee(employee_id) do
    Repo.all(
      from p in Payslip,
        join: r in Run,
        on: r.id == p.payroll_run_id,
        where: p.employee_id == ^employee_id and r.status == "published",
        order_by: [desc: r.payday_date],
        preload: [payroll_run: r]
    )
  end

  @doc "Satu slip terbit milik karyawan; nil bila bukan miliknya / masih draf."
  def get_own_published_payslip(employee_id, payslip_id) do
    Repo.one(
      from p in Payslip,
        join: r in Run,
        on: r.id == p.payroll_run_id,
        where: p.id == ^payslip_id and p.employee_id == ^employee_id and r.status == "published",
        preload: [payroll_run: r]
    )
  end

  def list_corrections(payslip_id) do
    Repo.all(
      from c in Correction,
        where: c.payslip_id == ^payslip_id,
        order_by: [asc: c.inserted_at, asc: c.id],
        preload: [:corrected_by]
    )
  end

  ## Hitungan

  defp calculate_payslip(run, employee, salary, cfg) do
    attendance_days = attendance_days(employee.id, run)
    {overtime_minutes, overtime_amount, overtime_warnings} = overtime_totals(employee, run, cfg)

    meal = salary.meal_daily_rate * attendance_days
    transport = salary.transport_daily_rate * attendance_days

    {basic, allowance, daily_wage_amount, wage_base} =
      if employee.status == "harian" do
        daily = salary.daily_wage * attendance_days
        {0, 0, daily, daily}
      else
        {salary.basic_salary, salary.allowance, 0, salary.basic_salary + salary.allowance}
      end

    {bpjs, bpjs_warnings} = bpjs_breakdown(employee, salary, wage_base, run.period_end, cfg)

    gross = basic + allowance + meal + transport + daily_wage_amount + overtime_amount
    warnings = overtime_warnings ++ bpjs_warnings

    Map.merge(bpjs, %{
      payroll_run_id: run.id,
      employee_id: employee.id,
      employee_status: employee.status,
      attendance_days: attendance_days,
      basic_salary: basic,
      allowance: allowance,
      meal_amount: meal,
      transport_amount: transport,
      daily_wage_amount: daily_wage_amount,
      overtime_minutes: overtime_minutes,
      overtime_amount: overtime_amount,
      gross_amount: gross,
      bpjs_wage_base: wage_base,
      pph21_amount: 0,
      net_amount: gross - bpjs.bpjs_employee_total,
      incomplete: overtime_warnings != [],
      warnings: warnings
    })
  end

  defp attendance_days(employee_id, run) do
    Repo.one(
      from a in AttendanceRecord,
        where:
          a.employee_id == ^employee_id and a.attendance_date >= ^run.period_start and
            a.attendance_date <= ^run.period_end,
        select: count(a.attendance_date, :distinct)
    ) || 0
  end

  # Hanya lembur disetujui yang tanggal mulai (Jakarta) masuk cut-off.
  # Baris yang tarif/kelipatannya belum dikonfigurasi dikeluarkan dari
  # nominal dan ditandai peringatan, tidak dibayar tarif dasar diam-diam.
  defp overtime_totals(employee, run, cfg) do
    requests =
      Repo.all(
        from o in OvertimeRequest,
          where: o.employee_id == ^employee.id and o.status == "disetujui",
          order_by: [asc: o.planned_start_at]
      )
      |> Enum.filter(fn request ->
        date = request.planned_start_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
        in_period?(run, date)
      end)

    Enum.reduce(requests, {0, 0, []}, fn request, {minutes, amount, warnings} ->
      req_minutes = OvertimeRequest.planned_minutes(request)

      case overtime_amount(employee, request, req_minutes, cfg) do
        {:ok, req_amount} ->
          {minutes + req_minutes, amount + req_amount, warnings}

        {:error, warning} ->
          {minutes + req_minutes, amount, warnings ++ [warning]}
      end
    end)
  end

  defp overtime_amount(employee, request, minutes, cfg) do
    with {:ok, base} <- overtime_base(employee, request, minutes, cfg) do
      if request.day_type == "libur" do
        case cfg.overtime_holiday_multiplier do
          nil ->
            {:error,
             "lembur hari libur belum dihitung: kelipatan tarif libur belum dikonfigurasi (OI-06)"}

          multiplier ->
            {:ok, round_half_up(base * multiplier)}
        end
      else
        {:ok, base}
      end
    end
  end

  defp overtime_base(%Employee{status: "harian"}, _request, minutes, cfg) do
    case cfg.overtime_daily_flat_per_hour do
      nil ->
        {:error, "lembur Harian belum dihitung: tarif flat per jam belum dikonfigurasi (OI-09)"}

      rate ->
        {:ok, round_half_up(rate * minutes / 60)}
    end
  end

  defp overtime_base(_employee, %OvertimeRequest{rate_mode: "per_jam"}, minutes, cfg) do
    case cfg.overtime_rate_per_hour do
      nil -> {:error, "lembur per jam belum dihitung: tarif per jam belum dikonfigurasi"}
      rate -> {:ok, round_half_up(rate * minutes / 60)}
    end
  end

  defp overtime_base(_employee, %OvertimeRequest{rate_mode: "flat"}, _minutes, cfg) do
    case cfg.overtime_flat_rate do
      nil -> {:error, "lembur flat belum dihitung: tarif flat belum dikonfigurasi"}
      rate -> {:ok, rate}
    end
  end

  # Rincian BPJS. Dasar upah: pokok + tunjangan (tetap/kontrak) atau
  # total upah harian periode itu (Harian); lembur/makan/transport
  # tidak masuk dasar. Harian default hanya JKK+JKM porsi perusahaan;
  # program lain hanya bila `bpjs_full_enrolled`. Toggle probation/
  # kontrak (OI-08) dari konfigurasi.
  defp bpjs_breakdown(employee, salary, wage_base, period_end, cfg) do
    rates = cfg.bpjs
    zero = zero_bpjs()

    cond do
      employee.status == "harian" and not salary.bpjs_full_enrolled ->
        jkk = bp_amount(wage_base, rates.jkk_employer_bp)
        jkm = bp_amount(wage_base, rates.jkm_employer_bp)

        {Map.merge(zero, %{
           bpjs_jkk_employer: jkk,
           bpjs_jkm_employer: jkm,
           bpjs_employer_total: jkk + jkm
         }), []}

      Employee.in_probation?(employee, period_end) and not cfg.bpjs_for_probation ->
        {zero,
         ["BPJS tidak dihitung: toggle BPJS selama probation mati (OI-08 belum diputuskan)"]}

      employee.status == "kontrak" and not cfg.bpjs_for_contract ->
        {zero,
         ["BPJS tidak dihitung: toggle BPJS karyawan kontrak mati (OI-08 belum diputuskan)"]}

      true ->
        kesehatan_base = min(wage_base, rates.kesehatan_wage_cap)
        jp_base = min(wage_base, rates.jp_wage_cap)

        breakdown = %{
          bpjs_kesehatan_employee: bp_amount(kesehatan_base, rates.kesehatan_employee_bp),
          bpjs_kesehatan_employer: bp_amount(kesehatan_base, rates.kesehatan_employer_bp),
          bpjs_jht_employee: bp_amount(wage_base, rates.jht_employee_bp),
          bpjs_jht_employer: bp_amount(wage_base, rates.jht_employer_bp),
          bpjs_jp_employee: bp_amount(jp_base, rates.jp_employee_bp),
          bpjs_jp_employer: bp_amount(jp_base, rates.jp_employer_bp),
          bpjs_jkk_employer: bp_amount(wage_base, rates.jkk_employer_bp),
          bpjs_jkm_employer: bp_amount(wage_base, rates.jkm_employer_bp)
        }

        employee_total =
          breakdown.bpjs_kesehatan_employee + breakdown.bpjs_jht_employee +
            breakdown.bpjs_jp_employee

        employer_total =
          breakdown.bpjs_kesehatan_employer + breakdown.bpjs_jht_employer +
            breakdown.bpjs_jp_employer + breakdown.bpjs_jkk_employer +
            breakdown.bpjs_jkm_employer

        {Map.merge(breakdown, %{
           bpjs_employee_total: employee_total,
           bpjs_employer_total: employer_total
         }), []}
    end
  end

  defp zero_bpjs do
    %{
      bpjs_kesehatan_employee: 0,
      bpjs_kesehatan_employer: 0,
      bpjs_jht_employee: 0,
      bpjs_jht_employer: 0,
      bpjs_jp_employee: 0,
      bpjs_jp_employer: 0,
      bpjs_jkk_employer: 0,
      bpjs_jkm_employer: 0,
      bpjs_employee_total: 0,
      bpjs_employer_total: 0
    }
  end

  # basis poin -> rupiah, pembulatan setengah ke atas.
  defp bp_amount(base, bp), do: div(base * bp + 5_000, 10_000)

  defp round_half_up(value) when is_integer(value), do: value
  defp round_half_up(value) when is_float(value), do: floor(value + 0.5)
end
