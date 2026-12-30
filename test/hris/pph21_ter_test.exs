defmodule Hris.Pph21TerTest do
  @moduledoc """
  Sprint 19 FR-17 PPh 21 TER. UAT-33: profil pajak diisi HR,
  generate Jan–Nov sesuai contoh resmi, rincian tampil. UAT-34:
  Desember rekonsiliasi setahun termasuk kelebihan potong +
  karyawan Harian tetap TER, ekspor rekap + berkas siap converter
  teraudit (audit unduhan di controller test laporan).

  Tabel TER terverifikasi ganda 23 Des 2026 dari Lampiran
  PP 58/2023 teks PDF resmi vs tabel pembanding.
  """
  use Hris.DataCase

  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [attendance_days_fixture: 2, hr_user_and_employee: 0]
  import Hris.PayrollFixtures

  alias Hris.{Authorization, Payroll, Reports, Roles, Setting}
  alias Hris.Payroll.{Payslip, Tax}

  defp slip_for(run, employee) do
    Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))
  end

  defp generate!(year, month) do
    {:ok, run} = Payroll.create_run(year, month, nil)
    {:ok, _} = Payroll.generate_payslips(run, nil)
    run
  end

  describe "mesin murni: tabel + contoh resmi (§10)" do
    test "tabel TER A/B/C lengkap 44/40/41 lapisan, batas naik, tarif naik" do
      assert length(Tax.ter_table("A")) == 44
      assert length(Tax.ter_table("B")) == 40
      assert length(Tax.ter_table("C")) == 41

      for category <- ~w(A B C) do
        table = Tax.ter_table(category)
        uppers = table |> Enum.map(&elem(&1, 0)) |> Enum.reject(&is_nil/1)
        rates = Enum.map(table, &elem(&1, 1))
        assert uppers == Enum.sort(uppers)
        assert rates == Enum.sort(rates)
        assert List.last(table) == {nil, 3_400}
      end
    end

    test "contoh DJP: TK/0 bruto 8.000.000 kategori A TER 1,5% = 120.000" do
      result = Tax.monthly(8_000_000, "tk0")
      assert result.category == "A"
      assert result.rate_bp == 150
      assert result.amount == 120_000
    end

    test "contoh lampiran: K/0 gaji 10jt iuran 100rb, Jan-Nov 200rb, Desember 515rb" do
      for _month <- 1..11 do
        assert Tax.monthly(10_000_000, "k0").amount == 200_000
      end

      result =
        Tax.reconciliation(%{
          annual_gross: 120_000_000,
          months_worked: 12,
          employee_contributions: 1_200_000,
          zakat: 0,
          ptkp_status: "k0",
          previously_withheld: 2_200_000
        })

      assert result.position_cost == 6_000_000
      assert result.ptkp_amount == 58_500_000
      assert result.pkp == 54_300_000
      assert result.annual_tax == 2_715_000
      assert result.amount == 515_000
    end

    test "batas 0% tiap kategori dan satu rupiah di atasnya" do
      assert Tax.monthly(5_400_000, "tk0").amount == 0
      assert Tax.monthly(5_400_001, "tk0").rate_bp == 25
      assert Tax.monthly(6_200_000, "tk2").amount == 0
      assert Tax.monthly(6_200_001, "tk2").rate_bp == 25
      assert Tax.monthly(6_600_000, "k3").amount == 0
      assert Tax.monthly(6_600_001, "k3").rate_bp == 25
    end

    test "kategori + PTKP semua status" do
      assert Tax.category("tk0") == "A"
      assert Tax.category("tk1") == "A"
      assert Tax.category("k0") == "A"
      assert Tax.category("tk2") == "B"
      assert Tax.category("tk3") == "B"
      assert Tax.category("k1") == "B"
      assert Tax.category("k2") == "B"
      assert Tax.category("k3") == "C"

      assert Tax.ptkp_amount("tk0") == 54_000_000
      assert Tax.ptkp_amount("tk3") == 67_500_000
      assert Tax.ptkp_amount("k0") == 58_500_000
      assert Tax.ptkp_amount("k3") == 72_000_000
    end

    test "TER harian: 450rb 0, 600rb 0,5%, di atas 2,5jt Pasal 17 x 50%" do
      assert Tax.daily(450_000).amount == 0
      assert Tax.daily(600_000).amount == 3_000
      assert Tax.daily(2_500_000).amount == 12_500
      # 50% x 10jt = 5jt PKP -> 5% = 250.000
      assert Tax.daily(10_000_000).amount == 250_000
      assert Tax.daily(10_000_000).method == "ter_harian"
    end

    test "Pasal 17 progresif + PKP dibulatkan ke bawah ribuan" do
      assert Tax.pasal17(60_000_000) == 3_000_000
      assert Tax.pasal17(250_000_000) == 3_000_000 + 28_500_000
      assert Tax.pasal17(0) == 0

      result =
        Tax.reconciliation(%{
          annual_gross: 100_000_999,
          months_worked: 12,
          employee_contributions: 0,
          zakat: 0,
          ptkp_status: "tk0",
          previously_withheld: 0
        })

      # biaya jabatan 5% = 5.000.000; neto 95.000.999 - PTKP 54jt
      # = 41.000.999 -> PKP dibulatkan ke bawah 41.000.000
      assert result.pkp == 41_000_000
    end

    test "kelebihan potong rekonsiliasi negatif = pengembalian" do
      result =
        Tax.reconciliation(%{
          annual_gross: 60_000_000,
          months_worked: 12,
          employee_contributions: 0,
          zakat: 0,
          ptkp_status: "tk0",
          previously_withheld: 500_000
        })

      assert result.amount < 0
    end

    test "x120% tanpa NPWP hanya bila flag menyala" do
      off = Tax.monthly(8_000_000, "tk0", npwp_status: "tidak_ada", surcharge_enabled: false)
      on = Tax.monthly(8_000_000, "tk0", npwp_status: "tidak_ada", surcharge_enabled: true)
      assert off.amount == 120_000
      refute off.surcharge_applied
      assert on.amount == 144_000
      assert on.surcharge_applied
    end
  end

  describe "profil pajak (§4)" do
    test "profil kosong: slip incomplete, publish ditolak, panel menagih" do
      employee = employee_fixture(%{name: "Tanpa Profil Pajak"})
      salary_config_fixture(employee, %{tax_profile: false})

      run = generate!(2026, 11)
      slip = slip_for(run, employee)
      assert slip.incomplete
      assert is_nil(slip.pph21_method)
      assert Enum.any?(slip.warnings, &(&1 =~ "status PTKP belum diisi"))
      assert {:error, :incomplete_payslips} = Payroll.submit_run(run, nil)

      completeness = Payroll.tax_completeness(2026)
      assert employee.id in Enum.map(completeness.missing_profile, & &1.id)
    end

    test "usulan klasifikasi, saldo awal wajib alasan, riwayat tercatat, gate payroll.tax" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee = employee_fixture(%{status: "harian", name: "Harian Pajak"})

      assert {:error, :opening_reason_required} =
               Payroll.upsert_tax_profile(
                 employee,
                 %{
                   "tax_year" => 2026,
                   "ptkp_status" => "k1",
                   "npwp_status" => "valid",
                   "opening_gross" => 10_000_000
                 },
                 hr_user,
                 nil
               )

      assert {:ok, profile} =
               Payroll.upsert_tax_profile(
                 employee,
                 %{
                   "tax_year" => 2026,
                   "ptkp_status" => "k1",
                   "npwp_status" => "valid",
                   "opening_gross" => 10_000_000,
                   "opening_source" => "bukti potong pemberi kerja sebelumnya"
                 },
                 hr_user,
                 "pindah dari pemberi kerja lain"
               )

      # Klasifikasi kosong -> usulan Harian dibayar bulanan.
      assert profile.tax_class == "tidak_tetap_bulanan"
      assert profile.npwp_checked_by_id == hr_user.id
      assert profile.npwp_checked_on

      assert [loaded] = Payroll.list_tax_profiles(employee.id)
      assert [%{action: "dibuat", reason: "pindah dari pemberi kerja lain"}] = loaded.history

      karyawan = user_with_role_fixture("karyawan")
      refute Payroll.can_tax?(karyawan)

      assert {:error, :unauthorized} =
               Payroll.upsert_tax_profile(
                 employee,
                 %{"tax_year" => 2027, "ptkp_status" => "tk0"},
                 karyawan,
                 nil
               )
    end

    test "profil terkunci sesudah slip terbit: koreksi wajib alasan, slip lama tidak berubah" do
      employee = employee_fixture()
      salary_config_fixture(employee)
      run = generate!(2026, 11)
      slip = slip_for(run, employee)
      assert {:ok, _} = publish_via_approval!(run, nil)

      assert {:error, :correction_reason_required} =
               Payroll.upsert_tax_profile(
                 employee,
                 %{"tax_year" => 2026, "ptkp_status" => "k3", "tax_class" => "pegawai_tetap"},
                 nil,
                 nil
               )

      assert {:ok, profile} =
               Payroll.upsert_tax_profile(
                 employee,
                 %{"tax_year" => 2026, "ptkp_status" => "k3", "tax_class" => "pegawai_tetap"},
                 nil,
                 "koreksi status awal tahun dari HR"
               )

      assert profile.ptkp_status == "k3"
      # Snapshot slip terbit tetap TK/0.
      assert slip_for(run, employee).tax_ptkp_status == slip.tax_ptkp_status
    end
  end

  describe "generate TER + bruto pajak (§5.1-5.2, UAT-33)" do
    test "bruto pajak memuat JKK/JKM/Kesehatan perusahaan, bukan JHT/JP perusahaan" do
      employee = employee_fixture()

      salary_config_fixture(employee, %{
        basic_salary: 7_500_000,
        allowance: 0,
        meal_daily_rate: 0,
        transport_daily_rate: 0
      })

      run = generate!(2026, 11)
      slip = slip_for(run, employee)

      assert slip.gross_amount == 7_500_000
      # Kesehatan perusahaan 4% x 7,5jt=300rb; JKK 18rb; JKM 22,5rb.
      assert slip.tax_gross_amount == 7_500_000 + 300_000 + 18_000 + 22_500
      assert slip.ter_category == "A"
      assert slip.ter_rate_bp == 150
      assert slip.pph21_amount == 117_608
      assert slip.net_amount == slip.gross_amount - slip.bpjs_employee_total - 117_608
    end

    test "NPWP belum dicek: hitung normal + peringatan, tidak incomplete" do
      employee = employee_fixture()
      salary_config_fixture(employee)
      tax_profile_fixture(employee, 2026, %{"npwp_status" => "belum_dicek"})

      run = generate!(2026, 11)
      slip = slip_for(run, employee)
      refute slip.incomplete
      assert Enum.any?(slip.warnings, &(&1 =~ "belum dicek"))
      assert employee.id in Enum.map(Payroll.tax_completeness(2026).npwp_unchecked, & &1.id)
    end

    test "tanpa NPWP flag mati: peringatan menonjol, tarif normal; flag menyala x120%" do
      employee = employee_fixture()
      salary_config_fixture(employee, %{basic_salary: 8_000_000, allowance: 0})
      tax_profile_fixture(employee, 2026, %{"npwp_status" => "tidak_ada"})

      run = generate!(2026, 11)
      slip = slip_for(run, employee)
      refute slip.tax_npwp_surcharge
      assert Enum.any?(slip.warnings, &(&1 =~ "BELUM diterapkan"))
      normal = slip.pph21_amount

      put_payroll_config(pph21_no_npwp_surcharge_enabled: true)
      {:ok, _} = Payroll.generate_payslips(run, nil)
      slip2 = slip_for(run, employee)
      assert slip2.tax_npwp_surcharge
      assert slip2.pph21_amount == round(normal * 1.2)
    end

    test "klasifikasi harian murni di run bulanan incomplete (mesin saja)" do
      employee = employee_fixture(%{status: "harian"})
      salary_config_fixture(employee)
      tax_profile_fixture(employee, 2026, %{"tax_class" => "tidak_tetap_harian"})
      attendance_days_fixture(employee, [~D[2026-11-02]])

      run = generate!(2026, 11)
      slip = slip_for(run, employee)
      assert slip.incomplete
      assert slip.pph21_method == "ter_harian"
      assert {:error, :incomplete_payslips} = Payroll.submit_run(run, nil)
    end
  end

  describe "rekonsiliasi masa terakhir (§5.3, UAT-34)" do
    setup do
      # BPJS nol lewat toggle probation supaya bruto pajak = gaji
      # persis contoh resmi (iuran lewat saldo awal).
      put_payroll_config(bpjs_for_probation: false)
      :ok
    end

    defp december_employee(opening_pph21) do
      employee =
        employee_fixture(%{status: "tetap", probation_until: ~D[2027-12-31]})

      salary_config_fixture(employee, %{
        basic_salary: 10_000_000,
        allowance: 0,
        meal_daily_rate: 0,
        transport_daily_rate: 0
      })

      tax_profile_fixture(employee, 2026, %{
        "ptkp_status" => "k0",
        "opening_gross" => 110_000_000,
        "opening_pph21" => opening_pph21,
        "opening_employee_contributions" => 1_200_000,
        "opening_months" => 11,
        "opening_source" => "catatan perusahaan Jan-Nov"
      })

      employee
    end

    test "Desember contoh resmi: 515.000 dengan snapshot lengkap" do
      employee = december_employee(2_200_000)
      run = generate!(2026, 12)
      slip = slip_for(run, employee)

      assert slip.pph21_method == "rekonsiliasi"
      assert slip.tax_final_period
      assert slip.tax_annual_gross == 120_000_000
      assert slip.tax_position_cost == 6_000_000
      assert slip.tax_employee_contributions == 1_200_000
      assert slip.tax_ptkp_amount == 58_500_000
      assert slip.tax_pkp == 54_300_000
      assert slip.tax_annual_pph21 == 2_715_000
      assert slip.tax_previously_withheld == 2_200_000
      assert slip.tax_months_worked == 12
      assert slip.tax_opening_included
      assert slip.pph21_amount == 515_000
      assert {:ok, _} = publish_via_approval!(run, nil)
    end

    test "Desember kelebihan potong: pengembalian menambah bersih, publish bisa" do
      employee = december_employee(3_000_000)
      run = generate!(2026, 12)
      slip = slip_for(run, employee)

      assert slip.pph21_amount == 2_715_000 - 3_000_000
      assert slip.net_amount == slip.gross_amount - slip.bpjs_employee_total - slip.pph21_amount
      assert slip.net_amount > slip.gross_amount
      assert {:ok, _} = publish_via_approval!(run, nil)
    end

    test "bulan berhenti ditandai HR; lepas penanda kembali TER; Desember tidak bisa dilepas" do
      employee = december_employee(2_200_000)
      run = generate!(2026, 11)
      slip = slip_for(run, employee)
      assert slip.pph21_method == "ter_bulanan"
      assert slip.pph21_amount == 200_000

      assert {:ok, final} = Payroll.mark_tax_final_period(slip, true, nil, "berhenti November")
      assert final.pph21_method == "rekonsiliasi"
      assert final.tax_final_period

      assert {:ok, back} = Payroll.mark_tax_final_period(final, false, nil)
      assert back.pph21_method == "ter_bulanan"
      assert back.pph21_amount == 200_000

      december = generate!(2026, 12)
      december_slip = slip_for(december, employee)

      assert {:error, :december_final_period} =
               Payroll.mark_tax_final_period(december_slip, false, nil)
    end

    test "Harian tidak tetap bulanan Desember tetap TER, bukan rekonsiliasi" do
      employee = employee_fixture(%{status: "harian"})
      salary_config_fixture(employee, %{daily_wage: 400_000})
      attendance_days_fixture(employee, Enum.map(1..20, &Date.new!(2026, 12, &1)))

      # Cut-off Desember: 21 Nov - 20 Des.
      run = generate!(2026, 12)
      slip = slip_for(run, employee)
      assert slip.tax_class == "tidak_tetap_bulanan"
      assert slip.pph21_method == "ter_bulanan"
      refute slip.tax_final_period
      assert slip.pph21_amount > 0
    end
  end

  describe "koreksi + override (§5.7)" do
    setup do
      employee = employee_fixture()
      salary_config_fixture(employee, %{basic_salary: 8_000_000, allowance: 0})
      run = generate!(2026, 11)
      %{employee: employee, run: run, slip: slip_for(run, employee)}
    end

    test "override tanpa alasan ditolak; beralasan tersimpan + calculated tetap", %{slip: slip} do
      assert {:error, :pph21_reason_required} =
               Payroll.correct_payslip(slip, %{"pph21_amount" => "1000"}, nil, nil)

      assert {:error, :pph21_reason_required} =
               Payroll.correct_payslip(slip, %{"pph21_amount" => "1000"}, nil, "  ")

      assert {:ok, corrected} =
               Payroll.correct_payslip(slip, %{"pph21_amount" => "1000"}, nil, "SKB sebagian")

      assert corrected.pph21_amount == 1_000
      assert corrected.pph21_calculated == slip.pph21_calculated
      assert corrected.pph21_override
    end

    test "koreksi komponen menghitung ulang pajak mesin", %{slip: slip} do
      assert {:ok, corrected} =
               Payroll.correct_payslip(slip, %{"basic_salary" => "4000000"}, nil, "salah pokok")

      assert corrected.tax_gross_amount < slip.tax_gross_amount
      assert corrected.pph21_calculated != slip.pph21_calculated
      assert corrected.pph21_amount == corrected.pph21_calculated
      refute corrected.pph21_override

      fields = Enum.map(Payroll.list_corrections(slip.id), & &1.field)
      assert "basic_salary" in fields
      assert "pph21_calculated" in fields
    end

    test "koreksi komponen sesudah override: override dipertahankan + peringatan", %{slip: slip} do
      {:ok, overridden} =
        Payroll.correct_payslip(slip, %{"pph21_amount" => "1000"}, nil, "alasan HR")

      assert {:ok, corrected} =
               Payroll.correct_payslip(
                 overridden,
                 %{"basic_salary" => "4000000"},
                 nil,
                 "salah pokok"
               )

      assert corrected.pph21_amount == 1_000
      assert corrected.pph21_override
      assert corrected.pph21_calculated != overridden.pph21_calculated
      assert Enum.any?(corrected.warnings, &(&1 =~ "komponen berubah sesudah override"))
    end

    test "PPh negatif di luar rekonsiliasi ditolak", %{slip: slip} do
      assert {:error, :negative_amount} =
               Payroll.correct_payslip(slip, %{"pph21_amount" => "-1000"}, nil, "coba")
    end
  end

  describe "permission + migrasi (§8-§9)" do
    test "41 permission (38 + 3 K3 Sprint 21), payroll.tax bawaan HR + System Admin saja" do
      assert length(Authorization.permission_keys()) == 45
      assert "payroll.tax" in Authorization.permission_keys()
      assert Payroll.can_tax?(user_with_role_fixture("hr"))
      assert Payroll.can_tax?(user_with_role_fixture("system_admin"))
      refute Payroll.can_tax?(user_with_role_fixture("atasan"))
      refute Payroll.can_tax?(user_with_role_fixture("karyawan"))
    end

    test "migrasi menyisipkan payroll.tax ke role lama, slip manual lama utuh, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()
      employee = employee_fixture(%{name: "Data Lama Pajak"})
      salary_config_fixture(employee, %{tax_profile: false})
      tax_profile_fixture(employee, 2026)

      {:ok, run} = Payroll.create_run(2026, 10, nil)

      {:ok, old_slip} =
        %Payslip{}
        |> Payslip.changeset(%{
          payroll_run_id: run.id,
          employee_id: employee.id,
          employee_status: employee.status,
          gross_amount: 5_000_000,
          pph21_amount: 12_345,
          pph21_method: "manual_lama",
          net_amount: 4_987_655
        })
        |> Repo.insert()

      {:ok, custom} =
        Setting.create_role(admin, %{"name" => "Lihat Saja Pajak", "slug" => "lihat_saja_pajak"})

      {:ok, _} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      migration = Hris.Repo.Migrations.CreatePph21Ter

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261223120000_create_pph21_ter.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_223_120_000,
          migration,
          :forward,
          operation,
          operation,
          log: false
        )
      end

      perms = fn slug ->
        slug |> Roles.get_role_by_slug!() |> Map.fetch!(:permissions) |> Enum.map(& &1.permission)
      end

      run_migration.(:down)

      refute "payroll.tax" in perms.("hr")
      refute "payroll.tax" in perms.("system_admin")

      # Slip lama utuh sesudah rollback (baca kolom lama saja).
      assert [{5_000_000, 12_345}] =
               Repo.all(
                 from p in "payslips",
                   where: p.id == ^old_slip.id,
                   select: {p.gross_amount, p.pph21_amount}
               )

      run_migration.(:up)

      assert "payroll.tax" in perms.("hr")
      assert "payroll.tax" in perms.("system_admin")
      assert perms.("lihat_saja_pajak") == ["attendance.view"]
      assert perms.("atasan") == ["k3.report"]

      # Slip lama ditandai manual_lama, nominal tidak dihitung ulang.
      reloaded = Repo.get!(Payslip, old_slip.id)
      assert reloaded.pph21_method == "manual_lama"
      assert reloaded.pph21_amount == 12_345
      assert is_nil(reloaded.pph21_calculated)

      # Up kedua kali idempoten untuk sisipan permission.
      run_migration.(:down)
      run_migration.(:up)
      assert "payroll.tax" in perms.("hr")
    end
  end

  describe "laporan pph21 + ekspor siap converter (§7, UAT-34)" do
    test "rekap masa, BPMP/BPA1/BP21 identitas kosong, tahunan, permission payroll" do
      put_payroll_config(bpjs_for_probation: false)
      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      salary_config_fixture(hr_employee)

      tetap =
        employee_fixture(%{status: "tetap", probation_until: ~D[2027-12-31], name: "Tetap Des"})

      salary_config_fixture(tetap, %{
        basic_salary: 10_000_000,
        allowance: 0,
        meal_daily_rate: 0,
        transport_daily_rate: 0
      })

      tax_profile_fixture(tetap, 2026, %{
        "ptkp_status" => "k0",
        "opening_gross" => 110_000_000,
        "opening_pph21" => 3_000_000,
        "opening_employee_contributions" => 1_200_000,
        "opening_months" => 11,
        "opening_source" => "catatan perusahaan"
      })

      harian = employee_fixture(%{status: "harian", name: "Harian Des"})
      salary_config_fixture(harian, %{daily_wage: 400_000})
      attendance_days_fixture(harian, Enum.map(1..20, &Date.new!(2026, 12, &1)))

      run = generate!(2026, 12)
      assert {:ok, _} = publish_via_approval!(run, nil)

      assert Reports.permission_for("pph21") == "reports.export_payroll"

      assert {:ok, built} =
               Reports.build_file(
                 "pph21",
                 %{"format" => "xlsx", "run_id" => to_string(run.id)},
                 hr_user
               )

      keys = Enum.map(built.datasets, & &1.key)
      assert keys == ["pph21", "pph21_bpmp", "pph21_bpa1", "pph21_bp21", "pph21_tahunan"]

      by_key = Map.new(built.datasets, &{&1.key, &1})

      # BPA1: pegawai tetap masa terakhir; identitas kosong.
      assert [bpa1_row] =
               Enum.filter(by_key["pph21_bpa1"].rows, &(Enum.at(&1, 1) == "Tetap Des"))

      assert Enum.at(bpa1_row, 0) == nil
      # Pengembalian kelebihan terpisah dari dipotong.
      assert Enum.at(bpa1_row, 9) == 0
      assert Enum.at(bpa1_row, 10) == 285_000
      assert by_key["pph21_bpa1"].note =~ "belum diverifikasi persis"

      # BP21: harian tidak tetap bulanan.
      assert Enum.any?(by_key["pph21_bp21"].rows, &(Enum.at(&1, 1) == "Harian Des"))
      # BPMP kosong di Desember (semua tetap masa terakhir).
      assert by_key["pph21_bpmp"].rows == []

      # Rekap: pengembalian terpisah, tanpa nomor NPWP di mana pun.
      rekap_text = inspect(by_key["pph21"].rows)
      refute rekap_text =~ "NPWP/NIK (dilengkapi"
      assert Enum.any?(by_key["pph21"].rows, &(Enum.at(&1, 12) == 285_000))

      # Tahunan: selisih nol sesudah rekonsiliasi.
      assert [annual_row] =
               Enum.filter(by_key["pph21_tahunan"].rows, &(Enum.at(&1, 1) == "Tetap Des"))

      assert Enum.at(annual_row, 12) == 2_715_000
      assert Enum.at(annual_row, 14) == 0

      # CSV dataset pilihan + PDF hanya rekap.
      assert {:ok, csv} =
               Reports.build_file(
                 "pph21",
                 %{"format" => "csv", "dataset" => "bpa1", "run_id" => to_string(run.id)},
                 hr_user
               )

      assert [%{key: "pph21_bpa1"}] = csv.datasets
      assert csv.binary =~ "NPWP/NIK (dilengkapi HR)"

      assert {:ok, pdf} =
               Reports.build_file(
                 "pph21",
                 %{"format" => "pdf", "run_id" => to_string(run.id)},
                 hr_user
               )

      assert [%{key: "pph21"}] = pdf.datasets
    end
  end
end
