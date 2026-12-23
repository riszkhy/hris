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
  konfigurasi.

  Sprint 19 FR-17: PPh 21 otomatis (`Hris.Payroll.Tax`, TER
  PP 58/2023). Profil pajak per tahun (`TaxProfile`) kosong =
  slip incomplete + publish terblokir (pajak tidak ditebak, bukan
  default TK/0). Bruto pajak = bruto slip + iuran perusahaan
  JKK/JKM/Kesehatan; masa pajak = bulan tanggal gajian (25).
  Pegawai tetap Jan–Nov TER bulanan, Desember/bulan berhenti yang
  ditandai HR rekonsiliasi Pasal 17 (negatif = pengembalian);
  tidak tetap dibayar bulanan TER sepanjang tahun termasuk
  Desember; tidak tetap harian mesinnya ada, pembayaran harian di
  luar run bulanan belum didukung (slip incomplete). Koreksi
  PPh 21 = override beralasan wajib; koreksi komponen menghitung
  ulang pajak kecuali override dipertahankan + peringatan.
  Tarif x120% tanpa NPWP di belakang flag konfigurasi mati
  default (§5.5). Slip lama `manual_lama` tidak diubah.
  """
  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Payroll.{Correction, Payslip, Run, SalaryConfig, Tax, TaxProfile, TaxProfileHistory}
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
      overtime_holiday_multiplier: Keyword.get(overtime, :holiday_multiplier),
      # Sprint 19 §5.5: mati default sampai konfirmasi konsultan.
      pph21_no_npwp_surcharge_enabled:
        Keyword.get(payroll, :pph21_no_npwp_surcharge_enabled, false)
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

  ## Profil pajak karyawan (Sprint 19 FR-17 §4)

  @doc "True bila user boleh melihat/mengubah data pajak karyawan."
  def can_tax?(user), do: Hris.Authorization.can?(user, "payroll.tax")

  @doc "Profil pajak karyawan pada tahun pajak (nil = belum diisi HR)."
  def get_tax_profile(employee_id, tax_year) do
    Repo.get_by(TaxProfile, employee_id: employee_id, tax_year: tax_year)
  end

  @doc "Profil pajak karyawan semua tahun, terbaru dulu, + riwayat."
  def list_tax_profiles(employee_id) do
    Repo.all(
      from t in TaxProfile,
        where: t.employee_id == ^employee_id,
        order_by: [desc: t.tax_year],
        preload: [:npwp_checked_by, history: :actor]
    )
  end

  def change_tax_profile(%TaxProfile{} = profile, attrs \\ %{}),
    do: TaxProfile.changeset(profile, attrs)

  @doc """
  Simpan (buat/perbarui) profil pajak oleh pemegang `payroll.tax`
  (user nil = internal/test, pola RBAC lama). Aturan:

  - klasifikasi kosong diisi usulan dari status HR, HR tetap yang
    menyetujui lewat form (tercatat riwayat);
  - saldo awal bukan nol wajib alasan + sumber (§4.4);
  - sesudah slip pertama tahun itu terbit, perubahan profil wajib
    alasan koreksi dan hanya memengaruhi slip draf berikutnya
    (slip terbit tidak berubah, §4.1);
  - setiap simpan tercatat di riwayat.
  """
  def upsert_tax_profile(%Employee{} = employee, attrs, user, reason \\ nil) do
    cond do
      user && not can_tax?(user) ->
        {:error, :unauthorized}

      true ->
        attrs = normalize_tax_attrs(employee, attrs)
        tax_year = attrs["tax_year"] || attrs[:tax_year]
        existing = tax_year && get_tax_profile(employee.id, parse_year(tax_year))
        profile = existing || %TaxProfile{employee_id: employee.id}
        changeset = TaxProfile.changeset(profile, attrs)

        cond do
          not changeset.valid? ->
            {:error, changeset}

          opening_without_reason?(changeset, reason) ->
            {:error, :opening_reason_required}

          existing && published_slip_in_year?(employee.id, profile.tax_year) &&
            profile_changed?(changeset) && blank?(reason) ->
            {:error, :correction_reason_required}

          true ->
            Repo.transaction(fn ->
              changeset =
                if Ecto.Changeset.get_field(changeset, :npwp_status) != "belum_dicek" do
                  changeset
                  |> Ecto.Changeset.put_change(
                    :npwp_checked_on,
                    Ecto.Changeset.get_field(changeset, :npwp_checked_on) ||
                      Hris.Attendance.jakarta_today()
                  )
                  |> Ecto.Changeset.put_change(:npwp_checked_by_id, user && user.id)
                else
                  changeset
                end

              {:ok, saved} = Repo.insert_or_update(changeset)

              {:ok, _} =
                %TaxProfileHistory{}
                |> TaxProfileHistory.changeset(%{
                  tax_profile_id: saved.id,
                  actor_id: user && user.id,
                  action: if(existing, do: "diperbarui", else: "dibuat"),
                  detail:
                    "PTKP #{Tax.ptkp_label(saved.ptkp_status)}, " <>
                      "#{Tax.tax_class_label(saved.tax_class)}, " <>
                      "NPWP: #{Tax.npwp_status_label(saved.npwp_status)}" <>
                      if(TaxProfile.opening_recorded?(saved),
                        do:
                          ", saldo awal tercatat (#{saved.opening_source || "sumber tidak diisi"})",
                        else: ""
                      ),
                  reason: reason
                })
                |> Repo.insert()

              saved
            end)
        end
    end
  end

  defp normalize_tax_attrs(employee, attrs) do
    attrs =
      Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    attrs
    |> Map.put_new("tax_class", Tax.suggested_tax_class(employee.status))
    |> then(fn attrs ->
      if blank?(attrs["tax_class"]),
        do: Map.put(attrs, "tax_class", Tax.suggested_tax_class(employee.status)),
        else: attrs
    end)
  end

  defp parse_year(year) when is_integer(year), do: year

  defp parse_year(year) when is_binary(year) do
    case Integer.parse(year) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_year(_year), do: nil

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false

  defp opening_without_reason?(changeset, reason) do
    opening_fields = [
      :opening_gross,
      :opening_pph21,
      :opening_employee_contributions,
      :opening_months,
      :opening_zakat
    ]

    opening_set? =
      Enum.any?(opening_fields, fn field ->
        (Ecto.Changeset.get_field(changeset, field) || 0) > 0
      end)

    opening_set? && blank?(reason)
  end

  defp profile_changed?(changeset), do: changeset.changes != %{}

  defp published_slip_in_year?(employee_id, tax_year) do
    Repo.exists?(
      from p in Payslip,
        join: r in Run,
        on: r.id == p.payroll_run_id,
        where:
          p.employee_id == ^employee_id and r.status == "published" and
            fragment("EXTRACT(YEAR FROM ?)::int", r.payday_date) == ^tax_year
    )
  end

  @doc """
  Panel kelengkapan data pajak tahun berjalan (§6): karyawan aktif
  tanpa profil PTKP, NPWP belum dicek, dan tanpa NPWP/NIK valid.
  """
  def tax_completeness(tax_year) do
    employees =
      Employee
      |> where([e], e.active == true)
      |> order_by([e], asc: e.name)
      |> Repo.all()

    profiles =
      Repo.all(from t in TaxProfile, where: t.tax_year == ^tax_year)
      |> Map.new(&{&1.employee_id, &1})

    %{
      tax_year: tax_year,
      missing_profile: Enum.reject(employees, &Map.has_key?(profiles, &1.id)),
      npwp_unchecked:
        Enum.filter(employees, fn employee ->
          match?(%TaxProfile{npwp_status: "belum_dicek"}, profiles[employee.id])
        end),
      npwp_missing:
        Enum.filter(employees, fn employee ->
          match?(%TaxProfile{npwp_status: "tidak_ada"}, profiles[employee.id])
        end)
    }
  end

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

  Sprint 19 §5.7: koreksi `pph21_amount` adalah override dan
  **wajib alasan**; hasil mesin tersimpan di `pph21_calculated`.
  Koreksi komponen upah menghitung ulang PPh 21 mesin karena bruto
  pajak berubah — kecuali slip sudah di-override, override
  dipertahankan + peringatan periksa kembali. PPh 21 negatif hanya
  pada rekonsiliasi masa terakhir (pengembalian).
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

        pph_change = Enum.find(changes, fn {field, _old, _new} -> field == :pph21_amount end)

        cond do
          Enum.any?(changes, fn {field, _old, new} ->
            new < 0 and not (field == :pph21_amount and payslip.pph21_method == "rekonsiliasi")
          end) ->
            {:error, :negative_amount}

          pph_change && blank?(reason) ->
            {:error, :pph21_reason_required}

          changes == [] ->
            {:ok, payslip}

          true ->
            Repo.transaction(fn ->
              updated_attrs = correction_attrs(run, payslip, changes, pph_change)
              {:ok, updated} = payslip |> Payslip.changeset(updated_attrs) |> Repo.update()

              for {field, old, new} <- changes do
                insert_correction!(payslip.id, field, old, new, reason, user)
              end

              # Hitung ulang mesin akibat koreksi komponen juga
              # teraudit, terpisah dari override manual.
              if is_nil(pph_change) and updated.pph21_calculated != payslip.pph21_calculated and
                   not is_nil(updated.pph21_calculated) do
                insert_correction!(
                  payslip.id,
                  :pph21_calculated,
                  payslip.pph21_calculated || 0,
                  updated.pph21_calculated,
                  "hitung ulang otomatis sesudah koreksi komponen",
                  user
                )
              end

              updated
            end)
        end
    end
  end

  defp insert_correction!(payslip_id, field, old, new, reason, user) do
    {:ok, _} =
      %Correction{}
      |> Correction.changeset(%{
        payslip_id: payslip_id,
        field: Atom.to_string(field),
        old_value: old,
        new_value: new,
        reason: reason,
        corrected_by_id: user && user.id
      })
      |> Repo.insert()
  end

  @wage_fields [
    :basic_salary,
    :allowance,
    :meal_amount,
    :transport_amount,
    :daily_wage_amount,
    :overtime_amount
  ]

  defp correction_attrs(run, payslip, changes, pph_change) do
    change_map = Map.new(changes, fn {field, _old, new} -> {field, new} end)
    merged = Map.merge(Map.take(payslip, @correctable_fields), change_map)

    gross =
      merged.basic_salary + merged.allowance + merged.meal_amount + merged.transport_amount +
        merged.daily_wage_amount + merged.overtime_amount

    component_changed? = Enum.any?(changes, fn {field, _o, _n} -> field in @wage_fields end)

    base = Map.merge(change_map, %{gross_amount: gross})

    attrs =
      if component_changed? or pph_change do
        recalculate_tax_attrs(run, payslip, gross, merged, pph_change, component_changed?)
        |> Map.merge(base)
        # pph21_amount final ditentukan logika pajak (mesin /
        # override dipertahankan / override manual baru), bukan
        # sekadar change_map.
        |> Map.put(
          :pph21_amount,
          recalculated_pph_amount(run, payslip, gross, merged, pph_change, component_changed?)
        )
      else
        base
      end

    Map.put(
      attrs,
      :net_amount,
      gross - merged.bpjs_employee_total - Map.fetch!(attrs, :pph21_amount)
    )
  end

  # Hitung ulang snapshot pajak sesudah koreksi. Mengembalikan attrs
  # pajak (tanpa pph21_amount final; lihat recalculated_pph_amount/6
  # yang memakai hasil yang sama lewat process dictionary-free
  # recompute — fungsi murni + query akumulasi yang sama).
  defp recalculate_tax_attrs(run, payslip, gross, _merged, pph_change, component_changed?) do
    {tax_attrs, tax_warnings, tax_incomplete?} = tax_recompute(run, payslip, gross)

    warnings = fresh_warnings(payslip.warnings, tax_warnings)

    warnings =
      if is_nil(pph_change) and payslip.pph21_override and component_changed? do
        Enum.uniq(
          warnings ++
            ["komponen berubah sesudah override PPh 21, periksa kembali override-nya"]
        )
      else
        warnings
      end

    incomplete? =
      tax_incomplete? or
        Enum.any?(warnings, &String.contains?(&1, "belum dikonfigurasi (OI-"))

    override? =
      cond do
        pph_change ->
          {_field, _old, manual} = pph_change
          manual != tax_attrs.pph21_calculated

        component_changed? ->
          payslip.pph21_override

        true ->
          payslip.pph21_override
      end

    tax_attrs
    |> Map.put(:pph21_override, override?)
    |> Map.put(:warnings, warnings)
    |> Map.put(:incomplete, incomplete?)
  end

  defp recalculated_pph_amount(run, payslip, gross, merged, pph_change, component_changed?) do
    cond do
      pph_change ->
        {_field, _old, manual} = pph_change
        manual

      component_changed? and payslip.pph21_override ->
        payslip.pph21_amount

      component_changed? ->
        {tax_attrs, _warnings, _incomplete?} = tax_recompute(run, payslip, gross)
        tax_attrs.pph21_calculated || 0

      true ->
        merged.pph21_amount
    end
  end

  defp tax_recompute(run, payslip, gross) do
    employee = Repo.get!(Employee, payslip.employee_id)
    profile = get_tax_profile(payslip.employee_id, run.payday_date.year)

    tax_gross =
      gross + payslip.bpjs_jkk_employer + payslip.bpjs_jkm_employer +
        payslip.bpjs_kesehatan_employer

    compute_tax(
      run,
      employee,
      profile,
      tax_gross,
      payslip.bpjs_jht_employee + payslip.bpjs_jp_employee,
      payslip.tax_final_period,
      config()
    )
  end

  @doc """
  Tandai/lepas penanda masa pajak terakhir per karyawan pada slip
  draf (bulan berhenti, §5.3; Desember otomatis masa terakhir dan
  tidak bisa dilepas). Hanya pegawai tetap pajak; hitungan pajak
  dihitung ulang (override dipertahankan + peringatan), tercatat
  audit koreksi.
  """
  def mark_tax_final_period(%Payslip{} = payslip, marked, user, reason \\ nil)
      when is_boolean(marked) do
    run = Repo.get!(Run, payslip.payroll_run_id)
    profile = get_tax_profile(payslip.employee_id, run.payday_date.year)

    cond do
      user && not Hris.Authorization.can?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status == "published" ->
        {:error, :published}

      not match?(%TaxProfile{tax_class: "pegawai_tetap"}, profile) ->
        {:error, :not_pegawai_tetap}

      run.payday_date.month == 12 and not marked ->
        {:error, :december_final_period}

      payslip.tax_final_period == marked ->
        {:ok, payslip}

      true ->
        Repo.transaction(fn ->
          employee = Repo.get!(Employee, payslip.employee_id)

          {tax_attrs, tax_warnings, tax_incomplete?} =
            compute_tax(
              run,
              employee,
              profile,
              payslip.tax_gross_amount || payslip.gross_amount,
              payslip.bpjs_jht_employee + payslip.bpjs_jp_employee,
              marked,
              config()
            )

          warnings =
            Enum.uniq(
              fresh_warnings(payslip.warnings, tax_warnings) ++
                if(payslip.pph21_override,
                  do: ["masa terakhir berubah sesudah override PPh 21, periksa kembali"],
                  else: []
                )
            )

          pph_amount =
            if payslip.pph21_override,
              do: payslip.pph21_amount,
              else: tax_attrs.pph21_calculated || 0

          attrs =
            tax_attrs
            |> Map.merge(%{
              pph21_amount: pph_amount,
              pph21_override: payslip.pph21_override,
              warnings: warnings,
              incomplete:
                tax_incomplete? or
                  Enum.any?(warnings, &String.contains?(&1, "belum dikonfigurasi (OI-")),
              net_amount: payslip.gross_amount - payslip.bpjs_employee_total - pph_amount
            })

          {:ok, updated} = payslip |> Payslip.changeset(attrs) |> Repo.update()

          insert_correction!(
            payslip.id,
            :tax_final_period,
            if(payslip.tax_final_period, do: 1, else: 0),
            if(marked, do: 1, else: 0),
            reason || "penanda masa pajak terakhir oleh HR",
            user
          )

          updated
        end)
    end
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

    # Sprint 19 §5.1: bruto pajak memuat iuran perusahaan
    # JKK/JKM/Kesehatan; JHT/JP perusahaan tidak.
    tax_gross =
      gross + bpjs.bpjs_jkk_employer + bpjs.bpjs_jkm_employer + bpjs.bpjs_kesehatan_employer

    profile = get_tax_profile(employee.id, run.payday_date.year)

    final_period? =
      match?(%TaxProfile{tax_class: "pegawai_tetap"}, profile) and
        run.payday_date.month == 12

    current_contributions = bpjs.bpjs_jht_employee + bpjs.bpjs_jp_employee

    {tax_attrs, tax_warnings, tax_incomplete?} =
      compute_tax(run, employee, profile, tax_gross, current_contributions, final_period?, cfg)

    warnings = overtime_warnings ++ bpjs_warnings ++ tax_warnings

    bpjs
    |> Map.merge(%{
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
      pph21_amount: tax_attrs.pph21_calculated || 0,
      net_amount: gross - bpjs.bpjs_employee_total - (tax_attrs.pph21_calculated || 0),
      incomplete: overtime_warnings != [] or tax_incomplete?,
      warnings: warnings
    })
    |> Map.merge(tax_attrs)
  end

  # Mesin pajak satu slip: mengembalikan {attrs snapshot, warnings,
  # incomplete?}. Profil kosong / klasifikasi harian di run bulanan
  # = incomplete (publish terblokir), bukan ditebak nol.
  defp compute_tax(run, employee, profile, tax_gross, current_contributions, final_period?, cfg)

  defp compute_tax(_run, _employee, nil, tax_gross, _contributions, _final?, _cfg) do
    {empty_tax_attrs(tax_gross),
     [
       "status PTKP belum diisi: profil pajak tahun ini belum lengkap, " <>
         "PPh 21 belum dihitung dan run tidak bisa diterbitkan"
     ], true}
  end

  defp compute_tax(
         _run,
         _employee,
         %TaxProfile{tax_class: "tidak_tetap_harian"} = profile,
         tax_gross,
         _contributions,
         _final?,
         _cfg
       ) do
    attrs =
      tax_gross
      |> empty_tax_attrs()
      |> Map.merge(%{
        pph21_method: "ter_harian",
        tax_ptkp_status: profile.ptkp_status,
        tax_class: profile.tax_class
      })

    {attrs,
     [
       "klasifikasi pajak tidak tetap harian: pembayaran harian di luar run " <>
         "bulanan belum didukung; ubah klasifikasi bila dibayar bulanan"
     ], true}
  end

  defp compute_tax(run, employee, %TaxProfile{} = profile, tax_gross, contributions, final?, cfg) do
    opts = [
      npwp_status: profile.npwp_status,
      surcharge_enabled: cfg.pph21_no_npwp_surcharge_enabled
    ]

    {result, extra_warnings} =
      if profile.tax_class == "pegawai_tetap" and final? do
        reconciliation_result(run, employee, profile, tax_gross, contributions, opts)
      else
        {Tax.monthly(tax_gross, profile.ptkp_status, opts), []}
      end

    attrs = %{
      tax_gross_amount: tax_gross,
      pph21_calculated: result.amount,
      pph21_method: result.method,
      ter_category: result.category,
      ter_rate_bp: result.rate_bp,
      pph21_override: false,
      tax_final_period: profile.tax_class == "pegawai_tetap" and final?,
      tax_ptkp_status: profile.ptkp_status,
      tax_class: profile.tax_class,
      tax_npwp_surcharge: result.surcharge_applied,
      tax_annual_gross: Map.get(result, :annual_gross),
      tax_position_cost: Map.get(result, :position_cost),
      tax_employee_contributions: Map.get(result, :employee_contributions),
      tax_zakat: Map.get(result, :zakat),
      tax_ptkp_amount: Map.get(result, :ptkp_amount),
      tax_pkp: Map.get(result, :pkp),
      tax_annual_pph21: Map.get(result, :annual_tax),
      tax_previously_withheld: Map.get(result, :previously_withheld),
      tax_months_worked: Map.get(result, :months_worked),
      tax_opening_included: TaxProfile.opening_recorded?(profile)
    }

    warnings =
      npwp_warnings(profile, cfg) ++
        extra_warnings ++
        offboarding_final_period_warnings(run, employee, profile, final?)

    {attrs, warnings, false}
  end

  defp empty_tax_attrs(tax_gross) do
    %{
      tax_gross_amount: tax_gross,
      pph21_calculated: nil,
      pph21_method: nil,
      ter_category: nil,
      ter_rate_bp: nil,
      pph21_override: false,
      tax_final_period: false,
      tax_ptkp_status: nil,
      tax_class: nil,
      tax_npwp_surcharge: false,
      tax_annual_gross: nil,
      tax_position_cost: nil,
      tax_employee_contributions: nil,
      tax_zakat: nil,
      tax_ptkp_amount: nil,
      tax_pkp: nil,
      tax_annual_pph21: nil,
      tax_previously_withheld: nil,
      tax_months_worked: nil,
      tax_opening_included: false
    }
  end

  # Peringatan pajak lama dibuang saat hitung ulang supaya tidak
  # basi (mis. profil sudah diisi sesudah generate pertama).
  @tax_warning_markers [
    "status PTKP belum diisi",
    "NPWP/NIK",
    "offboarding efektif pada periode ini",
    "akumulasi setahun memakai slip manual lama",
    "klasifikasi pajak tidak tetap harian",
    "komponen berubah sesudah override",
    "masa terakhir berubah sesudah override"
  ]

  defp fresh_warnings(old_warnings, new_warnings) do
    kept =
      Enum.reject(old_warnings || [], fn warning ->
        Enum.any?(@tax_warning_markers, &String.contains?(warning, &1))
      end)

    Enum.uniq(kept ++ new_warnings)
  end

  defp npwp_warnings(%TaxProfile{npwp_status: "belum_dicek"}, _cfg),
    do: ["status NPWP/NIK belum dicek: PPh 21 dihitung normal, periksa sebelum terbit"]

  defp npwp_warnings(%TaxProfile{npwp_status: "tidak_ada"}, cfg) do
    if cfg.pph21_no_npwp_surcharge_enabled do
      ["tanpa NPWP/NIK valid: tarif PPh 21 20% lebih tinggi diterapkan"]
    else
      [
        "tanpa NPWP/NIK valid: tarif 20% lebih tinggi BELUM diterapkan " <>
          "(flag mati, menunggu konfirmasi konsultan pajak)"
      ]
    end
  end

  defp npwp_warnings(_profile, _cfg), do: []

  # Bulan berhenti: HR yang menandai masa terakhir (§5.3), sistem
  # hanya mengingatkan bila offboarding efektif pada cut-off ini.
  defp offboarding_final_period_warnings(run, employee, profile, final?) do
    if profile.tax_class == "pegawai_tetap" and not final? and
         Repo.exists?(
           from o in Hris.Offboarding.EmployeeOffboarding,
             where:
               o.employee_id == ^employee.id and o.status != "dibatalkan" and
                 o.effective_on >= ^run.period_start and o.effective_on <= ^run.period_end
         ) do
      [
        "offboarding efektif pada periode ini: tandai masa pajak terakhir " <>
          "bila ini slip terakhir karyawan (rekonsiliasi setahun)"
      ]
    else
      []
    end
  end

  # Akumulasi setahun dari slip terbit masa sebelumnya (masa pajak =
  # bulan gajian) + saldo awal + masa ini. Slip manual lama dipakai
  # apa adanya: bruto pajak didekati bruto + iuran perusahaan
  # tersimpan, dinyatakan sebagai peringatan (§8/OI-51).
  defp reconciliation_result(run, employee, profile, tax_gross, current_contributions, opts) do
    prior =
      Repo.all(
        from p in Payslip,
          join: r in Run,
          on: r.id == p.payroll_run_id,
          where:
            p.employee_id == ^employee.id and r.status == "published" and
              r.payday_date < ^run.payday_date and
              fragment("EXTRACT(YEAR FROM ?)::int", r.payday_date) == ^run.payday_date.year,
          order_by: [asc: r.payday_date]
      )

    prior_tax_gross =
      Enum.sum(
        Enum.map(prior, fn slip ->
          slip.tax_gross_amount ||
            slip.gross_amount + slip.bpjs_jkk_employer + slip.bpjs_jkm_employer +
              slip.bpjs_kesehatan_employer
        end)
      )

    prior_contributions =
      Enum.sum(Enum.map(prior, &(&1.bpjs_jht_employee + &1.bpjs_jp_employee)))

    result =
      Tax.reconciliation(%{
        annual_gross: profile.opening_gross + prior_tax_gross + tax_gross,
        months_worked: profile.opening_months + length(prior) + 1,
        employee_contributions:
          profile.opening_employee_contributions + prior_contributions + current_contributions,
        zakat: profile.opening_zakat + profile.annual_zakat,
        ptkp_status: profile.ptkp_status,
        previously_withheld: profile.opening_pph21 + Enum.sum(Enum.map(prior, & &1.pph21_amount)),
        opts: opts
      })

    warnings =
      if Enum.any?(prior, &(&1.pph21_method == "manual_lama")) do
        [
          "akumulasi setahun memakai slip manual lama apa adanya; bruto pajaknya " <>
            "didekati dari bruto + iuran perusahaan tersimpan"
        ]
      else
        []
      end

    {result, warnings}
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
