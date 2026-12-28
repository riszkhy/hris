defmodule Hris.Thr do
  @moduledoc """
  THR keagamaan (FR-22 Sprint 23 §4, Permenaker 6/2016).

  Run THR terpisah dari payroll bulanan: hari raya (daftar usulan
  + lainnya) + tahun + tanggal hari raya + tanggal bayar diisi HR
  (sistem tidak mengarang kalender hari raya; default bayar H-7,
  peringatan keras bila lewat H-7), pengali kebijakan default 1x,
  kelompok penerima semua/daftar terpilih (sistem tidak menyimpan
  agama) + pengecualian per karyawan beralasan terlihat pemeriksa.

  Penerima: karyawan aktif masa kerja ≥1 bulan penuh
  (`hire_date` → tanggal hari raya) semua status; <1 bulan tampil
  sebagai baris belum berhak. ≥12 bulan = 1 × upah sebulan,
  1–<12 bulan = bulan/12 × upah sebulan, pembulatan ke bawah
  rupiah penuh. Upah sebulan Tetap/Kontrak = `basic_salary +
  allowance` snapshot konfigurasi gaji (makan/transport harian
  bukan tunjangan tetap); Harian = rata-rata bruto slip payroll
  terbit (≥12 bulan: 12 bulan terakhir; <12: rata-rata selama
  masa kerja), bulan tanpa slip dihitung 0 dan ditandai, tanpa
  slip sama sekali = incomplete + dasar manual beralasan.
  Koreksi nominal beralasan teraudit, hitungan sistem tersimpan
  di samping final. Tambah manual karyawan nonaktif yang hubungan
  kerjanya berakhir sejak 30 hari sebelum hari raya (Pasal 7)
  beralasan + penanda dasar.

  Maker-checker persis Sprint 22: draf → menunggu persetujuan →
  disetujui → terbit, maker ≠ checker, penyetuju tidak
  menerbitkan, edit terkunci sesudah diajukan, tolak beralasan
  kembali draf, snapshot total + perbandingan run THR terbit
  sebelumnya, peringatan karyawan sama di dua run THR terbit
  setahun (tidak memblokir). Pengingat H-30/H-14/H-7 belum terbit
  ke `payroll.manage` + `payroll.approve` dedupe.

  Pajak (§4.4): tidak dipotong di slip THR. `Hris.Payroll`
  memasukkan nominal THR terbit sebagai baris penyesuaian bernama
  "THR {hari raya}" kena pajak ke bruto TER payroll bulanan bulan
  tanggal bayar (anti dobel `thr_payslip_id`); payroll bulan itu
  terbit/locked duluan → masuk bulan berikut penanda koreksi masa
  pajak. Tanpa profil pajak slip THR tetap terbit, panel
  kelengkapan pajak menandai penerimanya.

  Tanpa permission baru (tetap 43): lihat `payroll.view`/
  `payroll.approve`, kelola `payroll.manage`, setujui
  `payroll.approve`, terbitkan `payroll.publish`, ekspor
  `reports.export_payroll`. User nil = panggilan internal/sistem
  (test) melewati cek izin, pola payroll.
  """
  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Payroll
  alias Hris.Payroll.Run, as: PayrollRun
  alias Hris.Repo
  alias Hris.Thr.{Correction, Exclusion, Payslip, Run, RunApproval}

  @reminder_offsets [30, 14, 7]

  ## Izin

  def can_view?(user),
    do:
      Hris.Authorization.can?(user, "payroll.view") or
        Hris.Authorization.can?(user, "payroll.approve") or
        Hris.Authorization.can?(user, "payroll.manage")

  def can_view_detail?(user),
    do:
      Hris.Authorization.can?(user, "payroll.view") or
        Hris.Authorization.can?(user, "payroll.manage")

  def can_manage?(user), do: Hris.Authorization.can?(user, "payroll.manage")
  def can_approve?(user), do: Hris.Authorization.can?(user, "payroll.approve")
  def can_publish?(user), do: Hris.Authorization.can?(user, "payroll.publish")

  defp authorized?(nil, _permission), do: true
  defp authorized?(user, permission), do: Hris.Authorization.can?(user, permission)

  ## Run: baca

  def list_runs do
    Repo.all(from r in Run, order_by: [desc: r.holiday_date, desc: r.id])
  end

  def get_run!(id) do
    Run
    |> Repo.get!(id)
    |> Repo.preload(payslips: [:employee, corrections: :actor])
  end

  def get_run(id) do
    case Repo.get(Run, id) do
      nil -> nil
      run -> Repo.preload(run, payslips: [:employee, corrections: :actor])
    end
  end

  @doc "Slip THR run terurut nama karyawan (penerima + belum berhak)."
  def list_payslips(%Run{} = run) do
    Repo.all(
      from p in Payslip,
        join: e in assoc(p, :employee),
        where: p.thr_run_id == ^run.id,
        order_by: [asc: p.kind, asc: e.name],
        preload: [employee: e, corrections: :actor]
    )
  end

  def list_exclusions(%Run{} = run) do
    Repo.all(
      from x in Exclusion,
        where: x.thr_run_id == ^run.id,
        order_by: [asc: x.id],
        preload: [:employee, :created_by]
    )
  end

  def excluded_employee_ids(%Run{} = run) do
    Repo.all(from x in Exclusion, where: x.thr_run_id == ^run.id, select: x.employee_id)
  end

  def list_approvals(%Run{} = run) do
    Repo.all(
      from a in RunApproval,
        where: a.thr_run_id == ^run.id,
        order_by: [asc: a.inserted_at, asc: a.id],
        preload: [:actor]
    )
  end

  @doc "Karyawan aktif untuk pilihan penerima daftar."
  def list_active_employees do
    Repo.all(from e in Employee, where: e.active == true, order_by: [asc: e.name])
  end

  @doc """
  Karyawan nonaktif untuk tambah manual pasca-PHK, beserta
  offboarding terakhirnya bila ada (tanggal akhir + jenis keluar
  sebagai penanda dasar).
  """
  def list_inactive_employees do
    employees =
      Repo.all(from e in Employee, where: e.active == false, order_by: [asc: e.name])

    offboardings =
      Repo.all(
        from o in Hris.Offboarding.EmployeeOffboarding,
          where: o.status != "dibatalkan",
          order_by: [desc: o.effective_on, desc: o.id]
      )
      |> Enum.group_by(& &1.employee_id)
      |> Map.new(fn {employee_id, rows} -> {employee_id, hd(rows)} end)

    Enum.map(employees, fn employee ->
      %{employee: employee, offboarding: offboardings[employee.id]}
    end)
  end

  ## Run: buat/ubah (hanya draf)

  @doc """
  Buat run THR draf (gate `payroll.manage`). Tanggal bayar kosong
  = H-7 tanggal hari raya; tahun kosong = tahun tanggal hari
  raya; nama hari raya kosong = label daftar (lainnya wajib teks
  bebas HR). Pengali menerima "1", "1.5", "1,5" atau basis poin
  lewat `multiplier_bp`.
  """
  def create_run(attrs, user) do
    if authorized?(user, "payroll.manage") do
      attrs =
        attrs
        |> normalize_run_attrs()
        |> Map.merge(%{
          "status" => "draft",
          "created_by_id" => user && user.id,
          "last_edited_by_id" => user && user.id,
          "last_edited_at" => DateTime.utc_now(:second)
        })

      %Run{} |> Run.changeset(attrs) |> Repo.insert()
    else
      {:error, :unauthorized}
    end
  end

  @doc "Ubah run draf; terkunci sesudah diajukan (edit terkunci Sprint 22)."
  def update_run(%Run{} = run, attrs, user) do
    cond do
      not authorized?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status == "published" ->
        {:error, :published}

      run.status != "draft" ->
        {:error, :locked}

      true ->
        attrs =
          attrs
          |> normalize_run_attrs(run)
          |> Map.merge(%{
            "last_edited_by_id" => user && user.id,
            "last_edited_at" => DateTime.utc_now(:second)
          })

        run |> Run.changeset(attrs) |> Repo.update()
    end
  end

  defp normalize_run_attrs(attrs, existing \\ nil) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    holiday_key = attrs["holiday_key"] || (existing && existing.holiday_key)
    holiday_date = parse_date(attrs["holiday_date"]) || (existing && existing.holiday_date)

    holiday_name =
      cond do
        not blank?(attrs["holiday_name"]) -> String.trim(attrs["holiday_name"])
        holiday_key && holiday_key != "lainnya" -> Run.holiday_label(holiday_key)
        existing -> existing.holiday_name
        true -> nil
      end

    payment_date =
      parse_date(attrs["payment_date"]) || (existing && existing.payment_date) ||
        (holiday_date && Date.add(holiday_date, -7))

    year =
      parse_integer(attrs["year"]) || (holiday_date && holiday_date.year) ||
        (existing && existing.year)

    multiplier_bp =
      parse_multiplier_bp(attrs["multiplier"]) || parse_integer(attrs["multiplier_bp"]) ||
        (existing && existing.multiplier_bp) || 10_000

    recipient_mode =
      attrs["recipient_mode"] || (existing && existing.recipient_mode) || "semua"

    recipient_ids =
      cond do
        recipient_mode == "semua" ->
          []

        is_list(attrs["recipient_employee_ids"]) ->
          attrs["recipient_employee_ids"]
          |> Enum.map(&parse_integer/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()

        existing ->
          existing.recipient_employee_ids

        true ->
          []
      end

    %{
      "holiday_key" => holiday_key,
      "holiday_name" => holiday_name,
      "year" => year,
      "holiday_date" => holiday_date,
      "payment_date" => payment_date,
      "multiplier_bp" => multiplier_bp,
      "recipient_mode" => recipient_mode,
      "recipient_employee_ids" => recipient_ids
    }
  end

  @doc "Parse pengali teks (\"1\", \"1.5\", \"1,5\") ke basis poin; nil bila tidak valid."
  def parse_multiplier_bp(nil), do: nil
  def parse_multiplier_bp(""), do: nil

  def parse_multiplier_bp(value) when is_number(value) do
    bp = round(value * 10_000)
    if bp > 0, do: bp
  end

  def parse_multiplier_bp(value) when is_binary(value) do
    normalized = value |> String.trim() |> String.replace(",", ".")

    case Float.parse(normalized) do
      {number, ""} when number > 0 -> round(number * 10_000)
      _ -> nil
    end
  end

  def parse_multiplier_bp(_value), do: nil

  defp parse_date(%Date{} = date), do: date

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_value), do: nil

  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false

  ## Masa kerja + hitungan

  @doc """
  Bulan penuh masa kerja dari `hire_date` sampai `until_date`
  (tanggal hari raya; tambah manual: tanggal akhir kerja). Sisa
  hari di bawah sebulan tidak dibulatkan ke atas. Tanggal
  gabung akhir bulan memakai hari terakhir bulan tujuan sebagai
  ulang bulan (31 Jan → 28 Feb = 1 bulan penuh).
  """
  def service_months(nil, _until_date), do: 0

  def service_months(%Date{} = hire_date, %Date{} = until_date) do
    if Date.compare(until_date, hire_date) == :lt do
      0
    else
      approx =
        (until_date.year - hire_date.year) * 12 + (until_date.month - hire_date.month)

      cond do
        Date.compare(add_months(hire_date, approx), until_date) == :gt -> approx - 1
        true -> approx
      end
      |> max(0)
    end
  end

  @doc "Tambah bulan kalender dengan clamp hari akhir bulan."
  def add_months(%Date{} = date, months) when is_integer(months) do
    total = date.year * 12 + (date.month - 1) + months
    year = div(total, 12)
    month = rem(total, 12) + 1
    day = min(date.day, Date.days_in_month(Date.new!(year, month, 1)))
    Date.new!(year, month, day)
  end

  @doc """
  Nominal THR hitungan: min(masa kerja,12)/12 × dasar upah ×
  pengali, pembulatan ke bawah rupiah penuh. Dasar kosong = 0
  (slip incomplete, bukan angka karangan).
  """
  def calculate_amount(_service_months, nil, _multiplier_bp), do: 0

  def calculate_amount(service_months, wage_base, multiplier_bp)
      when is_integer(service_months) and is_integer(wage_base) do
    months = min(max(service_months, 0), 12)
    div(months * wage_base * multiplier_bp, 12 * 10_000)
  end

  ## Generate slip THR (hanya draf)

  @doc """
  Generate (atau generate ulang) slip THR draf dari kelompok
  penerima run. Penerima aktif ≥1 bulan dibuatkan slip penerima
  (incomplete bila dasar upah belum ada), <1 bulan baris belum
  berhak. Generate ulang menghapus slip reguler lama beserta
  koreksinya; baris tambah manual pasca-PHK dipertahankan apa
  adanya dan pengecualian beralasan tetap berlaku.
  """
  def generate_payslips(%Run{status: "published"}, _user), do: {:error, :published}

  def generate_payslips(%Run{status: status}, _user)
      when status in ["menunggu_persetujuan", "disetujui"],
      do: {:error, :locked}

  def generate_payslips(%Run{} = run, user) do
    if authorized?(user, "payroll.manage") do
      do_generate_payslips(run, user)
    else
      {:error, :unauthorized}
    end
  end

  @doc "Jumlah koreksi slip THR draf yang hilang bila generate ulang."
  def draft_corrections_count(%Run{} = run) do
    Repo.aggregate(
      from(c in Correction,
        join: p in Payslip,
        on: p.id == c.thr_payslip_id,
        where: p.thr_run_id == ^run.id and p.manual_addition == false
      ),
      :count
    )
  end

  defp do_generate_payslips(run, user) do
    employees = recipient_employees(run)

    Repo.transaction(fn ->
      manual_ids =
        Repo.all(
          from p in Payslip,
            where: p.thr_run_id == ^run.id and p.manual_addition == true,
            select: p.employee_id
        )

      Repo.delete_all(
        from p in Payslip, where: p.thr_run_id == ^run.id and p.manual_addition == false
      )

      touch_maker!(run, user)

      results =
        employees
        |> Enum.reject(&(&1.id in manual_ids))
        |> Enum.map(fn employee ->
          attrs = payslip_attrs(run, employee)
          {:ok, payslip} = %Payslip{} |> Payslip.changeset(attrs) |> Repo.insert()
          payslip
        end)

      %{
        generated: Enum.count(results, &(&1.kind == "penerima")),
        not_eligible: Enum.count(results, &(&1.kind == "belum_berhak")),
        incomplete: Enum.count(results, & &1.incomplete),
        manual_kept: length(manual_ids)
      }
    end)
  end

  defp recipient_employees(%Run{recipient_mode: "daftar"} = run) do
    ids = run.recipient_employee_ids || []

    Employee
    |> where([e], e.id in ^ids)
    |> order_by([e], asc: e.name)
    |> Repo.all()
  end

  defp recipient_employees(%Run{}) do
    Repo.all(from e in Employee, where: e.active == true, order_by: [asc: e.name])
  end

  defp payslip_attrs(run, employee) do
    months = service_months(employee.hire_date, run.holiday_date)

    base = %{
      thr_run_id: run.id,
      employee_id: employee.id,
      employee_status: employee.status,
      hire_date: employee.hire_date,
      service_months: months
    }

    cond do
      not employee.active ->
        Map.merge(base, %{
          kind: "belum_berhak",
          warnings: [
            "karyawan nonaktif tidak masuk penerima otomatis; " <>
              "gunakan tambah manual pasca-PHK beralasan bila berhak (Pasal 7)"
          ]
        })

      is_nil(employee.hire_date) ->
        Map.merge(base, %{
          kind: "penerima",
          incomplete: true,
          warnings: ["tanggal masuk (hire_date) belum diisi: masa kerja belum bisa dihitung"]
        })

      months < 1 ->
        Map.merge(base, %{
          kind: "belum_berhak",
          warnings: ["masa kerja #{months} bulan (<1 bulan) pada tanggal hari raya"]
        })

      true ->
        wage = wage_base(run, employee, months)
        calculated = calculate_amount(months, wage.amount, run.multiplier_bp)

        Map.merge(base, %{
          kind: "penerima",
          wage_base_amount: wage.amount,
          wage_base_source: wage.source,
          basic_salary_snapshot: wage.basic,
          allowance_snapshot: wage.allowance,
          average_months: wage.average_months,
          average_months_without_slip: wage.months_without_slip,
          average_detail: wage.detail,
          calculated_amount: calculated,
          final_amount: calculated,
          incomplete: wage.incomplete?,
          warnings: wage.warnings
        })
    end
  end

  # Dasar upah sebulan per status (§4.3). Kosong = incomplete,
  # tidak pernah nol diam-diam.
  defp wage_base(_run, %Employee{status: status} = employee, _months)
       when status in ["tetap", "kontrak"] do
    config = Payroll.get_salary_config(employee.id)

    cond do
      is_nil(config) ->
        incomplete_wage(["konfigurasi gaji belum diisi: dasar upah THR belum ada"])

      is_nil(config.basic_salary) or is_nil(config.allowance) ->
        missing =
          []
          |> then(&if(is_nil(config.basic_salary), do: &1 ++ ["gaji pokok"], else: &1))
          |> then(&if(is_nil(config.allowance), do: &1 ++ ["tunjangan"], else: &1))

        incomplete_wage([
          "#{Enum.join(missing, " + ")} belum diisi di konfigurasi gaji " <>
            "(kosong bukan nol): dasar upah THR belum lengkap"
        ])
        |> Map.merge(%{basic: config.basic_salary, allowance: config.allowance})

      true ->
        %{
          amount: config.basic_salary + config.allowance,
          source: "pokok_tunjangan",
          basic: config.basic_salary,
          allowance: config.allowance,
          average_months: nil,
          months_without_slip: 0,
          detail: %{},
          incomplete?: false,
          warnings: []
        }
    end
  end

  defp wage_base(run, %Employee{status: "harian"} = employee, months) do
    window = if months >= 12, do: 12, else: months
    target_months = average_target_months(run.holiday_date, window)
    slips_by_month = published_slips_by_payday_month(employee.id, target_months)

    detail =
      Map.new(target_months, fn {year, month} ->
        key = month_key(year, month)

        case slips_by_month[{year, month}] do
          nil -> {key, nil}
          slip -> {key, slip.gross_amount}
        end
      end)

    present = Enum.reject(Map.values(detail), &is_nil/1)
    without_slip = window - length(present)

    if present == [] do
      incomplete_wage([
        "belum ada slip payroll terbit pada jendela rata-rata #{window} bulan: " <>
          "isi dasar rata-rata manual beralasan"
      ])
      |> Map.merge(%{
        average_months: window,
        months_without_slip: without_slip,
        detail: detail
      })
    else
      warnings =
        if without_slip > 0 do
          [
            "#{without_slip} dari #{window} bulan jendela rata-rata tanpa slip terbit " <>
              "dihitung 0 (ditandai di rincian rata-rata)"
          ]
        else
          []
        end

      %{
        amount: div(Enum.sum(present), window),
        source: "rata_rata_slip",
        basic: nil,
        allowance: nil,
        average_months: window,
        months_without_slip: without_slip,
        detail: detail,
        incomplete?: false,
        warnings: warnings
      }
    end
  end

  defp incomplete_wage(warnings) do
    %{
      amount: nil,
      source: "belum_ada",
      basic: nil,
      allowance: nil,
      average_months: nil,
      months_without_slip: 0,
      detail: %{},
      incomplete?: true,
      warnings: warnings
    }
  end

  @doc """
  Bulan-bulan payday (gajian tgl 25) jendela rata-rata Harian:
  `window` bulan terakhir dengan payday ≤ tanggal hari raya,
  urut lama → baru sebagai `{tahun, bulan}`.
  """
  def average_target_months(%Date{} = holiday_date, window)
      when is_integer(window) and window > 0 do
    last_payday =
      if holiday_date.day >= 25 do
        Date.new!(holiday_date.year, holiday_date.month, 25)
      else
        holiday_date
        |> add_months(-1)
        |> then(&Date.new!(&1.year, &1.month, 25))
      end

    Enum.map((window - 1)..0//-1, fn back ->
      month_date = add_months(last_payday, -back)
      {month_date.year, month_date.month}
    end)
  end

  defp month_key(year, month),
    do: "#{year}-#{String.pad_leading(Integer.to_string(month), 2, "0")}"

  defp published_slips_by_payday_month(employee_id, target_months) do
    keys = MapSet.new(target_months)

    Repo.all(
      from p in Payroll.Payslip,
        join: r in PayrollRun,
        on: r.id == p.payroll_run_id,
        where: p.employee_id == ^employee_id and r.status == "published",
        select: {r.payday_date, p}
    )
    |> Enum.filter(fn {payday, _slip} -> MapSet.member?(keys, {payday.year, payday.month}) end)
    |> Map.new(fn {payday, slip} -> {{payday.year, payday.month}, slip} end)
  end

  ## Pengecualian, koreksi, dasar manual, tambah manual (hanya draf)

  defp ensure_editable(%Run{status: "published"}, _user), do: {:error, :published}
  defp ensure_editable(%Run{status: status}, _user) when status != "draft", do: {:error, :locked}

  defp ensure_editable(%Run{}, user) do
    if authorized?(user, "payroll.manage"), do: :ok, else: {:error, :unauthorized}
  end

  @doc "Kecualikan penerima beralasan (terlihat pemeriksa) pada run draf."
  def add_exclusion(%Run{} = run, employee_id, reason, user) do
    with :ok <- ensure_editable(run, user) do
      Repo.transaction(fn ->
        case %Exclusion{}
             |> Exclusion.changeset(%{
               thr_run_id: run.id,
               employee_id: parse_integer(employee_id),
               reason: reason,
               created_by_id: user && user.id
             })
             |> Repo.insert() do
          {:ok, exclusion} ->
            touch_maker!(run, user)
            Repo.preload(exclusion, [:employee, :created_by])

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)
    end
  end

  def remove_exclusion(%Exclusion{} = exclusion, user) do
    run = Repo.get!(Run, exclusion.thr_run_id)

    with :ok <- ensure_editable(run, user) do
      Repo.transaction(fn ->
        {:ok, deleted} = Repo.delete(exclusion)
        touch_maker!(run, user)
        deleted
      end)
    end
  end

  @doc """
  Koreksi nominal final slip THR draf beralasan wajib + audit;
  nilai hitungan sistem tetap tersimpan di samping final.
  """
  def correct_amount(%Payslip{} = payslip, amount, reason, user) do
    run = Repo.get!(Run, payslip.thr_run_id)
    amount = parse_integer(amount)

    cond do
      blank?(reason) or String.length(String.trim(reason || "")) < 3 ->
        {:error, :reason_required}

      is_nil(amount) or amount < 0 ->
        {:error, :invalid_amount}

      payslip.kind != "penerima" ->
        {:error, :not_recipient}

      true ->
        with :ok <- ensure_editable(run, user) do
          Repo.transaction(fn ->
            {:ok, saved} =
              payslip
              |> Payslip.changeset(%{
                final_amount: amount,
                amount_corrected: true,
                correction_reason: String.trim(reason)
              })
              |> Repo.update()

            insert_correction!(
              saved,
              "nominal_final",
              payslip.final_amount,
              amount,
              String.trim(reason),
              user
            )

            touch_maker!(run, user)
            saved
          end)
        end
    end
  end

  @doc """
  Isi dasar upah sebulan manual beralasan (Harian tanpa slip
  terbit / konfigurasi gaji belum ada): slip tidak lagi
  incomplete, hitungan dihitung ulang dari dasar manual, final
  mengikuti hitungan kecuali sudah dikoreksi manual. Audit
  tercatat.
  """
  def set_manual_base(%Payslip{} = payslip, amount, reason, user) do
    run = Repo.get!(Run, payslip.thr_run_id)
    amount = parse_integer(amount)

    cond do
      blank?(reason) or String.length(String.trim(reason || "")) < 3 ->
        {:error, :reason_required}

      is_nil(amount) or amount < 0 ->
        {:error, :invalid_amount}

      payslip.kind != "penerima" ->
        {:error, :not_recipient}

      true ->
        with :ok <- ensure_editable(run, user) do
          calculated = calculate_amount(payslip.service_months, amount, run.multiplier_bp)

          warnings =
            Enum.reject(payslip.warnings, fn warning ->
              String.contains?(warning, "belum ada slip payroll terbit") or
                String.contains?(warning, "dasar upah THR belum") or
                String.contains?(warning, "hire_date")
            end)

          Repo.transaction(fn ->
            {:ok, saved} =
              payslip
              |> Payslip.changeset(%{
                wage_base_amount: amount,
                wage_base_source: "manual",
                manual_base_amount: amount,
                manual_base_reason: String.trim(reason),
                calculated_amount: calculated,
                final_amount:
                  if(payslip.amount_corrected, do: payslip.final_amount, else: calculated),
                incomplete: false,
                warnings: warnings
              })
              |> Repo.update()

            insert_correction!(
              saved,
              "dasar_manual",
              payslip.manual_base_amount || payslip.wage_base_amount,
              amount,
              String.trim(reason),
              user
            )

            touch_maker!(run, user)
            saved
          end)
        end
    end
  end

  defp insert_correction!(payslip, field, old_value, new_value, reason, user) do
    {:ok, _} =
      %Correction{}
      |> Correction.changeset(%{
        thr_payslip_id: payslip.id,
        field: field,
        old_value: old_value,
        new_value: new_value,
        reason: reason,
        actor_id: user && user.id
      })
      |> Repo.insert()

    :ok
  end

  @doc """
  Tambah manual karyawan nonaktif yang hubungan kerjanya berakhir
  terhitung sejak 30 hari sebelum hari raya (Permenaker Pasal 7,
  §4.5) dengan alasan + tanggal akhir kerja + penanda dasar.
  Masa kerja dihitung sampai tanggal akhir kerja; tetap ≥1 bulan.
  Menggantikan baris belum berhak karyawan itu bila sudah ada.
  """
  def add_manual_recipient(%Run{} = run, attrs, user) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    employee_id = parse_integer(attrs["employee_id"])
    end_date = parse_date(attrs["employment_end_date"])
    reason = attrs["reason"]
    employee = employee_id && Repo.get(Employee, employee_id)

    cond do
      blank?(reason) or String.length(String.trim(reason || "")) < 3 ->
        {:error, :reason_required}

      is_nil(employee) ->
        {:error, :employee_not_found}

      employee.active ->
        {:error, :employee_still_active}

      is_nil(end_date) ->
        {:error, :end_date_required}

      Date.compare(end_date, Date.add(run.holiday_date, -30)) == :lt ->
        {:error, :ended_before_window}

      service_months(employee.hire_date, end_date) < 1 ->
        {:error, :not_eligible_yet}

      true ->
        with :ok <- ensure_editable(run, user) do
          months = service_months(employee.hire_date, end_date)
          wage = wage_base(run, employee, months)
          calculated = calculate_amount(months, wage.amount, run.multiplier_bp)

          basis_note =
            case attrs["basis_note"] do
              value when is_binary(value) and value != "" -> String.trim(value)
              _ -> default_basis_note(employee, end_date)
            end

          slip_attrs = %{
            thr_run_id: run.id,
            employee_id: employee.id,
            kind: "penerima",
            employee_status: employee.status,
            hire_date: employee.hire_date,
            service_months: months,
            wage_base_amount: wage.amount,
            wage_base_source: wage.source,
            basic_salary_snapshot: wage.basic,
            allowance_snapshot: wage.allowance,
            average_months: wage.average_months,
            average_months_without_slip: wage.months_without_slip,
            average_detail: wage.detail,
            calculated_amount: calculated,
            final_amount: calculated,
            incomplete: wage.incomplete?,
            warnings: wage.warnings,
            manual_addition: true,
            employment_end_date: end_date,
            addition_reason: String.trim(reason),
            basis_note: basis_note
          }

          Repo.transaction(fn ->
            existing =
              Repo.get_by(Payslip, thr_run_id: run.id, employee_id: employee.id)

            result =
              cond do
                is_nil(existing) ->
                  %Payslip{} |> Payslip.changeset(slip_attrs) |> Repo.insert()

                existing.manual_addition ->
                  Repo.rollback(:already_added)

                true ->
                  existing |> Payslip.changeset(slip_attrs) |> Repo.update()
              end

            case result do
              {:ok, saved} ->
                touch_maker!(run, user)
                Repo.preload(saved, [:employee])

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          end)
        end
    end
  end

  defp default_basis_note(employee, end_date) do
    offboarding =
      Repo.one(
        from o in Hris.Offboarding.EmployeeOffboarding,
          where: o.employee_id == ^employee.id and o.status != "dibatalkan",
          order_by: [desc: o.effective_on, desc: o.id],
          limit: 1
      )

    exit_label =
      if offboarding do
        Hris.Offboarding.EmployeeOffboarding.exit_type_label(offboarding.exit_type)
      else
        "hubungan kerja berakhir"
      end

    "Tambah manual: #{exit_label} efektif #{Date.to_iso8601(end_date)} " <>
      "(sejak 30 hari sebelum hari raya, Permenaker 6/2016 Pasal 7) — " <>
      "konfirmasi HR/ahli untuk kasus resign/PKWT"
  end

  @doc "Hapus baris tambah manual pada run draf (kembali tidak penerima)."
  def remove_manual_recipient(%Payslip{manual_addition: true} = payslip, user) do
    run = Repo.get!(Run, payslip.thr_run_id)

    with :ok <- ensure_editable(run, user) do
      Repo.transaction(fn ->
        {:ok, deleted} = Repo.delete(payslip)
        touch_maker!(run, user)
        deleted
      end)
    end
  end

  def remove_manual_recipient(%Payslip{}, _user), do: {:error, :not_manual}

  ## Total, perbandingan, peringatan pemeriksa

  @doc "Maker run THR: pembuat atau penyunting angka terakhir."
  def maker_ids(%Run{} = run) do
    [run.created_by_id, run.last_edited_by_id] |> Enum.reject(&is_nil/1) |> Enum.uniq()
  end

  def maker?(%Run{} = run, %{id: user_id}), do: user_id in maker_ids(run)
  def maker?(_run, _user), do: false

  @doc """
  Snapshot total run THR untuk pemeriksa/persetujuan (kunci
  string, jsonb). Pengecualian dan belum berhak tidak masuk total
  nominal penerima.
  """
  def run_totals(%Run{} = run) do
    excluded_ids = excluded_employee_ids(run)
    payslips = Repo.all(from p in Payslip, where: p.thr_run_id == ^run.id)

    recipients =
      Enum.filter(payslips, &(&1.kind == "penerima" and &1.employee_id not in excluded_ids))

    %{
      "recipient_count" => length(recipients),
      "not_eligible_count" => Enum.count(payslips, &(&1.kind == "belum_berhak")),
      "excluded_count" => length(excluded_ids),
      "manual_addition_count" => Enum.count(recipients, & &1.manual_addition),
      "incomplete_count" => Enum.count(recipients, & &1.incomplete),
      "corrected_count" => Enum.count(recipients, & &1.amount_corrected),
      "calculated_total" => Enum.sum(Enum.map(recipients, & &1.calculated_amount)),
      "final_total" => Enum.sum(Enum.map(recipients, & &1.final_amount))
    }
  end

  @doc "Run THR terbit sebelumnya untuk perbandingan pemeriksa."
  def previous_published_run(%Run{} = run) do
    Repo.one(
      from r in Run,
        where:
          r.status == "published" and r.id != ^run.id and
            (r.holiday_date < ^run.holiday_date or
               (r.holiday_date == ^run.holiday_date and r.id < ^run.id)),
        order_by: [desc: r.holiday_date, desc: r.id],
        limit: 1
    )
  end

  @doc "Perbandingan total run ini vs run THR terbit sebelumnya."
  def run_comparison(%Run{} = run) do
    current = run_totals(run)
    previous_run = previous_published_run(run)
    previous = previous_run && run_totals(previous_run)

    diffs =
      if previous do
        Map.new(current, fn {key, value} ->
          old = previous[key] || 0
          diff = value - old

          percent =
            cond do
              old == 0 and diff == 0 -> 0.0
              old == 0 -> nil
              true -> Float.round(diff / abs(old) * 100, 1)
            end

          {key, %{diff: diff, percent: percent}}
        end)
      else
        %{}
      end

    %{
      current: current,
      previous_run: previous_run,
      previous: previous,
      diffs: diffs,
      employee_changes: employee_amount_changes(run, previous_run)
    }
  end

  defp employee_amount_changes(_run, nil), do: []

  defp employee_amount_changes(run, previous_run) do
    excluded_ids = excluded_employee_ids(run)

    current =
      Repo.all(
        from p in Payslip,
          where: p.thr_run_id == ^run.id and p.kind == "penerima",
          preload: [:employee]
      )
      |> Enum.reject(&(&1.employee_id in excluded_ids))

    previous_by_employee =
      Repo.all(
        from p in Payslip,
          where: p.thr_run_id == ^previous_run.id and p.kind == "penerima"
      )
      |> Map.new(&{&1.employee_id, &1.final_amount})

    current
    |> Enum.map(fn payslip ->
      old = Map.get(previous_by_employee, payslip.employee_id)

      %{
        employee: payslip.employee,
        old_amount: old,
        new_amount: payslip.final_amount,
        diff: old && payslip.final_amount - old
      }
    end)
    |> Enum.reject(&(&1.diff in [nil, 0]))
    |> Enum.sort_by(&abs(&1.diff), :desc)
  end

  @doc """
  Peringatan karyawan sama masuk dua run THR terbit dalam satu
  tahun kalender (§4.1): penerima run ini yang sudah menerima
  THR terbit lain tahun yang sama. Peringatan, bukan blokir.
  """
  def duplicate_year_warnings(%Run{} = run) do
    excluded_ids = excluded_employee_ids(run)

    recipient_ids =
      Repo.all(
        from p in Payslip,
          where: p.thr_run_id == ^run.id and p.kind == "penerima",
          select: p.employee_id
      )
      |> Enum.reject(&(&1 in excluded_ids))

    if recipient_ids == [] do
      []
    else
      Repo.all(
        from p in Payslip,
          join: r in Run,
          on: r.id == p.thr_run_id,
          join: e in assoc(p, :employee),
          where:
            p.employee_id in ^recipient_ids and p.kind == "penerima" and
              r.status == "published" and r.id != ^run.id and r.year == ^run.year,
          order_by: [asc: e.name],
          select: {e, r}
      )
      |> Enum.reject(fn {employee, other_run} ->
        employee.id in excluded_employee_ids(other_run)
      end)
      |> Enum.map(fn {employee, other_run} ->
        %{
          employee: employee,
          other_run: other_run,
          message:
            "#{employee.name} sudah menerima THR terbit #{other_run.holiday_name} " <>
              "#{other_run.year} tahun ini — THR umumnya 1 kali setahun sesuai " <>
              "hari raya masing-masing pekerja (peringatan, tidak memblokir)"
        }
      end)
    end
  end

  @doc """
  Penerima THR tanpa profil pajak tahun tanggal bayar (§4.4):
  slip THR tetap bisa terbit, payroll bulan pembayaran incomplete
  sampai profil dilengkapi. Panel kelengkapan pajak menandai ini.
  """
  def recipients_without_tax_profile(%Run{} = run) do
    excluded_ids = excluded_employee_ids(run)
    tax_year = run.payment_date.year

    profile_employee_ids =
      Repo.all(
        from t in Hris.Payroll.TaxProfile,
          where: t.tax_year == ^tax_year,
          select: t.employee_id
      )

    Repo.all(
      from p in Payslip,
        join: e in assoc(p, :employee),
        where: p.thr_run_id == ^run.id and p.kind == "penerima",
        order_by: [asc: e.name],
        preload: [employee: e]
    )
    |> Enum.reject(&(&1.employee_id in excluded_ids))
    |> Enum.reject(&(&1.employee_id in profile_employee_ids))
    |> Enum.map(& &1.employee)
  end

  @doc """
  Peringatan urutan pajak (§4.4): payroll bulanan bulan tanggal
  bayar sudah terbit/terkunci sebelum THR ini terbit, sehingga
  THR masuk bruto bulan berikutnya penanda koreksi masa pajak.
  Kosong bila payroll bulan itu masih draf/belum ada.
  """
  def tax_order_warnings(%Run{} = run) do
    payroll_run =
      Repo.one(
        from r in PayrollRun,
          where:
            fragment("EXTRACT(YEAR FROM ?)::int", r.payday_date) == ^run.payment_date.year and
              fragment("EXTRACT(MONTH FROM ?)::int", r.payday_date) == ^run.payment_date.month,
          limit: 1
      )

    cond do
      run.status == "published" and thr_tax_included?(run) ->
        []

      is_nil(payroll_run) ->
        []

      payroll_run.status == "draft" ->
        []

      payroll_run.status == "published" ->
        [
          "payroll bulan pembayaran THR (gajian #{Date.to_iso8601(payroll_run.payday_date)}) " <>
            "sudah terbit lebih dulu: THR masuk bruto bulan berikutnya dengan penanda " <>
            "koreksi masa pajak, slip terbit tidak diubah — konfirmasi konsultan pajak"
        ]

      true ->
        [
          "payroll bulan pembayaran THR (gajian #{Date.to_iso8601(payroll_run.payday_date)}) " <>
            "sudah terkunci (#{PayrollRun.status_label(payroll_run.status)}): THR masuk " <>
            "bruto bulan berikutnya dengan penanda koreksi masa pajak — konfirmasi konsultan pajak"
        ]
    end
  end

  defp thr_tax_included?(%Run{} = run) do
    Repo.exists?(
      from a in Payroll.Adjustment,
        join: p in Payslip,
        on: p.id == a.thr_payslip_id,
        where: p.thr_run_id == ^run.id
    )
  end

  ## Maker-checker (persis Sprint 22)

  defp insert_approval!(run, event, user, reason, totals) do
    {:ok, approval} =
      %RunApproval{}
      |> RunApproval.changeset(%{
        thr_run_id: run.id,
        event: event,
        actor_id: user && user.id,
        reason: reason,
        totals: totals
      })
      |> Repo.insert()

    approval
  end

  defp touch_maker!(run, user) do
    {:ok, _} =
      run
      |> Run.changeset(%{
        last_edited_by_id: user && user.id,
        last_edited_at: DateTime.utc_now(:second)
      })
      |> Repo.update()

    :ok
  end

  @doc """
  Ajukan run THR draf untuk persetujuan (gate `payroll.manage`).
  Syarat: ada penerima, tidak ada penerima incomplete yang belum
  dikecualikan beralasan. Sesudah diajukan run terkunci edit.
  """
  def submit_run(%Run{} = run, user) do
    totals = run_totals(run)

    cond do
      not authorized?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status == "published" ->
        {:error, :published}

      run.status != "draft" ->
        {:error, :locked}

      totals["recipient_count"] == 0 ->
        {:error, :no_recipients}

      totals["incomplete_count"] > 0 ->
        {:error, :incomplete_payslips}

      true ->
        Notifications.transact(fn ->
          with {:ok, submitted} <-
                 run
                 |> Run.changeset(%{
                   status: "menunggu_persetujuan",
                   submitted_by_id: user && user.id,
                   submitted_at: DateTime.utc_now(:second),
                   approved_by_id: nil,
                   approved_at: nil,
                   approval_totals: nil
                 })
                 |> Repo.update() do
            insert_approval!(submitted, "diajukan", user, nil, run_totals(submitted))
            _ = Events.thr_run_submitted(submitted, user && user.id)
            {:ok, submitted}
          end
        end)
    end
  end

  @doc "Tarik pengajuan THR kembali ke draf (alasan opsional, tercatat)."
  def withdraw_run(%Run{} = run, user, reason \\ nil) do
    cond do
      not authorized?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status != "menunggu_persetujuan" ->
        {:error, :not_submitted}

      true ->
        Repo.transaction(fn ->
          {:ok, withdrawn} =
            run
            |> Run.changeset(%{status: "draft", submitted_by_id: nil, submitted_at: nil})
            |> Repo.update()

          insert_approval!(withdrawn, "ditarik", user, reason, run_totals(withdrawn))
          withdrawn
        end)
    end
  end

  @doc """
  Setujui run THR menunggu persetujuan (gate `payroll.approve`).
  Maker tidak bisa menyetujui sendiri — termasuk System Admin.
  Snapshot total tersimpan.
  """
  def approve_run(%Run{} = run, user) do
    cond do
      not authorized?(user, "payroll.approve") ->
        {:error, :unauthorized}

      run.status != "menunggu_persetujuan" ->
        {:error, :not_submitted}

      maker?(run, user) ->
        {:error, :maker_cannot_approve}

      true ->
        totals = run_totals(run)

        Notifications.transact(fn ->
          with {:ok, approved} <-
                 run
                 |> Run.changeset(%{
                   status: "disetujui",
                   approved_by_id: user && user.id,
                   approved_at: DateTime.utc_now(:second),
                   approval_totals: totals
                 })
                 |> Repo.update() do
            insert_approval!(approved, "disetujui", user, nil, totals)
            _ = Events.thr_run_approved(approved, user && user.id)
            {:ok, approved}
          end
        end)
    end
  end

  @doc "Tolak run THR beralasan wajib: kembali draf, riwayat tetap terbaca."
  def reject_run(%Run{} = run, user, reason) do
    cond do
      not authorized?(user, "payroll.approve") ->
        {:error, :unauthorized}

      run.status != "menunggu_persetujuan" ->
        {:error, :not_submitted}

      maker?(run, user) ->
        {:error, :maker_cannot_approve}

      blank?(reason) ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          with {:ok, rejected} <-
                 run
                 |> Run.changeset(%{
                   status: "draft",
                   submitted_by_id: nil,
                   submitted_at: nil,
                   approved_by_id: nil,
                   approved_at: nil,
                   approval_totals: nil
                 })
                 |> Repo.update() do
            insert_approval!(
              rejected,
              "ditolak",
              user,
              String.trim(reason),
              run_totals(rejected)
            )

            _ = Events.thr_run_rejected(rejected, user && user.id, String.trim(reason))
            {:ok, rejected}
          end
        end)
    end
  end

  @doc """
  Terbitkan run THR (hanya dari `disetujui`, gate
  `payroll.publish`, penyetuju tidak menerbitkan). Snapshot total
  persetujuan harus sama dengan total kini. Slip THR terlihat
  karyawan + notifikasi kategori `thr` tanpa nominal satu
  transaksi. Tanpa profil pajak slip tetap terbit (§4.4).
  """
  def publish_run(%Run{status: "published"}, _user), do: {:error, :published}

  def publish_run(%Run{} = run, user) do
    totals = run_totals(run)
    excluded_ids = excluded_employee_ids(run)

    recipients =
      Repo.all(
        from p in Payslip,
          where: p.thr_run_id == ^run.id and p.kind == "penerima",
          preload: [:employee]
      )
      |> Enum.reject(&(&1.employee_id in excluded_ids))

    cond do
      not authorized?(user, "payroll.publish") ->
        {:error, :unauthorized}

      run.status != "disetujui" ->
        {:error, :not_approved}

      user && run.approved_by_id == user.id ->
        {:error, :approver_cannot_publish}

      recipients == [] ->
        {:error, :no_recipients}

      Enum.any?(recipients, & &1.incomplete) ->
        {:error, :incomplete_payslips}

      run.approval_totals && run.approval_totals != totals ->
        {:error, :totals_changed}

      true ->
        Notifications.transact(fn ->
          with {:ok, published} <-
                 run
                 |> Run.changeset(%{
                   status: "published",
                   published_at: DateTime.utc_now(:second),
                   published_by_id: user && user.id
                 })
                 |> Repo.update() do
            insert_approval!(published, "diterbitkan", user, nil, run_totals(published))
            notified = Events.thr_payslips_published(published, recipients)

            Logger.info(
              "Slip THR terbit run #{published.id}: notifikasi dibuat " <>
                "#{notified.created}, dilewati tanpa akun aktif " <>
                "#{notified.skipped_without_account}"
            )

            {:ok, published}
          end
        end)
    end
  end

  ## Status bayar manual per run (§4.5)

  @doc """
  Tandai run THR terbit terbayar manual (gate `payroll.manage`):
  tanggal aktual + catatan. Slip THR tidak berubah oleh status
  bayar. Tercatat di riwayat run.
  """
  def mark_paid(%Run{} = run, attrs, user) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    paid_on = parse_date(attrs["paid_on"]) || Attendance.jakarta_today()

    cond do
      not authorized?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status != "published" ->
        {:error, :not_published}

      run.payment_status == "terbayar" ->
        {:error, :already_paid}

      true ->
        Repo.transaction(fn ->
          {:ok, saved} =
            run
            |> Run.changeset(%{
              payment_status: "terbayar",
              paid_on: paid_on,
              paid_by_id: user && user.id,
              payment_note: blank_to_nil(attrs["payment_note"])
            })
            |> Repo.update()

          insert_approval!(
            saved,
            "dibayar",
            user,
            blank_to_nil(attrs["payment_note"]),
            run_totals(saved)
          )

          saved
        end)
    end
  end

  @doc "Batalkan tanda terbayar beralasan wajib + riwayat."
  def cancel_paid(%Run{} = run, reason, user) do
    cond do
      not authorized?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.payment_status != "terbayar" ->
        {:error, :not_paid}

      blank?(reason) ->
        {:error, :reason_required}

      true ->
        Repo.transaction(fn ->
          {:ok, saved} =
            run
            |> Run.changeset(%{
              payment_status: "belum_dibayar",
              paid_on: nil,
              paid_by_id: nil,
              payment_note: nil
            })
            |> Repo.update()

          insert_approval!(saved, "batal_bayar", user, String.trim(reason), run_totals(saved))
          saved
        end)
    end
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  ## Slip THR karyawan (Slip Saya)

  @doc """
  Slip THR terbit milik karyawan (penerima, tidak dikecualikan),
  terbaru dulu. Draf/belum berhak/dikecualikan tidak pernah tampil.
  """
  def list_published_payslips_for_employee(employee_id) do
    excluded_run_ids =
      Repo.all(from x in Exclusion, where: x.employee_id == ^employee_id, select: x.thr_run_id)

    Repo.all(
      from p in Payslip,
        join: r in Run,
        on: r.id == p.thr_run_id,
        where:
          p.employee_id == ^employee_id and p.kind == "penerima" and
            r.status == "published" and r.id not in ^excluded_run_ids,
        order_by: [desc: r.payment_date, desc: r.id],
        preload: [thr_run: r]
    )
  end

  @doc """
  Catatan pajak slip THR karyawan (§4.4): bulan pembayaran dari
  tanggal bayar, tanpa angka pajak THR karangan.
  """
  def tax_note(%Run{} = run) do
    month = month_name(run.payment_date.month)

    "PPh 21 dipotong bersama gaji bulan #{month} #{run.payment_date.year} " <>
      "(THR digabung ke bruto masa pajak bulan pembayaran, tarif TER). " <>
      "Slip THR ini menampilkan nominal bruto THR tanpa potongan pajak terpisah."
  end

  defp month_name(month) do
    Enum.at(
      ~w(Januari Februari Maret April Mei Juni Juli Agustus September Oktober November Desember),
      month - 1
    )
  end

  ## Pengingat + panel dashboard

  @doc """
  Pengingat terjadwal H-30/H-14/H-7 hari raya (§4.1/§6): run
  belum terbit yang hari rayanya tepat sejauh itu dari `today`,
  dan belum ada run terbit untuk hari raya + tahun yang sama.
  Ke `payroll.manage` + `payroll.approve`, dedupe per run+jarak.
  Tanggal hari raya diisi HR di run — tanpa run tidak ada
  pengingat karangan.
  """
  def send_reminders(today \\ Attendance.jakarta_today()) do
    runs =
      Repo.all(
        from r in Run,
          where: r.status != "published" and r.holiday_date >= ^today,
          order_by: [asc: r.holiday_date, asc: r.id]
      )

    results =
      Enum.flat_map(runs, fn run ->
        offset = Date.diff(run.holiday_date, today)

        if offset in @reminder_offsets and not published_for_holiday?(run) do
          [Events.thr_reminder(run, offset)]
        else
          []
        end
      end)

    Notifications.merge_results(results)
  end

  defp published_for_holiday?(%Run{} = run) do
    Repo.exists?(
      from r in Run,
        where:
          r.status == "published" and r.year == ^run.year and
            r.holiday_key == ^run.holiday_key and
            (r.holiday_key != "lainnya" or r.holiday_name == ^run.holiday_name)
    )
  end

  @doc """
  Data panel dashboard THR (§9): run mendekati hari raya (≤30
  hari) belum terbit + menunggu persetujuan + terbit belum
  ditandai terbayar. Gate permission di pemanggil.
  """
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    upcoming =
      Repo.all(
        from r in Run,
          where:
            r.status != "published" and r.holiday_date >= ^today and
              r.holiday_date <= ^Date.add(today, 30),
          order_by: [asc: r.holiday_date, asc: r.id]
      )
      |> Enum.map(fn run ->
        %{run: run, days_left: Date.diff(run.holiday_date, today)}
      end)

    %{
      upcoming: upcoming,
      pending_approval_runs:
        Repo.all(
          from r in Run,
            where: r.status == "menunggu_persetujuan",
            order_by: [asc: r.holiday_date]
        ),
      unpaid_published_runs:
        Repo.all(
          from r in Run,
            where: r.status == "published" and r.payment_status == "belum_dibayar",
            order_by: [asc: r.payment_date]
        )
    }
  end
end
