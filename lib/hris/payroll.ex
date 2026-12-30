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

  Sprint 22 FR-20 (P0 payroll): koreksi absensi massal ada di
  `Hris.Attendance`; di sini tarif lembur berversi di aplikasi
  (env fallback, 0 eksplisit != kosong, snapshot pada run),
  penyesuaian manual bernama yang bertahan generate ulang,
  kelengkapan pajak (saldo awal terkonfirmasi vs belum, impor CSV
  berpratinjau, konfirmasi nol massal), dan maker-checker run
  draf -> menunggu persetujuan -> disetujui -> terbit (maker tidak
  bisa menyetujui sendiri termasuk System Admin, penyetuju tidak
  menerbitkan, edit terkunci sesudah diajukan). Angka tarif tetap
  keputusan perusahaan (OI-67), tidak dikarang.

  Sprint 23 FR-22 THR: slip THR terbit (`Hris.Thr`) otomatis masuk
  sebagai baris penyesuaian bernama "THR {hari raya}" kena pajak
  ke bruto TER run bulan tanggal bayar THR saat generate
  (`thr_payslip_id` unik anti dobel generate ulang); payroll bulan
  itu terbit/terkunci duluan -> masuk run bulan berikutnya
  penanda koreksi masa pajak. Pengajuan run terblokir bila THR
  terbit bulan itu belum masuk (generate ulang dulu).

  Sprint 24 FR-24 reimbursement + FR-25 kasbon: klaim disetujui
  jalur payroll dan cicilan kasbon aktif otomatis menjadi baris
  penyesuaian sistem (idempoten, bertahan generate ulang, satu
  klaim/cicilan tidak masuk dua run, cair/terpotong hanya run
  terbit, run batal/hapus/karyawan dikecualikan -> kembali
  menunggu). Cicilan kasbon pengurang `taxable: false` label
  "Cicilan kasbon (ke-n dari tenor)". Batas 50% PP 36/2021
  Pasal 65 KERAS: jumlah potongan Pasal 63 slip (flag `pasal63`
  penyesuaian, bawaan `potongan_lain` dianggap Pasal 63 sampai
  HR menandai lain, cicilan kasbon selalu; BPJS/PPh 21 tidak
  dihitung) paling banyak 50% bruto komponen upah periode itu
  di luar reimbursement/THR ([konfirmasi HR/ahli] definisi
  pembayaran upah OI-83). Cicilan menyusut sampai batas,
  selisih bergeser periode berikut + peringatan slip/panel HR;
  run tidak bisa diajukan bila potongan Pasal 63 non-kasbon
  saja sudah > 50%.
  """
  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Overtime.Request, as: OvertimeRequest

  alias Hris.Payroll.{
    Adjustment,
    AdjustmentHistory,
    Correction,
    OvertimeRateConfig,
    Payslip,
    Run,
    RunApproval,
    RunExclusion,
    SalaryConfig,
    SalaryConfigHistory,
    Tax,
    TaxProfile,
    TaxProfileHistory
  }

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

  @doc """
  Simpan (buat/perbarui) konfigurasi gaji karyawan oleh HR.
  Sprint 22 §3.4: setiap field yang berubah tercatat di
  `salary_config_history` (lama -> baru, pelaku, alasan opsional).
  Slip draf yang sudah digenerate tidak berubah diam-diam —
  pemanggil memberi peringatan generate ulang.
  """
  def upsert_salary_config(%Employee{} = employee, attrs, user \\ nil, reason \\ nil) do
    existing = get_salary_config(employee.id)
    config = existing || %SalaryConfig{employee_id: employee.id}
    changeset = SalaryConfig.changeset(config, attrs)

    if changeset.valid? do
      Repo.transaction(fn ->
        {:ok, saved} = Repo.insert_or_update(changeset)

        for field <- SalaryConfig.amount_fields() ++ [:bpjs_full_enrolled],
            old = existing && Map.fetch!(existing, field),
            new = Map.fetch!(saved, field),
            old != new do
          {:ok, _} =
            %SalaryConfigHistory{}
            |> SalaryConfigHistory.changeset(%{
              employee_id: employee.id,
              field: Atom.to_string(field),
              old_value: salary_value_label(old),
              new_value: salary_value_label(new),
              reason: reason,
              actor_id: user && user.id
            })
            |> Repo.insert()
        end

        saved
      end)
    else
      {:error, changeset}
    end
  end

  defp salary_value_label(nil), do: nil
  defp salary_value_label(true), do: "ya"
  defp salary_value_label(false), do: "tidak"
  defp salary_value_label(value) when is_integer(value), do: Integer.to_string(value)

  @doc "Riwayat audit konfigurasi gaji karyawan, terbaru dulu."
  def list_salary_config_history(employee_id, limit \\ 20) do
    Repo.all(
      from h in SalaryConfigHistory,
        where: h.employee_id == ^employee_id,
        order_by: [desc: h.inserted_at, desc: h.id],
        limit: ^limit,
        preload: [:actor]
    )
  end

  @doc """
  Run draf yang sudah digenerate (punya slip): perubahan
  konfigurasi gaji/tarif sesudah generate baru terpakai sesudah
  generate ulang.
  """
  def generated_draft_runs do
    Repo.all(
      from r in Run,
        join: p in Payslip,
        on: p.payroll_run_id == r.id,
        where: r.status == "draft",
        distinct: true,
        order_by: [asc: r.payday_date]
    )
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
        preload: [:npwp_checked_by, :opening_confirmed_by, history: :actor]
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
  def upsert_tax_profile(%Employee{} = employee, attrs, user, reason \\ nil, opts \\ []) do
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

              # Sprint 22 §6.1: saldo awal terkonfirmasi hanya
              # bila dinyatakan eksplisit (impor/konfirmasi massal/
              # centang form) atau saldo bukan nol beralasan.
              changeset =
                if Keyword.get(opts, :confirm_opening, false) or
                     opening_without_reason?(changeset, "terisi") do
                  changeset
                  |> Ecto.Changeset.put_change(
                    :opening_confirmed_at,
                    DateTime.utc_now(:second)
                  )
                  |> Ecto.Changeset.put_change(:opening_confirmed_by_id, user && user.id)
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
      # Sprint 22 §6.1 kelompok (2): profil ada, saldo awal belum
      # dikonfirmasi (angka 0 belum berarti apa-apa).
      opening_unconfirmed:
        Enum.filter(employees, fn employee ->
          match?(%TaxProfile{opening_confirmed_at: nil}, profiles[employee.id])
        end),
      npwp_unchecked:
        Enum.filter(employees, fn employee ->
          match?(%TaxProfile{npwp_status: "belum_dicek"}, profiles[employee.id])
        end),
      npwp_missing:
        Enum.filter(employees, fn employee ->
          match?(%TaxProfile{npwp_status: "tidak_ada"}, profiles[employee.id])
        end),
      # FR-22 §4.4: penerima THR terbit tahun ini tanpa profil
      # pajak — slip THR tetap terbit, payroll bulan pembayaran
      # incomplete sampai profil dilengkapi.
      thr_missing_profile: thr_recipients_missing_tax_profile(tax_year, profiles)
    }
  end

  defp thr_recipients_missing_tax_profile(tax_year, profiles) do
    Repo.all(
      from p in Hris.Thr.Payslip,
        join: r in Hris.Thr.Run,
        on: r.id == p.thr_run_id,
        join: e in assoc(p, :employee),
        where:
          p.kind == "penerima" and r.status == "published" and
            fragment("EXTRACT(YEAR FROM ?)::int", r.payment_date) == ^tax_year,
        order_by: [asc: e.name],
        select: {e, r.id}
    )
    |> Enum.reject(fn {employee, thr_run_id} ->
      Map.has_key?(profiles, employee.id) or
        employee.id in Hris.Thr.excluded_employee_ids(%Hris.Thr.Run{id: thr_run_id})
    end)
    |> Enum.map(fn {employee, _thr_run_id} -> employee end)
    |> Enum.uniq_by(& &1.id)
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

  def generate_payslips(%Run{status: status}, _user)
      when status in ["menunggu_persetujuan", "disetujui"],
      do: {:error, :locked}

  def generate_payslips(%Run{} = run, user) do
    if user && not Hris.Authorization.can?(user, "payroll.manage") do
      {:error, :unauthorized}
    else
      do_generate_payslips(run, user)
    end
  end

  @doc "Jumlah koreksi komponen slip draf yang hilang bila generate ulang (§5.1)."
  def draft_corrections_count(%Run{} = run) do
    Repo.aggregate(
      from(c in Correction,
        join: p in Payslip,
        on: p.id == c.payslip_id,
        where: p.payroll_run_id == ^run.id
      ),
      :count
    )
  end

  defp do_generate_payslips(run, user) do
    rates = resolved_overtime_rates(run.period_end)
    cfg = Map.merge(config(), rates_to_cfg(rates))

    employees =
      Employee
      |> where([e], e.active == true)
      |> order_by([e], asc: e.name)
      |> Repo.all()

    Repo.transaction(fn ->
      Repo.delete_all(from p in Payslip, where: p.payroll_run_id == ^run.id)

      # FR-22 §4.4: baris THR terbit masuk bruto masa pajak bulan
      # ini sebelum slip dihitung (anti dobel thr_payslip_id).
      thr_created = sync_thr_adjustments!(run, user)

      # FR-24: klaim reimbursement disetujui jalur payroll masuk
      # sebagai penyesuaian sebelum slip dihitung, hanya untuk
      # karyawan yang benar-benar menerima slip run ini (aktif +
      # konfigurasi lengkap + tidak dikecualikan).
      eligible_ids =
        employees
        |> Enum.filter(&(missing_config_reasons(&1, get_salary_config(&1.id)) == []))
        |> Enum.map(& &1.id)

      excluded_ids = run |> list_run_exclusions() |> Enum.map(& &1.employee_id)

      reimbursement_created =
        sync_reimbursement_adjustments!(run, user, eligible_ids, excluded_ids)

      # Snapshot tarif terpakai + maker (§4.3/§3.2). Penyesuaian
      # terikat run+karyawan tidak ikut terhapus (§5.1).
      {:ok, _run} =
        run
        |> Run.changeset(%{
          overtime_rate_snapshot: rates_snapshot(rates),
          last_edited_by_id: user && user.id,
          last_edited_at: DateTime.utc_now(:second)
        })
        |> Repo.update()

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

      # FR-25: cicilan kasbon jatuh tempo masuk sesudah slip
      # ada supaya batas 50% Pasal 65 dihitung dari bruto
      # komponen upah slip nyata; cicilan karyawan tanpa slip
      # dilepas kembali menunggu. Slip terdampak dihitung ulang
      # di dalam sinkronisasi (penyesuaian pengurang + pajak).
      loan_sync =
        sync_loan_installments!(
          run,
          user,
          Enum.map(generated, & &1.employee_id),
          excluded_ids
        )

      %{
        generated: length(generated),
        incomplete: Enum.count(generated, & &1.incomplete),
        missing: missing,
        adjustments_kept: length(list_adjustments(run)),
        thr_adjustments_created: thr_created,
        reimbursement_adjustments_created: reimbursement_created,
        loan_installments_created: loan_sync.created,
        loan_installments_capped: loan_sync.capped
      }
    end)
  end

  @doc """
  Terbitkan run (Sprint 22 §3.2): hanya dari `disetujui`, oleh
  pemegang `payroll.publish` yang BUKAN penyetuju yang sama
  (pemisahan tiga tangan). Maker boleh menerbitkan karena angka
  sudah terkunci persetujuan orang kedua. Snapshot total
  persetujuan harus sama dengan total kini. Slip terlihat
  karyawan + notifikasi satu transaksi.
  """
  def publish_run(%Run{status: "published"}, _user), do: {:error, :published}

  def publish_run(%Run{} = run, user) do
    payslips = Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id)

    cond do
      user && not Hris.Authorization.can?(user, "payroll.publish") ->
        {:error, :unauthorized}

      run.status != "disetujui" ->
        {:error, :not_approved}

      user && run.approved_by_id == user.id ->
        {:error, :approver_cannot_publish}

      payslips == [] ->
        {:error, :no_payslips}

      Enum.any?(payslips, & &1.incomplete) ->
        {:error, :incomplete_payslips}

      run.approval_totals && run.approval_totals != run_totals(run) ->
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

            # FR-24: klaim reimbursement di run ini cair hanya
            # sekarang (run terbit) dan hanya bila karyawannya
            # ber-slip; baris tanpa slip (dikecualikan) dilepas
            # supaya klaim menunggu run berikutnya, bukan cair
            # diam-diam tanpa dibayar.
            settle_reimbursement_adjustments!(published, payslips, user)

            # FR-25: cicilan kasbon terpotong + sisa berkurang
            # hanya sekarang; baris tanpa slip dilepas kembali
            # menunggu run berikutnya.
            settle_loan_installments!(published, payslips, user)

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

      run.status != "draft" ->
        {:error, :locked}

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

          # Sprint 22 §5.3: alasan wajib untuk SEMUA koreksi komponen.
          changes != [] && blank?(reason) ->
            {:error, :reason_required}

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

              touch_maker!(run, user)

              # FR-25: komponen upah berubah -> batas 50% Pasal
              # 65 dihitung ulang, cicilan kasbon menyesuaikan.
              enforce_loan_cap!(run, payslip.employee_id, user)
              Repo.get!(Payslip, payslip.id)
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

    sums = adjustment_sums(run.id, payslip.employee_id)

    gross =
      merged.basic_salary + merged.allowance + merged.meal_amount + merged.transport_amount +
        merged.daily_wage_amount + merged.overtime_amount + sums.add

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

    attrs
    |> Map.put(:adjustment_add_total, sums.add)
    |> Map.put(:adjustment_deduct_total, sums.deduct)
    |> Map.put(
      :net_amount,
      gross - sums.deduct - merged.bpjs_employee_total - Map.fetch!(attrs, :pph21_amount)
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

    sums = adjustment_sums(run.id, payslip.employee_id)

    tax_gross =
      gross - (sums.add - sums.taxable_add) + sums.taxable_deduct +
        payslip.bpjs_jkk_employer + payslip.bpjs_jkm_employer +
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

      run.status != "draft" ->
        {:error, :locked}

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
              net_amount:
                payslip.gross_amount - payslip.adjustment_deduct_total -
                  payslip.bpjs_employee_total - pph_amount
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

          touch_maker!(run, user)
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

  ## Tarif lembur di aplikasi (Sprint 22 FR-20 §4)

  @doc """
  Resolusi tarif lembur berlaku pada `date`: versi database dengan
  `effective_from` terakhir yang <= tanggal; bila tidak ada versi
  database, env yang sekarang (sumber "env"); bila keduanya
  kosong, belum dikonfigurasi. Field kosong pada versi database
  berarti belum dikonfigurasi untuk field itu — tidak mewarisi
  env/versi lama. Nilai 0 eksplisit berbeda dari kosong.
  """
  def resolved_overtime_rates(%Date{} = date) do
    version =
      Repo.one(
        from c in OvertimeRateConfig,
          where: c.effective_from <= ^date,
          order_by: [desc: c.effective_from, desc: c.id],
          limit: 1
      )

    if version do
      %{
        source: "database",
        config_id: version.id,
        effective_from: version.effective_from,
        rate_per_hour: version.rate_per_hour,
        flat_rate: version.flat_rate,
        daily_flat_per_hour: version.daily_flat_per_hour,
        holiday_multiplier: OvertimeRateConfig.holiday_multiplier(version),
        holiday_multiplier_bp: version.holiday_multiplier_bp,
        monthly_cap_minutes: version.monthly_cap_minutes
      }
    else
      env = config()
      overtime_env = Application.get_env(:hris, :overtime, [])

      multiplier = env.overtime_holiday_multiplier

      %{
        source:
          if(
            is_nil(env.overtime_rate_per_hour) and is_nil(env.overtime_flat_rate) and
              is_nil(env.overtime_daily_flat_per_hour) and is_nil(multiplier) and
              is_nil(Keyword.get(overtime_env, :monthly_cap_minutes)),
            do: "belum_dikonfigurasi",
            else: "env"
          ),
        config_id: nil,
        effective_from: nil,
        rate_per_hour: env.overtime_rate_per_hour,
        flat_rate: env.overtime_flat_rate,
        daily_flat_per_hour: env.overtime_daily_flat_per_hour,
        holiday_multiplier: multiplier,
        holiday_multiplier_bp: multiplier && round(multiplier * 10_000),
        monthly_cap_minutes: Keyword.get(overtime_env, :monthly_cap_minutes)
      }
    end
  end

  @doc "Tarif berlaku hari ini (Jakarta) untuk layar Tarif Lembur/panel."
  def current_overtime_rates, do: resolved_overtime_rates(Attendance.jakarta_today())

  @doc "Riwayat versi tarif, efektif terbaru dulu. Versi tidak diedit/dihapus."
  def list_overtime_rate_configs do
    Repo.all(
      from c in OvertimeRateConfig,
        order_by: [desc: c.effective_from, desc: c.id],
        preload: [:created_by]
    )
  end

  @doc """
  Tambah versi tarif baru (gate `payroll.rates`, alasan wajib).
  Mengabari pemegang `payroll.approve` + `payroll.manage` tanpa
  nominal (kategori payroll). Angka tarif keputusan perusahaan.
  """
  def create_overtime_rate_config(attrs, user) do
    if user && not Hris.Authorization.can?(user, "payroll.rates") do
      {:error, :unauthorized}
    else
      attrs =
        attrs
        |> Map.new(fn {key, value} -> {to_string(key), value} end)
        |> Map.put("created_by_id", user && user.id)

      changeset = OvertimeRateConfig.changeset(%OvertimeRateConfig{}, attrs)

      if changeset.valid? do
        Notifications.transact(fn ->
          with {:ok, saved} <- Repo.insert(changeset) do
            _ = Events.payroll_rates_changed(saved, user && user.id)
            {:ok, saved}
          end
        end)
      else
        {:error, changeset}
      end
    end
  end

  defp rates_to_cfg(rates) do
    %{
      overtime_rate_per_hour: rates.rate_per_hour,
      overtime_flat_rate: rates.flat_rate,
      overtime_daily_flat_per_hour: rates.daily_flat_per_hour,
      overtime_holiday_multiplier: rates.holiday_multiplier
    }
  end

  defp rates_snapshot(rates) do
    %{
      "source" => rates.source,
      "config_id" => rates.config_id,
      "effective_from" => rates.effective_from && Date.to_iso8601(rates.effective_from),
      "rate_per_hour" => rates.rate_per_hour,
      "flat_rate" => rates.flat_rate,
      "daily_flat_per_hour" => rates.daily_flat_per_hour,
      "holiday_multiplier_bp" => rates.holiday_multiplier_bp,
      "monthly_cap_minutes" => rates.monthly_cap_minutes
    }
  end

  @doc """
  True bila tarif berlaku kini (untuk `period_end` run) berbeda
  dari snapshot generate run — detail run menampilkan peringatan
  generate ulang (§4.3).
  """
  def rates_changed_since_generate?(%Run{overtime_rate_snapshot: nil}), do: false

  def rates_changed_since_generate?(%Run{} = run) do
    rates_snapshot(resolved_overtime_rates(run.period_end)) != run.overtime_rate_snapshot
  end

  @doc """
  Pratinjau dampak tarif untuk periode cut-off (§4.2): pengajuan
  lembur disetujui, karyawan terdampak, pengelompokan kebutuhan
  tarif; yang tarifnya kosong ditandai. Tanpa lembur disetujui,
  tarif kosong tidak memblokir apa pun.
  """
  def overtime_impact(%Date{} = period_start, %Date{} = period_end) do
    rates = resolved_overtime_rates(period_end)

    requests =
      Repo.all(
        from o in OvertimeRequest,
          where: o.status == "disetujui",
          order_by: [asc: o.planned_start_at],
          preload: [:employee]
      )
      |> Enum.filter(fn request ->
        date = request.planned_start_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
        Date.compare(date, period_start) != :lt and Date.compare(date, period_end) != :gt
      end)

    group_defs = [
      {:per_jam, "Per jam", rates.rate_per_hour},
      {:flat, "Flat per pengajuan", rates.flat_rate},
      {:flat_harian, "Flat Harian per jam", rates.daily_flat_per_hour},
      {:libur, "Kelipatan libur", rates.holiday_multiplier_bp}
    ]

    groups =
      Enum.map(group_defs, fn {key, label, rate} ->
        members =
          Enum.filter(
            requests,
            &(overtime_need(&1) |> elem(0) == key or overtime_need(&1) |> elem(1) == key)
          )

        %{
          key: key,
          label: label,
          rate: rate,
          requests: length(members),
          employees: members |> Enum.map(& &1.employee_id) |> Enum.uniq() |> length(),
          missing?: members != [] and is_nil(rate)
        }
      end)

    missing_requests =
      Enum.filter(requests, fn request ->
        {base_need, libur_need} = overtime_need(request)

        rate_missing?(base_need, rates) or
          (libur_need == :libur and is_nil(rates.holiday_multiplier_bp))
      end)

    %{
      rates: rates,
      total_requests: length(requests),
      total_employees: requests |> Enum.map(& &1.employee_id) |> Enum.uniq() |> length(),
      groups: groups,
      missing_requests: length(missing_requests),
      missing_employees:
        missing_requests |> Enum.map(& &1.employee_id) |> Enum.uniq() |> length(),
      any_missing?: missing_requests != []
    }
  end

  # Kebutuhan tarif satu pengajuan: {kebutuhan dasar, :libur | nil}.
  defp overtime_need(%OvertimeRequest{employee: %Employee{status: "harian"}} = request),
    do: {:flat_harian, if(request.day_type == "libur", do: :libur)}

  defp overtime_need(%OvertimeRequest{rate_mode: "flat"} = request),
    do: {:flat, if(request.day_type == "libur", do: :libur)}

  defp overtime_need(%OvertimeRequest{} = request),
    do: {:per_jam, if(request.day_type == "libur", do: :libur)}

  defp rate_missing?(:per_jam, rates), do: is_nil(rates.rate_per_hour)
  defp rate_missing?(:flat, rates), do: is_nil(rates.flat_rate)
  defp rate_missing?(:flat_harian, rates), do: is_nil(rates.daily_flat_per_hour)

  ## Penyesuaian manual bernama (Sprint 22 FR-20 §5)

  @doc "Penyesuaian aktif run (hapus lunak disembunyikan kecuali diminta)."
  def list_adjustments(%Run{} = run, opts \\ []) do
    query =
      from a in Adjustment,
        where: a.payroll_run_id == ^run.id,
        order_by: [asc: a.employee_id, asc: a.id],
        preload: [:employee, :created_by, :updated_by, :deleted_by, history: :actor]

    query =
      if Keyword.get(opts, :include_deleted, false),
        do: query,
        else: where(query, [a], is_nil(a.deleted_at))

    Repo.all(query)
  end

  @doc "Penyesuaian aktif satu karyawan pada run (rincian slip)."
  def list_adjustments_for(run_id, employee_id) do
    Repo.all(
      from a in Adjustment,
        where:
          a.payroll_run_id == ^run_id and a.employee_id == ^employee_id and
            is_nil(a.deleted_at),
        order_by: [asc: a.id]
    )
  end

  @doc """
  Baris penyesuaian koreksi periode lalu/rapel yang menunjuk
  periode asal `payday_date` dari run berikutnya (§5.2, jejak dua
  arah dari detail run asal).
  """
  def adjustments_from_later_runs(%Run{} = run) do
    Repo.all(
      from a in Adjustment,
        join: r in Run,
        on: r.id == a.payroll_run_id,
        where:
          a.source_payday_date == ^run.payday_date and a.payroll_run_id != ^run.id and
            is_nil(a.deleted_at),
        order_by: [asc: r.payday_date, asc: a.id],
        preload: [:employee, payroll_run: r]
    )
  end

  defp adjustment_sums(run_id, employee_id) do
    adjustments = list_adjustments_for(run_id, employee_id)

    %{
      add: sum_kind(adjustments, "penambah"),
      deduct: sum_kind(adjustments, "pengurang"),
      taxable_add:
        adjustments
        |> Enum.filter(&(&1.kind == "penambah" and &1.taxable))
        |> Enum.map(& &1.amount)
        |> Enum.sum(),
      taxable_deduct:
        adjustments
        |> Enum.filter(&(&1.kind == "pengurang" and &1.taxable))
        |> Enum.map(& &1.amount)
        |> Enum.sum()
    }
  end

  defp sum_kind(adjustments, kind) do
    adjustments |> Enum.filter(&(&1.kind == kind)) |> Enum.map(& &1.amount) |> Enum.sum()
  end

  @doc """
  Buat baris penyesuaian pada run draf (gate `payroll.manage`,
  alasan wajib). Default kena pajak: penambah ya, pengurang
  tidak. Slip karyawan itu (bila sudah ada) dihitung ulang
  termasuk PPh 21 mesin kecuali override.
  """
  def create_adjustment(%Run{} = run, attrs, user) do
    # Baris THR (FR-22) + reimbursement (FR-24) + cicilan
    # kasbon (FR-25) hanya dibuat sistem dari sumbernya,
    # tidak manual.
    case to_string(attrs[:category] || attrs["category"] || "") do
      "thr" -> {:error, :thr_system_adjustment}
      "reimbursement" -> {:error, :reimbursement_system_adjustment}
      "cicilan_kasbon" -> {:error, :loan_system_adjustment}
      _other -> do_create_adjustment(run, attrs, user)
    end
  end

  defp do_create_adjustment(%Run{} = run, attrs, user) do
    with :ok <- ensure_run_editable(run, user) do
      attrs = normalize_adjustment_attrs(attrs, run, user, :create)
      changeset = Adjustment.changeset(%Adjustment{}, attrs)

      if changeset.valid? do
        Repo.transaction(fn ->
          {:ok, saved} = Repo.insert(changeset)

          insert_adjustment_history!(
            saved,
            "dibuat",
            adjustment_detail(saved),
            saved.reason,
            user
          )

          apply_adjustments_to_payslip!(run, saved.employee_id, user)
          # FR-25: potongan Pasal 63 baru bisa menyusutkan
          # cicilan kasbon sampai batas 50% Pasal 65.
          enforce_loan_cap!(run, saved.employee_id, user)
          touch_maker!(run, user)
          Repo.preload(saved, [:employee, :created_by])
        end)
      else
        {:error, changeset}
      end
    end
  end

  @doc "Ubah baris penyesuaian run draf; riwayat lama -> baru tercatat."
  def update_adjustment(%Adjustment{} = adjustment, attrs, user) do
    cond do
      adjustment.thr_payslip_id -> {:error, :thr_system_adjustment}
      adjustment.reimbursement_claim_id -> {:error, :reimbursement_system_adjustment}
      adjustment.loan_repayment_id -> {:error, :loan_system_adjustment}
      true -> do_update_adjustment(adjustment, attrs, user)
    end
  end

  defp do_update_adjustment(%Adjustment{} = adjustment, attrs, user) do
    run = Repo.get!(Run, adjustment.payroll_run_id)

    with :ok <- ensure_run_editable(run, user),
         :ok <- ensure_adjustment_active(adjustment) do
      old_detail = adjustment_detail(adjustment)
      attrs = normalize_adjustment_attrs(attrs, run, user, :update)
      changeset = Adjustment.changeset(adjustment, attrs)

      if changeset.valid? do
        Repo.transaction(fn ->
          {:ok, saved} = Repo.update(changeset)

          insert_adjustment_history!(
            saved,
            "diubah",
            "#{old_detail} -> #{adjustment_detail(saved)}",
            saved.reason,
            user
          )

          apply_adjustments_to_payslip!(run, saved.employee_id, user)

          if adjustment.employee_id != saved.employee_id do
            apply_adjustments_to_payslip!(run, adjustment.employee_id, user)
            enforce_loan_cap!(run, adjustment.employee_id, user)
          end

          enforce_loan_cap!(run, saved.employee_id, user)
          touch_maker!(run, user)
          Repo.preload(saved, [:employee, :created_by, :updated_by])
        end)
      else
        {:error, changeset}
      end
    end
  end

  @doc "Hapus lunak penyesuaian beralasan; pemeriksa tetap melihat jejaknya."
  def delete_adjustment(%Adjustment{} = adjustment, user, reason) do
    run = Repo.get!(Run, adjustment.payroll_run_id)

    cond do
      adjustment.thr_payslip_id ->
        {:error, :thr_system_adjustment}

      adjustment.reimbursement_claim_id ->
        {:error, :reimbursement_system_adjustment}

      adjustment.loan_repayment_id ->
        {:error, :loan_system_adjustment}

      blank?(reason) ->
        {:error, :reason_required}

      true ->
        with :ok <- ensure_run_editable(run, user),
             :ok <- ensure_adjustment_active(adjustment) do
          Repo.transaction(fn ->
            {:ok, saved} =
              adjustment
              |> Adjustment.changeset(%{
                deleted_at: DateTime.utc_now(:second),
                deleted_by_id: user && user.id,
                delete_reason: String.trim(reason),
                updated_by_id: user && user.id
              })
              |> Repo.update()

            insert_adjustment_history!(
              saved,
              "dihapus",
              adjustment_detail(saved),
              String.trim(reason),
              user
            )

            apply_adjustments_to_payslip!(run, saved.employee_id, user)
            # Ruang batas 50% bebas lagi: cicilan kasbon bisa
            # naik kembali sampai nominal jadwalnya.
            enforce_loan_cap!(run, saved.employee_id, user)
            touch_maker!(run, user)
            saved
          end)
        end
    end
  end

  defp ensure_adjustment_active(%Adjustment{deleted_at: nil}), do: :ok
  defp ensure_adjustment_active(%Adjustment{}), do: {:error, :already_deleted}

  defp ensure_run_editable(%Run{status: "published"}, _user), do: {:error, :published}

  defp ensure_run_editable(%Run{status: status}, _user) when status != "draft",
    do: {:error, :locked}

  defp ensure_run_editable(%Run{}, user) do
    if user && not Hris.Authorization.can?(user, "payroll.manage") do
      {:error, :unauthorized}
    else
      :ok
    end
  end

  defp normalize_adjustment_attrs(attrs, run, user, mode) do
    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      # Penanda THR/reimbursement/kasbon hanya diisi sistem,
      # tidak dari formulir manual.
      |> Map.drop([
        "thr_payslip_id",
        "thr_tax_correction",
        "reimbursement_claim_id",
        "loan_repayment_id"
      ])

    attrs =
      attrs
      |> Map.put("payroll_run_id", run.id)
      |> Map.put("updated_by_id", user && user.id)

    attrs =
      if mode == :create,
        do: Map.put(attrs, "created_by_id", user && user.id),
        else: attrs

    attrs =
      if Map.has_key?(attrs, "taxable") and not blank?(attrs["taxable"]) do
        Map.update!(attrs, "taxable", &parse_boolean/1)
      else
        Map.put(attrs, "taxable", attrs["kind"] != "pengurang")
      end

    # Flag Pasal 63 (FR-25): kosong = bawaan kategori
    # (potongan_lain dianggap Pasal 63), true/false tanda
    # eksplisit HR. Ubah tanpa field ini mempertahankan lama.
    cond do
      Map.has_key?(attrs, "pasal63") ->
        Map.update!(attrs, "pasal63", &parse_pasal63/1)

      mode == :create ->
        Map.put(attrs, "pasal63", nil)

      true ->
        attrs
    end
  end

  defp parse_pasal63(value) when value in [true, "true", "1"], do: true
  defp parse_pasal63(value) when value in [false, "false", "0"], do: false
  defp parse_pasal63(_value), do: nil

  defp parse_boolean(value) when is_boolean(value), do: value
  defp parse_boolean(value) when value in ["true", "1", "ya"], do: true
  defp parse_boolean(_value), do: false

  defp adjustment_detail(%Adjustment{} = adjustment) do
    "#{Adjustment.kind_label(adjustment.kind)} #{adjustment.label} " <>
      "(#{Adjustment.category_label(adjustment.category)}) " <>
      "#{format_rupiah(adjustment.amount)}, " <>
      if(adjustment.taxable, do: "kena pajak", else: "tidak kena pajak") <>
      if(Adjustment.pasal63?(adjustment), do: ", potongan Pasal 63", else: "")
  end

  defp insert_adjustment_history!(adjustment, action, detail, reason, user) do
    {:ok, _} =
      %AdjustmentHistory{}
      |> AdjustmentHistory.changeset(%{
        adjustment_id: adjustment.id,
        action: action,
        detail: detail,
        reason: reason,
        actor_id: user && user.id
      })
      |> Repo.insert()
  end

  # Hitung ulang slip karyawan sesudah penyesuaian berubah: bruto,
  # total penyesuaian, PPh 21 mesin (override dipertahankan +
  # peringatan), bersih. Tanpa slip: penyesuaian menggantung dan
  # memblokir pengajuan (§5.1), tidak ada yang dihitung.
  defp apply_adjustments_to_payslip!(run, employee_id, _user) do
    case Repo.get_by(Payslip, payroll_run_id: run.id, employee_id: employee_id) do
      nil ->
        :ok

      payslip ->
        sums = adjustment_sums(run.id, employee_id)

        base_gross =
          payslip.basic_salary + payslip.allowance + payslip.meal_amount +
            payslip.transport_amount + payslip.daily_wage_amount + payslip.overtime_amount

        gross = base_gross + sums.add
        {tax_attrs, tax_warnings, tax_incomplete?} = tax_recompute(run, payslip, gross)

        warnings =
          fresh_warnings(payslip.warnings, tax_warnings ++ loan_cap_warnings(run.id, employee_id))
          |> then(fn warnings ->
            if payslip.pph21_override do
              Enum.uniq(
                warnings ++
                  ["penyesuaian berubah sesudah override PPh 21, periksa kembali override-nya"]
              )
            else
              warnings
            end
          end)

        pph_amount =
          if payslip.pph21_override,
            do: payslip.pph21_amount,
            else: tax_attrs.pph21_calculated || 0

        attrs =
          tax_attrs
          |> Map.merge(%{
            gross_amount: gross,
            adjustment_add_total: sums.add,
            adjustment_deduct_total: sums.deduct,
            pph21_amount: pph_amount,
            pph21_override: payslip.pph21_override,
            warnings: warnings,
            incomplete:
              tax_incomplete? or
                Enum.any?(warnings, &String.contains?(&1, "belum dikonfigurasi (OI-")),
            net_amount: gross - sums.deduct - payslip.bpjs_employee_total - pph_amount
          })

        {:ok, _updated} = payslip |> Payslip.changeset(attrs) |> Repo.update()
        :ok
    end
  end

  @doc """
  Penyesuaian aktif yang karyawannya belum punya slip di run ini
  ("penyesuaian tanpa slip", memblokir pengajuan §5.1).
  """
  def adjustments_without_slip(%Run{} = run) do
    payslip_employee_ids =
      Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id, select: p.employee_id)

    # Khusus baris THR sistem (FR-22): karyawan yang diputuskan
    # dilewatkan beralasan di run ini tidak memblokir — mis.
    # penerima THR tambah manual pasca-PHK yang pajak masa
    # terakhirnya ditangani HR di luar slip bulanan, keputusannya
    # tercatat sebagai alasan pengecualian. Penyesuaian manual
    # tanpa slip tetap memblokir walau dikecualikan (Sprint 22).
    excluded_ids = run |> list_run_exclusions() |> Enum.map(& &1.employee_id)

    run
    |> list_adjustments()
    |> Enum.reject(&(&1.employee_id in payslip_employee_ids))
    # Baris reimbursement karyawan yang dikecualikan beralasan
    # juga tidak memblokir: saat run terbit barisnya dilepas dan
    # klaim menunggu run berikutnya (FR-24). Baris cicilan
    # kasbon tanpa slip sama: dilepas saat generate/terbit,
    # cicilan kembali menunggu (FR-25), tidak memblokir.
    |> Enum.reject(
      &((&1.thr_payslip_id || &1.reimbursement_claim_id) && &1.employee_id in excluded_ids)
    )
    |> Enum.reject(& &1.loan_repayment_id)
  end

  ## THR masuk bruto masa pajak (FR-22 Sprint 23 §4.4)

  @doc """
  Slip THR terbit yang seharusnya masuk run payroll ini tetapi
  belum ada baris penyesuaiannya: tanggal bayar THR sebulan dengan
  payday run ini, atau bulan sebelumnya yang payroll-nya sudah
  terbit/terkunci (jalur koreksi masa pajak). Pengajuan run
  terblokir sampai generate ulang memasukkannya — THR tidak
  hilang diam-diam dari bruto pajak.
  """
  def thr_pending_for_run(%Run{} = run) do
    run
    |> thr_candidates_for_run()
    |> Enum.reject(&thr_adjustment_exists?(&1.id))
  end

  # Kandidat THR untuk run ini: penerima terbit tidak dikecualikan,
  # nominal final > 0, dan bulan tanggal bayar = bulan payday run
  # (normal) atau lebih awal dengan payroll bulan itu sudah
  # terbit/terkunci/tidak ada (koreksi masa pajak).
  defp thr_candidates_for_run(%Run{} = run) do
    run_month = {run.payday_date.year, run.payday_date.month}

    Repo.all(
      from p in Hris.Thr.Payslip,
        join: r in Hris.Thr.Run,
        on: r.id == p.thr_run_id,
        where: p.kind == "penerima" and p.final_amount > 0 and r.status == "published",
        order_by: [asc: r.payment_date, asc: p.id],
        preload: [thr_run: r, employee: []]
    )
    |> Enum.reject(fn payslip ->
      payslip.employee_id in Hris.Thr.excluded_employee_ids(payslip.thr_run)
    end)
    |> Enum.filter(fn payslip ->
      payment_month = {payslip.thr_run.payment_date.year, payslip.thr_run.payment_date.month}

      cond do
        payment_month == run_month -> true
        payment_month > run_month -> false
        true -> payment_month_payroll_closed?(payment_month)
      end
    end)
  end

  defp payment_month_payroll_closed?({year, month}) do
    payroll_run =
      Repo.one(
        from r in Run,
          where:
            fragment("EXTRACT(YEAR FROM ?)::int", r.payday_date) == ^year and
              fragment("EXTRACT(MONTH FROM ?)::int", r.payday_date) == ^month,
          limit: 1
      )

    is_nil(payroll_run) or payroll_run.status != "draft"
  end

  defp thr_adjustment_exists?(thr_payslip_id) do
    Repo.exists?(from a in Adjustment, where: a.thr_payslip_id == ^thr_payslip_id)
  end

  # Buat baris penyesuaian bernama THR untuk kandidat yang belum
  # punya baris (unik thr_payslip_id anti dobel generate ulang).
  # Dipanggil di dalam transaksi generate sebelum slip dihitung.
  defp sync_thr_adjustments!(%Run{} = run, user) do
    run_month = {run.payday_date.year, run.payday_date.month}

    run
    |> thr_candidates_for_run()
    |> Enum.reject(&thr_adjustment_exists?(&1.id))
    |> Enum.map(fn payslip ->
      thr_run = payslip.thr_run
      payment_month = {thr_run.payment_date.year, thr_run.payment_date.month}
      correction? = payment_month != run_month

      reason =
        "Otomatis dari slip THR terbit #{thr_run.holiday_name} #{thr_run.year} " <>
          "(tanggal bayar #{Date.to_iso8601(thr_run.payment_date)}); PPh 21 " <>
          "digabung ke bruto masa pajak bulan ini (TER)" <>
          if(correction?,
            do:
              "; koreksi masa pajak: payroll bulan pembayaran THR terbit/terkunci " <>
                "lebih dulu — konfirmasi konsultan pajak",
            else: ""
          )

      {:ok, adjustment} =
        %Adjustment{}
        |> Adjustment.changeset(%{
          payroll_run_id: run.id,
          employee_id: payslip.employee_id,
          label: "THR #{thr_run.holiday_name}",
          category: "thr",
          kind: "penambah",
          amount: payslip.final_amount,
          taxable: true,
          reason: reason,
          thr_payslip_id: payslip.id,
          thr_tax_correction: correction?,
          created_by_id: user && user.id,
          updated_by_id: user && user.id
        })
        |> Repo.insert()

      insert_adjustment_history!(
        adjustment,
        "dibuat",
        adjustment_detail(adjustment),
        reason,
        user
      )

      adjustment
    end)
    |> length()
  end

  ## Reimbursement masuk slip (FR-24 Sprint 24)

  @doc """
  Klaim reimbursement disetujui jalur payroll milik karyawan
  ber-slip di run ini yang belum ada baris penyesuaiannya
  (disetujui sesudah generate terakhir). Pengajuan run
  terblokir sampai generate ulang memasukkannya — klaim tidak
  hilang diam-diam dari slip.
  """
  def reimbursement_pending_for_run(%Run{} = run) do
    payslip_employee_ids =
      Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id, select: p.employee_id)

    Hris.Reimbursements.pending_payroll_claims(payslip_employee_ids)
  end

  # Buat baris penyesuaian reimbursement untuk klaim disetujui
  # karyawan penerima slip run ini. Dipanggil di transaksi
  # generate sebelum slip dihitung; unik reimbursement_claim_id
  # anti dobel generate ulang/antar-run.
  defp sync_reimbursement_adjustments!(%Run{} = run, user, eligible_ids, excluded_ids) do
    claims = Hris.Reimbursements.approved_payroll_claims(eligible_ids, excluded_ids)

    Enum.each(claims, fn claim ->
      amount = Hris.Reimbursements.Claim.payable_amount(claim)

      reason =
        "Otomatis dari klaim reimbursement disetujui #{claim.category_name} " <>
          "(tanggal pengeluaran #{Date.to_iso8601(claim.expense_date)}); " <>
          if(claim.taxable,
            do: "kena pajak mengikuti kategori",
            else: "tidak kena pajak: penggantian berbukti riil"
          )

      {:ok, adjustment} =
        %Adjustment{}
        |> Adjustment.changeset(%{
          payroll_run_id: run.id,
          employee_id: claim.employee_id,
          label: "Reimbursement — #{claim.category_name}",
          category: "reimbursement",
          kind: "penambah",
          amount: amount,
          taxable: claim.taxable,
          reason: reason,
          reimbursement_claim_id: claim.id,
          created_by_id: user && user.id,
          updated_by_id: user && user.id
        })
        |> Repo.insert()

      insert_adjustment_history!(
        adjustment,
        "dibuat",
        adjustment_detail(adjustment),
        reason,
        user
      )

      Hris.Reimbursements.record_entered_run!(claim, run, user)
    end)

    length(claims)
  end

  # Saat run terbit: klaim ber-slip cair; baris tanpa slip
  # (karyawan dikecualikan beralasan) dilepas dari run supaya
  # klaim kembali menunggu run berikutnya.
  defp settle_reimbursement_adjustments!(%Run{} = run, payslips, user) do
    payslip_employee_ids = MapSet.new(payslips, & &1.employee_id)

    adjustments =
      Repo.all(
        from a in Adjustment,
          where:
            a.payroll_run_id == ^run.id and not is_nil(a.reimbursement_claim_id) and
              is_nil(a.deleted_at),
          preload: [:reimbursement_claim]
      )

    Enum.each(adjustments, fn adjustment ->
      claim = adjustment.reimbursement_claim

      if MapSet.member?(payslip_employee_ids, adjustment.employee_id) do
        Hris.Reimbursements.mark_paid_via_payroll!(claim, run, user)
      else
        Repo.delete!(adjustment)

        Hris.Reimbursements.record_released_from_run!(
          claim,
          run,
          user,
          "Karyawan tanpa slip di run terbit ini"
        )
      end
    end)

    :ok
  end

  ## Kasbon cicilan via slip + batas 50% Pasal 65 (FR-25 Sprint 24)

  @loan_cap_warning "cicilan dikurangi batas 50% PP 36/2021 Pasal 65: " <>
                      "selisih cicilan kasbon bergeser ke periode berikutnya, tanpa denda/bunga"

  @doc """
  Kasbon jatuh tempo karyawan ber-slip yang belum masuk run ini
  (aktif sesudah generate terakhir). Pengajuan run terblokir
  sampai generate ulang memasukkannya.
  """
  def loan_pending_for_run(%Run{} = run) do
    payslip_employee_ids =
      Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id, select: p.employee_id)

    Hris.Loans.pending_for_run(payslip_employee_ids, run.payday_date, run.id)
  end

  @doc """
  Laporan batas 50% Pasal 65 per slip run ini (panel HR):
  bruto komponen upah di luar reimbursement/THR
  ([konfirmasi HR/ahli] definisi pembayaran upah OI-83),
  batas 50%, total potongan Pasal 63 non-kasbon, cicilan
  kasbon, dan penanda lewat batas. BPJS/PPh 21 tidak dihitung.
  """
  def pasal63_report(%Run{} = run) do
    payslips =
      Repo.all(
        from p in Payslip,
          where: p.payroll_run_id == ^run.id,
          order_by: [asc: p.employee_id],
          preload: [:employee]
      )

    Enum.map(payslips, fn payslip ->
      adjustments = list_adjustments_for(run.id, payslip.employee_id)
      base = pasal65_base(payslip, adjustments)
      limit = div(base, 2)

      non_loan_total =
        adjustments
        |> Enum.filter(&(Adjustment.pasal63?(&1) and &1.category != "cicilan_kasbon"))
        |> Enum.map(& &1.amount)
        |> Enum.sum()

      loan_total =
        adjustments
        |> Enum.filter(&(&1.category == "cicilan_kasbon"))
        |> Enum.map(& &1.amount)
        |> Enum.sum()

      %{
        employee: payslip.employee,
        payslip: payslip,
        base: base,
        limit: limit,
        non_loan_total: non_loan_total,
        loan_total: loan_total,
        total: non_loan_total + loan_total,
        non_loan_over?: non_loan_total > limit,
        over?: non_loan_total + loan_total > limit,
        capped?:
          Enum.any?(payslip.warnings || [], &String.contains?(&1, "cicilan dikurangi batas 50%"))
      }
    end)
  end

  # Bruto komponen upah periode itu di luar reimbursement/THR:
  # pokok + tunjangan + makan + transport + upah harian +
  # lembur + penyesuaian penambah selain reimbursement/THR.
  defp pasal65_base(%Payslip{} = payslip, adjustments) do
    wage_components =
      payslip.basic_salary + payslip.allowance + payslip.meal_amount +
        payslip.transport_amount + payslip.daily_wage_amount + payslip.overtime_amount

    wage_additions =
      adjustments
      |> Enum.filter(&(&1.kind == "penambah" and &1.category not in ["reimbursement", "thr"]))
      |> Enum.map(& &1.amount)
      |> Enum.sum()

    wage_components + wage_additions
  end

  defp loan_cap_warnings(run_id, employee_id) do
    capped? =
      Repo.exists?(
        from r in Hris.Loans.Repayment,
          join: l in Hris.Loans.Loan,
          on: l.id == r.loan_id,
          where:
            r.payroll_run_id == ^run_id and r.kind == "cicilan_payroll" and
              r.status == "menunggu" and r.capped == true and l.employee_id == ^employee_id
      )

    if capped?, do: [@loan_cap_warning], else: []
  end

  defp waiting_loan_repayments(run_id, employee_id \\ nil) do
    query =
      from r in Hris.Loans.Repayment,
        join: l in Hris.Loans.Loan,
        on: l.id == r.loan_id,
        where:
          r.payroll_run_id == ^run_id and r.kind == "cicilan_payroll" and
            r.status == "menunggu",
        order_by: [asc: l.employee_id, asc: l.disbursed_on, asc: l.id, asc: r.id],
        preload: [loan: {l, [:employee]}]

    query =
      if employee_id,
        do: where(query, [r, l], l.employee_id == ^employee_id),
        else: query

    Repo.all(query)
  end

  # Buat cicilan menunggu untuk kasbon jatuh tempo karyawan
  # ber-slip, lepas cicilan karyawan tanpa slip/dikecualikan,
  # lalu tegakkan batas 50% per karyawan terdampak. Dipanggil
  # di transaksi generate sesudah slip dibuat; unik parsial
  # satu menunggu per kasbon anti dobel generate ulang/antar-run.
  defp sync_loan_installments!(%Run{} = run, user, payslip_employee_ids, excluded_ids) do
    existing = waiting_loan_repayments(run.id)

    {kept, released} =
      Enum.split_with(existing, fn repayment ->
        repayment.loan.employee_id in payslip_employee_ids and
          repayment.loan.employee_id not in excluded_ids
      end)

    Enum.each(released, fn repayment ->
      release_loan_installment!(
        repayment,
        run,
        user,
        "Karyawan tanpa slip/dikecualikan di run ini"
      )
    end)

    due =
      Hris.Loans.due_loans(
        Enum.reject(payslip_employee_ids, &(&1 in excluded_ids)),
        run.payday_date
      )

    Enum.each(due, fn loan ->
      planned = Hris.Loans.planned_installment_amount(loan)

      {:ok, _repayment} =
        %Hris.Loans.Repayment{}
        |> Hris.Loans.Repayment.changeset(%{
          loan_id: loan.id,
          kind: "cicilan_payroll",
          status: "menunggu",
          amount: planned,
          planned_amount: planned,
          installment_number: loan.installments_paid_count + 1,
          period_payday: run.payday_date,
          payroll_run_id: run.id,
          recorded_by_id: user && user.id
        })
        |> Repo.insert()

      Hris.Loans.record_entered_run!(loan, run, user)
    end)

    affected_employee_ids =
      (Enum.map(kept, & &1.loan.employee_id) ++ Enum.map(due, & &1.employee_id))
      |> Enum.uniq()

    Enum.each(affected_employee_ids, &enforce_loan_cap!(run, &1, user))

    capped =
      run.id
      |> waiting_loan_repayments()
      |> Enum.count(& &1.capped)

    %{created: length(due), capped: capped}
  end

  # Tegakkan batas 50% Pasal 65 untuk satu karyawan di run
  # draf: cicilan kasbon menyusut sampai ruang batas sesudah
  # potongan Pasal 63 non-kasbon, selisih bergeser. Ruang 0 =
  # baris penyesuaian ditarik, cicilan tetap menunggu ber-
  # peringatan. Slip dihitung ulang bila nominal/peringatan
  # berubah. Potongan non-kasbon saja > batas tidak diubah
  # sistem — pengajuan run yang memblokirnya (HR perbaiki).
  defp enforce_loan_cap!(%Run{} = run, employee_id, user) do
    payslip = Repo.get_by(Payslip, payroll_run_id: run.id, employee_id: employee_id)
    repayments = waiting_loan_repayments(run.id, employee_id)

    if is_nil(payslip) or repayments == [] do
      :ok
    else
      adjustments = list_adjustments_for(run.id, employee_id)
      limit = div(pasal65_base(payslip, adjustments), 2)

      non_loan_total =
        adjustments
        |> Enum.filter(&(Adjustment.pasal63?(&1) and &1.category != "cicilan_kasbon"))
        |> Enum.map(& &1.amount)
        |> Enum.sum()

      room = max(limit - non_loan_total, 0)

      {_room, changed?} =
        Enum.reduce(repayments, {room, false}, fn repayment, {room, changed?} ->
          planned = repayment.planned_amount || repayment.amount
          allowed = min(planned, room)
          capped? = allowed < planned
          shortfall = planned - allowed

          repayment_changed? =
            repayment.amount != allowed or repayment.capped != capped? or
              repayment.cap_shortfall != shortfall

          repayment =
            if repayment_changed? do
              {:ok, updated} =
                repayment
                |> Hris.Loans.Repayment.changeset(%{
                  amount: allowed,
                  capped: capped?,
                  cap_shortfall: shortfall
                })
                |> Repo.update()

              updated
            else
              repayment
            end

          adjustment_changed? =
            sync_loan_adjustment!(run, repayment, allowed, capped?, user)

          {room - allowed, changed? or repayment_changed? or adjustment_changed?}
        end)

      warning_wanted? = Enum.any?(waiting_loan_repayments(run.id, employee_id), & &1.capped)

      warning_present? =
        Enum.any?(payslip.warnings || [], &String.contains?(&1, "cicilan dikurangi batas 50%"))

      if changed? or warning_wanted? != warning_present? do
        apply_adjustments_to_payslip!(run, employee_id, user)
      end

      :ok
    end
  end

  # Baris penyesuaian cicilan mengikuti nominal sesudah batas:
  # dibuat/diubah nominalnya, atau ditarik bila ruang batas 0.
  defp sync_loan_adjustment!(run, repayment, allowed, capped?, user) do
    loan = repayment.loan
    existing = Repo.get_by(Adjustment, loan_repayment_id: repayment.id)

    label =
      "Cicilan kasbon (ke-#{repayment.installment_number} dari #{Hris.Loans.Loan.final_tenor(loan)})"

    reason =
      "Otomatis cicilan kasbon ke-#{repayment.installment_number} dari " <>
        "#{Hris.Loans.Loan.final_tenor(loan)}; pengurang tidak kena pajak" <>
        if(capped?,
          do:
            "; cicilan dikurangi batas 50% PP 36/2021 Pasal 65, selisih bergeser " <>
              "ke periode berikutnya [konfirmasi ahli: definisi pembayaran upah]",
          else: ""
        )

    cond do
      allowed == 0 and existing ->
        Repo.delete!(existing)
        true

      allowed == 0 ->
        false

      is_nil(existing) ->
        {:ok, adjustment} =
          %Adjustment{}
          |> Adjustment.changeset(%{
            payroll_run_id: run.id,
            employee_id: loan.employee_id,
            label: label,
            category: "cicilan_kasbon",
            kind: "pengurang",
            amount: allowed,
            taxable: false,
            pasal63: true,
            reason: reason,
            loan_repayment_id: repayment.id,
            created_by_id: user && user.id,
            updated_by_id: user && user.id
          })
          |> Repo.insert()

        insert_adjustment_history!(
          adjustment,
          "dibuat",
          adjustment_detail(adjustment),
          reason,
          user
        )

        true

      existing.amount != allowed or existing.label != label or existing.reason != reason ->
        old_detail = adjustment_detail(existing)

        {:ok, adjustment} =
          existing
          |> Adjustment.changeset(%{
            amount: allowed,
            label: label,
            reason: reason,
            updated_by_id: user && user.id
          })
          |> Repo.update()

        insert_adjustment_history!(
          adjustment,
          "diubah",
          "#{old_detail} -> #{adjustment_detail(adjustment)}",
          reason,
          user
        )

        true

      true ->
        false
    end
  end

  # Lepas cicilan dari run: baris penyesuaian ditarik, cicilan
  # kembali menunggu run berikutnya (sisa tidak berubah).
  defp release_loan_installment!(repayment, run, user, reason) do
    if adjustment = Repo.get_by(Adjustment, loan_repayment_id: repayment.id) do
      Repo.delete!(adjustment)
    end

    {:ok, _released} =
      repayment
      |> Hris.Loans.Repayment.changeset(%{status: "dilepas", payroll_run_id: nil})
      |> Repo.update()

    Hris.Loans.record_released_from_run!(repayment.loan, run, user, reason)
    :ok
  end

  # Saat run terbit: cicilan ber-slip terpotong (sisa berkurang
  # di Hris.Loans.settle_installment!/3); tanpa slip dilepas.
  defp settle_loan_installments!(%Run{} = run, payslips, user) do
    payslip_employee_ids = MapSet.new(payslips, & &1.employee_id)

    Enum.each(waiting_loan_repayments(run.id), fn repayment ->
      if MapSet.member?(payslip_employee_ids, repayment.loan.employee_id) do
        {:ok, settled} =
          repayment
          |> Hris.Loans.Repayment.changeset(%{
            status: "terbit",
            paid_on: run.payday_date,
            method: "potong slip gaji"
          })
          |> Repo.update()

        Hris.Loans.settle_installment!(settled, run, user)
      else
        release_loan_installment!(
          repayment,
          run,
          user,
          "Karyawan tanpa slip di run terbit ini"
        )
      end
    end)

    :ok
  end

  @doc """
  Hapus run draf (FR-24/25: run batal/hapus -> klaim
  reimbursement + cicilan kasbon kembali menunggu run
  berikutnya). Hanya draf +
  `payroll.manage`; slip/penyesuaian/pengecualian ikut cascade.
  Run yang sudah diajukan/disetujui/terbit tidak bisa dihapus.
  """
  def delete_draft_run(%Run{} = run, user) do
    cond do
      user && not Hris.Authorization.can?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status != "draft" ->
        {:error, :not_draft}

      true ->
        Repo.transaction(fn ->
          claims =
            Repo.all(
              from a in Adjustment,
                join: c in Hris.Reimbursements.Claim,
                on: c.id == a.reimbursement_claim_id,
                where: a.payroll_run_id == ^run.id,
                select: c
            )

          Enum.each(claims, fn claim ->
            Hris.Reimbursements.record_released_from_run!(
              claim,
              run,
              user,
              "Run draf dihapus"
            )
          end)

          Enum.each(waiting_loan_repayments(run.id), fn repayment ->
            release_loan_installment!(repayment, run, user, "Run draf dihapus")
          end)

          {:ok, _deleted} = Repo.delete(run)
          run
        end)
    end
  end

  ## Pengecualian karyawan tanpa slip (Sprint 22 §3.3/OI-68)

  def list_run_exclusions(%Run{} = run) do
    Repo.all(
      from x in RunExclusion,
        where: x.payroll_run_id == ^run.id,
        order_by: [asc: x.id],
        preload: [:employee, :created_by]
    )
  end

  @doc """
  Catat keputusan beralasan melewatkan karyawan tanpa slip
  pada run draf. FR-25: cicilan kasbon karyawan itu di run ini
  dilepas kembali menunggu run berikutnya.
  """
  def add_run_exclusion(%Run{} = run, employee_id, reason, user) do
    with :ok <- ensure_run_editable(run, user) do
      Repo.transaction(fn ->
        exclusion =
          case %RunExclusion{}
               |> RunExclusion.changeset(%{
                 payroll_run_id: run.id,
                 employee_id: parse_employee_id(employee_id),
                 reason: reason,
                 created_by_id: user && user.id
               })
               |> Repo.insert() do
            {:ok, exclusion} -> exclusion
            {:error, changeset} -> Repo.rollback(changeset)
          end

        run.id
        |> waiting_loan_repayments(exclusion.employee_id)
        |> Enum.each(fn repayment ->
          release_loan_installment!(
            repayment,
            run,
            user,
            "Karyawan dikecualikan beralasan dari run ini"
          )
        end)

        if exclusion.employee_id do
          apply_adjustments_to_payslip!(run, exclusion.employee_id, user)
        end

        exclusion
      end)
    end
  end

  def remove_run_exclusion(%RunExclusion{} = exclusion, user) do
    run = Repo.get!(Run, exclusion.payroll_run_id)

    with :ok <- ensure_run_editable(run, user) do
      Repo.delete(exclusion)
    end
  end

  defp parse_employee_id(id) when is_integer(id), do: id

  defp parse_employee_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_employee_id(_id), do: nil

  ## Maker-checker (Sprint 22 FR-20 §3)

  @doc "Maker run: pembuat atau penyunting angka terakhir (§3.2)."
  def maker_ids(%Run{} = run) do
    [run.created_by_id, run.last_edited_by_id] |> Enum.reject(&is_nil/1) |> Enum.uniq()
  end

  def maker?(%Run{} = run, %{id: user_id}), do: user_id in maker_ids(run)
  def maker?(_run, _user), do: false

  @doc "Snapshot total run untuk pemeriksa/persetujuan (kunci string, jsonb)."
  def run_totals(%Run{} = run) do
    payslips = Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id)

    %{
      "payslip_count" => length(payslips),
      "gross" => sum_field(payslips, :gross_amount),
      "bpjs_employee" => sum_field(payslips, :bpjs_employee_total),
      "bpjs_employer" => sum_field(payslips, :bpjs_employer_total),
      "pph21" => sum_field(payslips, :pph21_amount),
      "overtime" => sum_field(payslips, :overtime_amount),
      "adjustment_add" => sum_field(payslips, :adjustment_add_total),
      "adjustment_deduct" => sum_field(payslips, :adjustment_deduct_total),
      "net" => sum_field(payslips, :net_amount),
      "incomplete_count" => Enum.count(payslips, & &1.incomplete)
    }
  end

  defp sum_field(payslips, field), do: payslips |> Enum.map(&Map.fetch!(&1, field)) |> Enum.sum()

  @doc "Run terbit sebelumnya (payday lebih awal) untuk perbandingan pemeriksa."
  def previous_published_run(%Run{} = run) do
    Repo.one(
      from r in Run,
        where: r.status == "published" and r.payday_date < ^run.payday_date,
        order_by: [desc: r.payday_date],
        limit: 1
    )
  end

  @doc """
  Perbandingan total run ini vs run terbit sebelumnya (§3.3):
  selisih rupiah + persen per total dan karyawan dengan perubahan
  bersih terbesar. Tanpa ambang karangan.
  """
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
      employee_changes: employee_net_changes(run, previous_run)
    }
  end

  defp employee_net_changes(_run, nil), do: []

  defp employee_net_changes(run, previous_run) do
    current =
      Repo.all(
        from p in Payslip,
          where: p.payroll_run_id == ^run.id,
          preload: [:employee]
      )

    previous_by_employee =
      Repo.all(from p in Payslip, where: p.payroll_run_id == ^previous_run.id)
      |> Map.new(&{&1.employee_id, &1.net_amount})

    current
    |> Enum.map(fn payslip ->
      old = Map.get(previous_by_employee, payslip.employee_id)

      %{
        employee: payslip.employee,
        old_net: old,
        new_net: payslip.net_amount,
        diff: old && payslip.net_amount - old
      }
    end)
    |> Enum.reject(&(&1.diff in [nil, 0]))
    |> Enum.sort_by(&abs(&1.diff), :desc)
  end

  @doc "Riwayat persetujuan run, kronologis."
  def list_run_approvals(%Run{} = run) do
    Repo.all(
      from a in RunApproval,
        where: a.payroll_run_id == ^run.id,
        order_by: [asc: a.inserted_at, asc: a.id],
        preload: [:actor]
    )
  end

  defp insert_approval!(run, event, user, reason, totals) do
    {:ok, approval} =
      %RunApproval{}
      |> RunApproval.changeset(%{
        payroll_run_id: run.id,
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

  # Slip yang potongan Pasal 63-nya lewat 50% Pasal 65:
  # non-kasbon saja lewat (HR perbaiki penyesuaian) atau total
  # lewat (cicilan belum menyusut, generate ulang). Run tidak
  # bisa diajukan dalam keadaan ini.
  defp pasal63_over_limit_entries(%Run{} = run) do
    run
    |> pasal63_report()
    |> Enum.filter(& &1.over?)
  end

  @doc """
  Ajukan run draf untuk persetujuan (gate `payroll.manage`).
  Syarat: ada slip, tidak ada slip incomplete, karyawan aktif
  tanpa slip sudah diputuskan beralasan, tidak ada penyesuaian
  tanpa slip, THR/reimbursement/kasbon jatuh tempo sudah masuk,
  potongan Pasal 63 tidak lewat batas 50% Pasal 65. Sesudah
  diajukan run terkunci edit.
  """
  def submit_run(%Run{} = run, user) do
    payslips = Repo.all(from p in Payslip, where: p.payroll_run_id == ^run.id)
    excluded_ids = run |> list_run_exclusions() |> Enum.map(& &1.employee_id)

    undecided_missing =
      run
      |> missing_config_employees()
      |> Enum.reject(&(&1.employee.id in excluded_ids))

    cond do
      user && not Hris.Authorization.can?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status == "published" ->
        {:error, :published}

      run.status != "draft" ->
        {:error, :locked}

      payslips == [] ->
        {:error, :no_payslips}

      Enum.any?(payslips, & &1.incomplete) ->
        {:error, :incomplete_payslips}

      undecided_missing != [] ->
        {:error, {:missing_config_employees, undecided_missing}}

      adjustments_without_slip(run) != [] ->
        {:error, :adjustments_without_slip}

      thr_pending_for_run(run) != [] ->
        {:error, {:thr_not_included, thr_pending_for_run(run)}}

      reimbursement_pending_for_run(run) != [] ->
        {:error, {:reimbursement_not_included, reimbursement_pending_for_run(run)}}

      loan_pending_for_run(run) != [] ->
        {:error, {:loan_not_included, loan_pending_for_run(run)}}

      pasal63_over_limit_entries(run) != [] ->
        {:error, {:pasal63_over_limit, pasal63_over_limit_entries(run)}}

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
            _ = Events.payroll_run_submitted(submitted, user && user.id)
            {:ok, submitted}
          end
        end)
    end
  end

  @doc "Tarik pengajuan kembali ke draf (alasan opsional, tercatat)."
  def withdraw_run(%Run{} = run, user, reason \\ nil) do
    cond do
      user && not Hris.Authorization.can?(user, "payroll.manage") ->
        {:error, :unauthorized}

      run.status != "menunggu_persetujuan" ->
        {:error, :not_submitted}

      true ->
        Repo.transaction(fn ->
          {:ok, withdrawn} =
            run
            |> Run.changeset(%{
              status: "draft",
              submitted_by_id: nil,
              submitted_at: nil
            })
            |> Repo.update()

          insert_approval!(withdrawn, "ditarik", user, reason, run_totals(withdrawn))
          withdrawn
        end)
    end
  end

  @doc """
  Setujui run menunggu persetujuan (gate `payroll.approve`).
  Maker (pembuat/penyunting terakhir) tidak bisa menyetujui
  sendiri — termasuk System Admin. Snapshot total tersimpan.
  """
  def approve_run(%Run{} = run, user) do
    cond do
      user && not Hris.Authorization.can?(user, "payroll.approve") ->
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
            _ = Events.payroll_run_approved(approved, user && user.id)
            {:ok, approved}
          end
        end)
    end
  end

  @doc "Tolak run beralasan wajib: kembali draf, riwayat tetap terbaca."
  def reject_run(%Run{} = run, user, reason) do
    cond do
      user && not Hris.Authorization.can?(user, "payroll.approve") ->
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
            insert_approval!(rejected, "ditolak", user, String.trim(reason), run_totals(rejected))
            _ = Events.payroll_run_rejected(rejected, user && user.id, String.trim(reason))
            {:ok, rejected}
          end
        end)
    end
  end

  ## Kelengkapan pajak: konfirmasi nol + impor CSV (Sprint 22 §6)

  @doc """
  Konfirmasi saldo awal nol massal beralasan (§6.2) untuk karyawan
  kelompok saldo belum dikonfirmasi yang saldonya memang nol.
  Tercatat per karyawan di riwayat profil. Yang bersaldo bukan
  nol / tanpa profil dilewati terhitung.
  """
  def confirm_opening_zero(employee_ids, tax_year, user, reason) do
    cond do
      user && not can_tax?(user) ->
        {:error, :unauthorized}

      blank?(reason) ->
        {:error, :reason_required}

      true ->
        results =
          Enum.map(employee_ids, fn employee_id ->
            employee_id = parse_employee_id(employee_id)
            profile = employee_id && get_tax_profile(employee_id, tax_year)

            cond do
              is_nil(profile) ->
                {:skipped, employee_id, "belum ada profil pajak"}

              TaxProfile.opening_confirmed?(profile) ->
                {:skipped, employee_id, "sudah terkonfirmasi"}

              TaxProfile.opening_recorded?(profile) ->
                {:skipped, employee_id, "saldo awal bukan nol, periksa satu-satu"}

              true ->
                Repo.transaction(fn ->
                  {:ok, saved} =
                    profile
                    |> Ecto.Changeset.change(%{
                      opening_confirmed_at: DateTime.utc_now(:second),
                      opening_confirmed_by_id: user && user.id
                    })
                    |> Repo.update()

                  {:ok, _} =
                    %TaxProfileHistory{}
                    |> TaxProfileHistory.changeset(%{
                      tax_profile_id: saved.id,
                      actor_id: user && user.id,
                      action: "saldo_awal_dikonfirmasi_nol",
                      detail: "Saldo awal terkonfirmasi nol (massal)",
                      reason: String.trim(reason)
                    })
                    |> Repo.insert()

                  saved
                end)

                {:confirmed, employee_id, nil}
            end
          end)

        {:ok,
         %{
           confirmed: for({:confirmed, id, _} <- results, do: id),
           skipped:
             for(
               {:skipped, id, message} <- results,
               do: %{employee_id: id, message: message}
             )
         }}
    end
  end

  @tax_import_headers ~w(employee_code tax_year ptkp_status tax_class npwp_status
                         opening_gross opening_pph21 opening_employee_contributions
                         opening_months opening_zakat annual_zakat opening_source)
  @tax_import_required ~w(employee_code tax_year ptkp_status)
  @tax_opening_headers ~w(opening_gross opening_pph21 opening_employee_contributions
                          opening_months opening_zakat)

  def tax_import_headers, do: @tax_import_headers
  def tax_import_template_csv, do: Enum.join(@tax_import_headers, ",") <> "\r\n"

  @doc """
  Pratinjau dry-run impor CSV profil pajak + saldo awal (§6.2),
  pola impor karyawan Sprint 8: tanpa menulis, laporan
  valid/duplikat/error per baris. Kolom tak dikenal/header ganda
  menolak seluruh berkas — termasuk kolom nomor NPWP/NIK yang
  memang tidak disimpan sistem.
  """
  def preview_tax_import(content) when is_binary(content) do
    with {:ok, records} <- Hris.Employees.Import.parse_csv(content),
         {:ok, headers, data_records} <- split_tax_header(records) do
      rows = assess_tax_rows(headers, data_records)

      {:ok,
       %{
         headers: headers,
         opening_columns_present?: Enum.any?(headers, &(&1 in @tax_opening_headers)),
         total: length(rows),
         valid_count: Enum.count(rows, &(&1.status == :valid)),
         duplicate_count: Enum.count(rows, &(&1.status == :duplicate)),
         error_count: Enum.count(rows, &(&1.status == :error)),
         rows: rows
       }}
    end
  end

  defp split_tax_header([]), do: {:error, ["berkas kosong"]}

  defp split_tax_header([header_record | data_records]) do
    headers =
      Enum.map(header_record.values, fn value ->
        value |> String.trim() |> String.downcase()
      end)

    unknown = headers -- @tax_import_headers
    duplicates = headers -- Enum.uniq(headers)
    missing = @tax_import_required -- headers

    cond do
      unknown != [] ->
        {:error,
         [
           "kolom tidak dikenal: #{Enum.join(unknown, ", ")} " <>
             "(nomor NPWP/NIK memang tidak disimpan sistem; hanya statusnya)"
         ]}

      duplicates != [] ->
        {:error, ["header ganda: #{Enum.join(Enum.uniq(duplicates), ", ")}"]}

      missing != [] ->
        {:error, ["kolom wajib belum ada: #{Enum.join(missing, ", ")}"]}

      true ->
        data_records =
          Enum.reject(data_records, fn record ->
            Enum.all?(record.values, &(String.trim(&1) == ""))
          end)

        {:ok, headers, data_records}
    end
  end

  defp assess_tax_rows(headers, data_records) do
    employees_by_code =
      Repo.all(Employee) |> Map.new(&{&1.employee_code, &1})

    {rows, _seen} =
      Enum.map_reduce(data_records, MapSet.new(), fn record, seen ->
        row = assess_tax_row(record, headers, employees_by_code, seen)
        key = {row.employee_code, row.tax_year}
        {row, MapSet.put(seen, key)}
      end)

    rows
  end

  defp assess_tax_row(record, headers, employees_by_code, seen) do
    fields =
      headers
      |> Enum.zip(record.values ++ List.duplicate("", length(headers)))
      |> Map.new(fn {header, value} -> {header, String.trim(value)} end)

    base = %{
      row_number: record.row_number,
      employee_code: fields["employee_code"],
      tax_year: nil,
      status: :error,
      errors: [],
      notes: [],
      attrs: %{},
      employee: nil
    }

    if length(record.values) > length(headers) do
      %{base | errors: ["jumlah kolom melebihi jumlah header"]}
    else
      employee = employees_by_code[fields["employee_code"]]
      {tax_year, year_error} = parse_tax_int(fields["tax_year"], "tax_year", required: true)
      ptkp = normalize_ptkp(fields["ptkp_status"])
      {tax_class, class_note, class_error} = parse_tax_class(fields["tax_class"], employee)
      {npwp_status, npwp_error} = parse_npwp_status(fields["npwp_status"])

      {amounts, amount_errors} =
        Enum.reduce(
          @tax_opening_headers ++ ["annual_zakat"],
          {%{}, []},
          fn header, {amounts, errors} ->
            case parse_tax_int(fields[header], header, required: false) do
              {nil, nil} -> {amounts, errors}
              {value, nil} -> {Map.put(amounts, header, value), errors}
              {_value, error} -> {amounts, errors ++ [error]}
            end
          end
        )

      errors =
        []
        |> add_error_if(is_nil(employee), "employee_code tidak ditemukan")
        |> add_error(year_error)
        |> add_error_if(
          ptkp not in Tax.ptkp_statuses(),
          "ptkp_status tidak valid (tk0..tk3/k0..k3)"
        )
        |> add_error(class_error)
        |> add_error(npwp_error)
        |> Kernel.++(amount_errors)
        |> add_error_if(
          (amounts["opening_months"] || 0) > 12,
          "opening_months harus 0-12"
        )

      attrs =
        %{
          "tax_year" => tax_year,
          "ptkp_status" => ptkp,
          "tax_class" => tax_class,
          "opening_source" => blank_to_nil(fields["opening_source"])
        }
        |> Map.merge(amounts)
        |> then(fn attrs ->
          if npwp_status, do: Map.put(attrs, "npwp_status", npwp_status), else: attrs
        end)

      duplicate? =
        employee && tax_year &&
          (MapSet.member?(seen, {fields["employee_code"], tax_year}) or
             get_tax_profile(employee.id, tax_year) != nil)

      status =
        cond do
          errors != [] -> :error
          duplicate? -> :duplicate
          true -> :valid
        end

      %{
        base
        | tax_year: tax_year,
          status: status,
          errors: errors,
          notes: List.wrap(class_note),
          attrs: attrs,
          employee: employee
      }
    end
  end

  defp add_error(errors, nil), do: errors
  defp add_error(errors, error), do: errors ++ [error]
  defp add_error_if(errors, true, error), do: errors ++ [error]
  defp add_error_if(errors, false, _error), do: errors

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  defp normalize_ptkp(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.downcase()
    |> String.replace("/", "")
  end

  defp parse_tax_class(value, employee) do
    case value |> to_string() |> String.trim() |> String.downcase() do
      "" ->
        suggested = employee && Tax.suggested_tax_class(employee.status)

        {suggested,
         suggested &&
           "tax_class kosong: diusulkan #{Tax.tax_class_label(suggested)} dari status HR, konfirmasi lewat mode update",
         nil}

      class when class in ~w(pegawai_tetap tidak_tetap_bulanan tidak_tetap_harian) ->
        {class, nil, nil}

      _other ->
        {nil, nil, "tax_class tidak valid"}
    end
  end

  defp parse_npwp_status(value) do
    case value |> to_string() |> String.trim() |> String.downcase() do
      "" -> {nil, nil}
      status when status in ~w(valid tidak_ada belum_dicek) -> {status, nil}
      _other -> {nil, "npwp_status tidak valid (valid/tidak_ada/belum_dicek)"}
    end
  end

  defp parse_tax_int(value, _header, required: false) when value in [nil, ""], do: {nil, nil}

  defp parse_tax_int(value, header, _opts) do
    case Integer.parse(String.trim(to_string(value))) do
      {parsed, ""} when parsed >= 0 -> {parsed, nil}
      _ -> {nil, "#{header} harus bilangan bulat >= 0"}
    end
  end

  @doc """
  Impor sungguhan profil pajak + saldo awal: satu alasan batch
  wajib, mode duplikat `skip`/`update`, hasil per baris. Baris
  yang profilnya sudah ada slip terbit tahun itu dilaporkan gagal
  (tidak menimpa diam-diam). Kolom saldo awal hadir = saldo
  terkonfirmasi (termasuk nol eksplisit).
  """
  def import_tax_profiles(content, duplicate_mode, user, reason) do
    cond do
      user && not can_tax?(user) ->
        {:error, :unauthorized}

      blank?(reason) ->
        {:error, :reason_required}

      duplicate_mode not in [:skip, :update, "skip", "update"] ->
        {:error, :invalid_mode}

      true ->
        mode = if duplicate_mode in [:update, "update"], do: :update, else: :skip

        with {:ok, preview} <- preview_tax_import(content) do
          outcomes =
            Enum.map(preview.rows, fn row ->
              import_tax_row(row, mode, user, String.trim(reason), preview)
            end)

          {:ok,
           %{
             created: Enum.count(outcomes, &(&1.outcome == :created)),
             updated: Enum.count(outcomes, &(&1.outcome == :updated)),
             skipped: Enum.count(outcomes, &(&1.outcome == :skipped)),
             failed: Enum.count(outcomes, &(&1.outcome == :failed)),
             rows: outcomes
           }}
        end
    end
  end

  defp import_tax_row(%{status: :error} = row, _mode, _user, _reason, _preview) do
    tax_outcome(row, :failed, row.errors)
  end

  defp import_tax_row(%{status: :duplicate} = row, :skip, _user, _reason, _preview) do
    tax_outcome(row, :skipped, ["profil sudah ada, mode skip"])
  end

  defp import_tax_row(row, _mode, user, reason, preview) do
    employee = row.employee
    existing = get_tax_profile(employee.id, row.tax_year)

    cond do
      existing && published_slip_in_year?(employee.id, row.tax_year) ->
        tax_outcome(row, :failed, [
          "sudah ada slip terbit tahun ini; profil terkunci koreksi beralasan, ubah satu-satu di halaman karyawan"
        ])

      true ->
        attrs =
          row.attrs
          |> Map.put_new("npwp_status", (existing && existing.npwp_status) || "belum_dicek")
          |> Map.reject(fn {_key, value} -> is_nil(value) end)

        case upsert_tax_profile(employee, attrs, user, reason,
               confirm_opening: preview.opening_columns_present?
             ) do
          {:ok, _profile} ->
            tax_outcome(row, if(existing, do: :updated, else: :created), row.notes)

          {:error, :unauthorized} ->
            tax_outcome(row, :failed, ["tidak berizin payroll.tax"])

          {:error, other} ->
            tax_outcome(row, :failed, ["gagal: #{inspect(other)}"])
        end
    end
  end

  defp tax_outcome(row, outcome, messages) do
    %{
      row_number: row.row_number,
      employee_code: row.employee_code,
      tax_year: row.tax_year,
      outcome: outcome,
      messages: messages
    }
  end

  @doc """
  Ringkasan kelengkapan pajak terjadwal (§6.3) ke pemegang
  `payroll.tax`: hitungan per kelompok tanpa nama di email,
  dedupe per bulan + komposisi hitungan. Berhenti sendiri saat
  lengkap.
  """
  def send_tax_completeness_summary(today) do
    completeness = tax_completeness(today.year)

    counts = %{
      missing_profile: length(completeness.missing_profile),
      opening_unconfirmed: length(completeness.opening_unconfirmed),
      npwp_unchecked: length(completeness.npwp_unchecked)
    }

    if counts.missing_profile + counts.opening_unconfirmed + counts.npwp_unchecked == 0 do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      body =
        "Kelengkapan data pajak #{today.year}: #{counts.missing_profile} karyawan " <>
          "belum ada profil, #{counts.opening_unconfirmed} saldo awal belum " <>
          "dikonfirmasi, #{counts.npwp_unchecked} status NPWP/NIK belum dicek. " <>
          "Buka panel kelengkapan pajak di halaman Penggajian (impor CSV / " <>
          "konfirmasi saldo awal nol massal tersedia)."

      month = Calendar.strftime(today, "%Y-%m")

      Events.notify_permission_holders("payroll.tax", %{
        event_type: "tax_completeness_summary",
        category: "pengingat",
        title: "Ringkasan kelengkapan data pajak",
        body: body,
        email_body: body,
        path: "/hr/penggajian",
        entity_type: nil,
        entity_id: nil,
        dedupe_key:
          "tax_completeness:#{month}:#{counts.missing_profile}-" <>
            "#{counts.opening_unconfirmed}-#{counts.npwp_unchecked}"
      })
    end
  end

  @doc """
  Data panel dashboard payroll (§11): tarif kosong terdampak
  periode berjalan, kelengkapan pajak ringkas, run menunggu
  persetujuan. Gate permission di pemanggil.
  """
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    period = period_for_payday(today.year, today.month)
    completeness = tax_completeness(today.year)

    %{
      rates: current_overtime_rates(),
      impact: overtime_impact(period.period_start, period.period_end),
      tax_counts: %{
        missing_profile: length(completeness.missing_profile),
        opening_unconfirmed: length(completeness.opening_unconfirmed),
        npwp_unchecked: length(completeness.npwp_unchecked),
        npwp_missing: length(completeness.npwp_missing),
        thr_missing_profile: length(completeness.thr_missing_profile)
      },
      pending_approval_runs:
        Repo.all(
          from r in Run,
            where: r.status == "menunggu_persetujuan",
            order_by: [asc: r.payday_date]
        )
    }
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

    sums = adjustment_sums(run.id, employee.id)

    gross =
      basic + allowance + meal + transport + daily_wage_amount + overtime_amount + sums.add

    # Sprint 19 §5.1: bruto pajak memuat iuran perusahaan
    # JKK/JKM/Kesehatan; JHT/JP perusahaan tidak. Sprint 22 §5.1:
    # penyesuaian kena pajak saja yang masuk bruto pajak; dasar
    # BPJS tidak berubah oleh penyesuaian.
    tax_gross =
      gross - (sums.add - sums.taxable_add) + sums.taxable_deduct +
        bpjs.bpjs_jkk_employer + bpjs.bpjs_jkm_employer + bpjs.bpjs_kesehatan_employer

    profile = get_tax_profile(employee.id, run.payday_date.year)

    final_period? =
      match?(%TaxProfile{tax_class: "pegawai_tetap"}, profile) and
        run.payday_date.month == 12

    current_contributions = bpjs.bpjs_jht_employee + bpjs.bpjs_jp_employee

    {tax_attrs, tax_warnings, tax_incomplete?} =
      compute_tax(run, employee, profile, tax_gross, current_contributions, final_period?, cfg)

    # FR-21 §3.1: slip karyawan cuti khusus di periode ini diberi
    # peringatan periksa komponen harian (OI-74 belum diputuskan),
    # bukan diam-diam salah. Tidak mengubah angka apa pun.
    special_leave_warning =
      Hris.Leave.special_leave_payroll_warning(employee.id, run.period_start, run.period_end)

    # FR-22 §4.4: penanda koreksi masa pajak THR tampil di slip.
    thr_warnings =
      run.id
      |> list_adjustments_for(employee.id)
      |> Enum.filter(&(&1.thr_payslip_id && &1.thr_tax_correction))
      |> Enum.map(fn adjustment ->
        "#{adjustment.label} masuk bruto bulan ini sebagai koreksi masa pajak " <>
          "(payroll bulan pembayaran THR terbit/terkunci lebih dulu) — " <>
          "konfirmasi konsultan pajak"
      end)

    warnings =
      overtime_warnings ++
        bpjs_warnings ++
        tax_warnings ++
        List.wrap(special_leave_warning) ++
        thr_warnings ++ loan_cap_warnings(run.id, employee.id)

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
      adjustment_add_total: sums.add,
      adjustment_deduct_total: sums.deduct,
      bpjs_wage_base: wage_base,
      pph21_amount: tax_attrs.pph21_calculated || 0,
      net_amount:
        gross - sums.deduct - bpjs.bpjs_employee_total - (tax_attrs.pph21_calculated || 0),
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
    "masa terakhir berubah sesudah override",
    # Peringatan batas 50% kasbon dihitung ulang dari keadaan
    # cicilan kini, bukan dipertahankan basi (FR-25).
    "cicilan dikurangi batas 50%"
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
