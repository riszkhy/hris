defmodule Hris.PayrollTest do
  use Hris.DataCase

  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [attendance_days_fixture: 2, hr_user_and_employee: 0]
  import Hris.PayrollFixtures

  alias Hris.Payroll
  alias Hris.Payroll.Workers.CutoffReminder

  # Periode gajian 25 Nov 2026: cut-off 21 Okt – 20 Nov 2026.
  defp create_run!(user \\ nil) do
    {:ok, run} = Payroll.create_run(2026, 11, user)
    run
  end

  defp payslip_for(run, employee) do
    Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))
  end

  describe "periode cut-off" do
    test "gajian 25 Nov dihitung 21 Okt – 20 Nov; Januari menyeberang tahun" do
      assert Payroll.period_for_payday(2026, 11) == %{
               period_start: ~D[2026-10-21],
               period_end: ~D[2026-11-20],
               payday_date: ~D[2026-11-25]
             }

      assert Payroll.period_for_payday(2027, 1).period_start == ~D[2026-12-21]
    end

    test "batas cut-off inklusif di kedua ujung" do
      run = create_run!()
      assert Payroll.in_period?(run, ~D[2026-10-21])
      assert Payroll.in_period?(run, ~D[2026-11-20])
      refute Payroll.in_period?(run, ~D[2026-10-20])
      refute Payroll.in_period?(run, ~D[2026-11-21])
    end
  end

  describe "UAT-08: hitungan slip terverifikasi manual (angka uji)" do
    test "pokok+tunjangan+makan/transport per hari hadir+lembur disetujui−BPJS" do
      put_overtime_config(rate_per_hour: 25_000)
      employee = employee_fixture(%{name: "Karyawan UAT"})
      salary_config_fixture(employee)

      # 20 hari hadir dalam cut-off + 1 di luar cut-off (tidak terhitung).
      attendance_days_fixture(
        employee,
        Enum.map(21..31, &Date.new!(2026, 10, &1)) ++ Enum.map(1..9, &Date.new!(2026, 11, &1))
      )

      attendance_days_fixture(employee, [~D[2026-11-21]])

      # Lembur disetujui 14 jam dalam cut-off; di luar cut-off dan yang
      # belum disetujui tidak terhitung.
      for day <- 2..8 do
        approved_overtime_fixture(employee, Date.new!(2026, 11, day), ~T[16:00:00], ~T[18:00:00])
      end

      approved_overtime_fixture(employee, ~D[2026-11-21], ~T[16:00:00], ~T[18:00:00])

      approved_overtime_fixture(employee, ~D[2026-11-10], ~T[16:00:00], ~T[18:00:00],
        status: "menunggu_hr"
      )

      run = create_run!()

      assert {:ok, %{generated: 1, incomplete: 0, missing: []}} =
               Payroll.generate_payslips(run, nil)

      slip = payslip_for(run, employee)
      assert slip.attendance_days == 20
      assert slip.basic_salary == 4_300_000
      assert slip.allowance == 450_000
      assert slip.meal_amount == 500_000
      assert slip.transport_amount == 400_000
      assert slip.overtime_minutes == 14 * 60
      assert slip.overtime_amount == 350_000
      assert slip.gross_amount == 6_000_000

      # Dasar BPJS pokok+tunjangan 4.750.000.
      assert slip.bpjs_wage_base == 4_750_000
      assert slip.bpjs_kesehatan_employee == 47_500
      assert slip.bpjs_kesehatan_employer == 190_000
      assert slip.bpjs_jht_employee == 95_000
      assert slip.bpjs_jht_employer == 175_750
      assert slip.bpjs_jp_employee == 47_500
      assert slip.bpjs_jp_employer == 95_000
      assert slip.bpjs_jkk_employer == 11_400
      assert slip.bpjs_jkm_employer == 14_250
      assert slip.bpjs_employee_total == 190_000
      assert slip.bpjs_employer_total == 486_400
      # Sprint 19: bruto pajak 6.000.000 + JKK 11.400 + JKM 14.250
      # + Kesehatan perusahaan 190.000 = 6.215.650; TK/0 kategori A
      # lapisan >5.950.000-6.300.000 tarif 0,75% = 46.617.
      assert slip.tax_gross_amount == 6_215_650
      assert slip.pph21_method == "ter_bulanan"
      assert slip.ter_category == "A"
      assert slip.ter_rate_bp == 75
      assert slip.pph21_calculated == 46_617
      assert slip.pph21_amount == 46_617
      assert slip.net_amount == 5_810_000 - 46_617
      refute slip.incomplete
    end
  end

  describe "konfigurasi gaji belum lengkap" do
    test "karyawan tanpa konfigurasi tidak dibuatkan slip dan dilaporkan" do
      employee = employee_fixture(%{name: "Belum Diisi"})
      run = create_run!()

      assert {:ok, %{generated: 0, missing: [entry]}} = Payroll.generate_payslips(run, nil)
      assert entry.employee.id == employee.id
      assert Payroll.missing_config_employees(run) |> hd() |> Map.fetch!(:reasons) != []
      assert {:error, :no_payslips} = Payroll.submit_run(run, nil)
    end

    test "nol eksplisit dianggap lengkap; nominal negatif ditolak" do
      employee = employee_fixture()

      assert {:error, _changeset} =
               Payroll.upsert_salary_config(employee, %{basic_salary: -1})

      salary_config_fixture(employee, %{allowance: 0, meal_daily_rate: 0, transport_daily_rate: 0})

      run = create_run!()
      assert {:ok, %{generated: 1, missing: []}} = Payroll.generate_payslips(run, nil)
    end
  end

  describe "lembur tarif/kelipatan belum dikonfigurasi" do
    test "kelipatan libur kosong: baris ditandai incomplete, tidak dibayar tarif dasar, publish ditolak" do
      put_overtime_config(rate_per_hour: 25_000, holiday_multiplier: nil)
      employee = employee_fixture()
      salary_config_fixture(employee)
      attendance_days_fixture(employee, [~D[2026-11-02]])

      approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[18:00:00],
        day_type: "libur"
      )

      run = create_run!()
      assert {:ok, %{incomplete: 1}} = Payroll.generate_payslips(run, nil)
      slip = payslip_for(run, employee)
      assert slip.incomplete
      assert slip.overtime_amount == 0
      assert Enum.any?(slip.warnings, &(&1 =~ "OI-06"))
      assert {:error, :incomplete_payslips} = Payroll.submit_run(run, nil)
    end

    test "kelipatan libur terkonfigurasi: lembur libur dibayar kelipatan" do
      put_overtime_config(rate_per_hour: 25_000, holiday_multiplier: 2.0)
      employee = employee_fixture()
      salary_config_fixture(employee)
      attendance_days_fixture(employee, [~D[2026-11-02]])

      approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[18:00:00],
        day_type: "libur"
      )

      run = create_run!()
      assert {:ok, %{incomplete: 0}} = Payroll.generate_payslips(run, nil)
      assert payslip_for(run, employee).overtime_amount == 100_000
    end

    test "tarif per jam kosong: incomplete dengan peringatan" do
      put_overtime_config(rate_per_hour: nil)
      employee = employee_fixture()
      salary_config_fixture(employee)
      attendance_days_fixture(employee, [~D[2026-11-02]])
      approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[17:00:00])

      run = create_run!()
      assert {:ok, %{incomplete: 1}} = Payroll.generate_payslips(run, nil)
      assert payslip_for(run, employee).overtime_amount == 0
    end
  end

  describe "karyawan harian" do
    test "upah per hari hadir + lembur flat + BPJS hanya JKK/JKM porsi perusahaan" do
      put_overtime_config(daily_flat_per_hour: 15_000)
      employee = employee_fixture(%{status: "harian"})
      salary_config_fixture(employee)
      attendance_days_fixture(employee, Enum.map(2..11, &Date.new!(2026, 11, &1)))
      approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[18:00:00])

      run = create_run!()
      assert {:ok, %{generated: 1, incomplete: 0}} = Payroll.generate_payslips(run, nil)

      slip = payslip_for(run, employee)
      assert slip.daily_wage_amount == 1_500_000
      assert slip.meal_amount == 250_000
      assert slip.transport_amount == 200_000
      assert slip.overtime_amount == 30_000
      assert slip.gross_amount == 1_980_000
      assert slip.bpjs_employee_total == 0
      assert slip.bpjs_jkk_employer == 3_600
      assert slip.bpjs_jkm_employer == 4_500
      assert slip.bpjs_employer_total == 8_100
      # Tidak tetap bulanan: bruto pajak 1.988.100, TER A 0%.
      assert slip.tax_class == "tidak_tetap_bulanan"
      assert slip.tax_gross_amount == 1_988_100
      assert slip.pph21_amount == 0
      assert slip.net_amount == 1_980_000
    end
  end

  describe "BPJS" do
    test "batas upah Kesehatan dan JP diterapkan" do
      employee = employee_fixture()
      salary_config_fixture(employee, %{basic_salary: 20_000_000, allowance: 0})
      run = create_run!()
      assert {:ok, _} = Payroll.generate_payslips(run, nil)

      slip = payslip_for(run, employee)
      # Kesehatan maks dasar 12.000.000; JP maks dasar 10.547.400.
      assert slip.bpjs_kesehatan_employee == 120_000
      assert slip.bpjs_kesehatan_employer == 480_000
      assert slip.bpjs_jp_employee == 105_474
      assert slip.bpjs_jp_employer == 210_948
      assert slip.bpjs_jht_employee == 400_000
    end

    test "toggle BPJS probation mati (OI-08): BPJS nol dengan peringatan" do
      put_payroll_config(bpjs_for_probation: false)

      employee =
        employee_fixture(%{status: "tetap", probation_until: ~D[2026-12-31]})

      salary_config_fixture(employee)
      run = create_run!()
      assert {:ok, _} = Payroll.generate_payslips(run, nil)

      slip = payslip_for(run, employee)
      assert slip.bpjs_employee_total == 0
      assert slip.bpjs_employer_total == 0
      assert Enum.any?(slip.warnings, &(&1 =~ "OI-08"))
    end

    test "toggle BPJS kontrak mati (OI-08): BPJS nol dengan peringatan" do
      put_payroll_config(bpjs_for_contract: false)
      employee = employee_fixture(%{status: "kontrak", contract_until: ~D[2027-11-30]})
      salary_config_fixture(employee)
      run = create_run!()
      assert {:ok, _} = Payroll.generate_payslips(run, nil)
      assert payslip_for(run, employee).bpjs_employee_total == 0
    end
  end

  describe "koreksi, publish, visibilitas" do
    setup do
      %{hr_user: hr_user} = hr_user_and_employee()
      # HR sendiri juga karyawan aktif: beri konfigurasi agar tidak missing.
      hr_employee = Hris.Repo.get_by!(Hris.Employees.Employee, user_id: hr_user.id)
      salary_config_fixture(hr_employee)

      employee = employee_fixture(%{name: "Pemilik Slip"})
      salary_config_fixture(employee)
      attendance_days_fixture(employee, [~D[2026-11-02]])
      run = create_run!(hr_user)
      {:ok, _} = Payroll.generate_payslips(run, hr_user)
      %{hr_user: hr_user, employee: employee, run: run, slip: payslip_for(run, employee)}
    end

    test "koreksi PPh 21 manual tercatat audit dan bersih dihitung ulang", %{
      hr_user: hr_user,
      slip: slip
    } do
      assert {:ok, corrected} =
               Payroll.correct_payslip(
                 slip,
                 %{"pph21_amount" => "50000"},
                 hr_user,
                 "hasil hitung manual"
               )

      assert corrected.pph21_amount == 50_000
      assert corrected.pph21_override
      assert corrected.net_amount == slip.net_amount - (50_000 - slip.pph21_amount)

      assert [correction] = Payroll.list_corrections(slip.id)
      assert correction.field == "pph21_amount"
      assert correction.old_value == slip.pph21_amount
      assert correction.new_value == 50_000
      assert correction.corrected_by_id == hr_user.id
      assert correction.reason == "hasil hitung manual"
    end

    test "draf tidak terlihat karyawan; setelah publish hanya pemilik yang melihat", %{
      hr_user: hr_user,
      employee: employee,
      run: run,
      slip: slip
    } do
      assert Payroll.list_published_payslips_for_employee(employee.id) == []
      assert Payroll.get_own_published_payslip(employee.id, slip.id) == nil

      assert {:ok, published} = publish_via_approval!(run, hr_user)
      assert published.status == "published"
      assert [own] = Payroll.list_published_payslips_for_employee(employee.id)
      assert own.id == slip.id

      other = employee_fixture(%{name: "Karyawan Lain"})
      assert Payroll.get_own_published_payslip(other.id, slip.id) == nil
      assert Payroll.list_published_payslips_for_employee(other.id) == []
    end

    test "run terbit immutable: generate/koreksi/publish ulang ditolak", %{
      hr_user: hr_user,
      run: run,
      slip: slip
    } do
      assert {:ok, published} = publish_via_approval!(run, hr_user)
      assert {:error, :published} = Payroll.generate_payslips(published, hr_user)
      assert {:error, :published} = Payroll.publish_run(published, hr_user)

      assert {:error, :published} =
               Payroll.correct_payslip(slip, %{"pph21_amount" => "1"}, hr_user)
    end

    test "generate ulang draf mengganti slip lama", %{hr_user: hr_user, run: run, slip: slip} do
      assert {:ok, %{generated: generated}} = Payroll.generate_payslips(run, hr_user)
      assert generated >= 1
      refute payslip_for(run, slip.employee).id == slip.id
    end
  end

  test "pengingat cut-off Oban melaporkan periode dan run draf" do
    run = create_run!()

    assert {:ok, result} =
             CutoffReminder.perform(%Oban.Job{args: %{"today" => "2026-11-21"}})

    assert result.period_start == "2026-10-21"
    assert result.period_end == "2026-11-20"
    assert result.payday_date == "2026-11-25"
    assert Date.to_iso8601(run.payday_date) in result.draft_paydays
  end

  test "format rupiah" do
    assert Payroll.format_rupiah(5_828_000) == "Rp 5.828.000"
    assert Payroll.format_rupiah(0) == "Rp 0"
    assert Payroll.format_rupiah(-1_500) == "-Rp 1.500"
  end
end
