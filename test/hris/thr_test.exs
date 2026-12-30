defmodule Hris.ThrTest do
  use Hris.DataCase, async: false

  import Ecto.Query

  import Hris.EmployeesFixtures
  import Hris.PayrollFixtures

  alias Hris.{Authorization, Notifications, Payroll, Repo, Reports, Thr}
  alias Hris.Notifications.Notification
  alias Hris.Payroll.{Adjustment, Payslip, Run}
  alias Hris.Reports.ExportLog
  alias Hris.Thr.{Correction, Payslip, Run}

  # Tanggal uji (bukan kalender hari raya perusahaan): hari raya
  # 20 Mar 2027, tanggal bayar default H-7 = 13 Mar 2027, payroll
  # bulan pembayaran gajian 25 Mar 2027.
  @holiday ~D[2027-03-20]

  defp hr_user, do: user_with_role_fixture("hr")

  defp create_thr_run!(user, attrs \\ %{}) do
    defaults = %{
      "holiday_key" => "idul_fitri",
      "holiday_date" => Date.to_iso8601(@holiday)
    }

    {:ok, run} = Thr.create_run(Map.merge(defaults, attrs), user)
    run
  end

  defp employee_with_salary!(attrs) do
    employee = employee_fixture(attrs)
    salary_config_fixture(employee)
    employee
  end

  defp publish_thr!(run, maker) do
    {:ok, submitted} = Thr.submit_run(run, maker)
    checker = checker_user_fixture()
    {:ok, approved} = Thr.approve_run(submitted, checker)
    {:ok, published} = Thr.publish_run(approved, maker)
    published
  end

  defp slip_for(run, employee) do
    Repo.get_by!(Payslip, thr_run_id: run.id, employee_id: employee.id)
  end

  describe "masa kerja bulan penuh" do
    test "tepat 1/11/12 bulan, sisa hari tidak dibulatkan, akhir bulan clamp" do
      assert Thr.service_months(~D[2027-02-20], @holiday) == 1
      assert Thr.service_months(~D[2027-02-21], @holiday) == 0
      assert Thr.service_months(~D[2026-04-20], @holiday) == 11
      assert Thr.service_months(~D[2026-03-20], @holiday) == 12
      assert Thr.service_months(~D[2026-03-21], @holiday) == 11
      assert Thr.service_months(~D[2027-01-31], ~D[2027-02-28]) == 1
      assert Thr.service_months(nil, @holiday) == 0
      assert Thr.service_months(~D[2027-04-01], @holiday) == 0
    end

    test "hitungan proporsional dibulatkan ke bawah, pengali berlaku" do
      assert Thr.calculate_amount(8, 4_750_000, 10_000) == 3_166_666
      assert Thr.calculate_amount(14, 4_750_000, 10_000) == 4_750_000
      assert Thr.calculate_amount(12, 4_750_000, 15_000) == 7_125_000
      assert Thr.calculate_amount(8, nil, 10_000) == 0
    end
  end

  describe "UAT-42: run THR, penerima, maker-checker, slip + pajak TER" do
    test "8 bulan proporsional, 14 bulan penuh, 20 hari belum berhak, pajak gabungan" do
      hr = hr_user()

      delapan =
        employee_with_salary!(%{name: "Delapan Bulan", hire_date: ~D[2026-07-20]})

      empat_belas =
        employee_with_salary!(%{name: "Empat Belas Bulan", hire_date: ~D[2026-01-20]})

      baru = employee_with_salary!(%{name: "Baru Dua Puluh Hari", hire_date: ~D[2027-02-28]})

      run = create_thr_run!(hr)
      assert run.holiday_name == "Idul Fitri"
      assert run.year == 2027
      assert run.payment_date == ~D[2027-03-13]
      assert run.multiplier_bp == 10_000
      refute Run.payment_late?(run)

      assert {:ok, %{generated: 2, not_eligible: 1, incomplete: 0}} =
               Thr.generate_payslips(run, hr)

      slip8 = slip_for(run, delapan)
      assert slip8.service_months == 8
      assert slip8.wage_base_amount == 4_750_000
      assert slip8.wage_base_source == "pokok_tunjangan"
      assert slip8.basic_salary_snapshot == 4_300_000
      assert slip8.allowance_snapshot == 450_000
      assert slip8.calculated_amount == 3_166_666
      assert slip8.final_amount == 3_166_666

      slip14 = slip_for(run, empat_belas)
      assert slip14.service_months == 14
      assert slip14.final_amount == 4_750_000

      slip_baru = slip_for(run, baru)
      assert slip_baru.kind == "belum_berhak"
      assert slip_baru.service_months == 0

      # Maker-checker: HR mengajukan, Finance menyetujui, HR menerbitkan.
      assert {:ok, submitted} = Thr.submit_run(run, hr)
      assert submitted.status == "menunggu_persetujuan"

      # Edit terkunci sesudah diajukan.
      assert {:error, :locked} = Thr.generate_payslips(submitted, hr)
      assert {:error, :locked} = Thr.update_run(submitted, %{"multiplier" => "2"}, hr)

      checker = checker_user_fixture()
      assert {:ok, approved} = Thr.approve_run(submitted, checker)
      assert approved.approval_totals["final_total"] == 3_166_666 + 4_750_000
      assert approved.approval_totals["recipient_count"] == 2
      assert approved.approval_totals["not_eligible_count"] == 1

      # Penyetuju tidak menerbitkan (checker juga tanpa payroll.publish).
      assert {:error, :unauthorized} = Thr.publish_run(approved, checker)

      assert {:ok, published} = Thr.publish_run(approved, hr)
      assert published.status == "published"

      # Slip THR karyawan + catatan pajak, belum berhak tidak tampil.
      assert [thr_slip] = Thr.list_published_payslips_for_employee(delapan.id)
      assert thr_slip.final_amount == 3_166_666
      assert Thr.tax_note(published) =~ "PPh 21 dipotong bersama gaji bulan Maret 2027"
      assert Thr.list_published_payslips_for_employee(baru.id) == []

      # Payroll bulan pembayaran: baris THR bernama kena pajak masuk
      # bruto + bruto pajak TER, tidak dobel saat generate ulang.
      {:ok, payroll_run} = Payroll.create_run(2027, 3, hr)
      assert {:ok, %{thr_adjustments_created: 2}} = Payroll.generate_payslips(payroll_run, hr)

      adjustment =
        Repo.get_by!(Adjustment, payroll_run_id: payroll_run.id, employee_id: delapan.id)

      assert adjustment.label == "THR Idul Fitri"
      assert adjustment.category == "thr"
      assert adjustment.kind == "penambah"
      assert adjustment.taxable
      assert adjustment.amount == 3_166_666
      assert adjustment.thr_payslip_id == slip8.id
      refute adjustment.thr_tax_correction

      payslip =
        Repo.get_by!(Hris.Payroll.Payslip,
          payroll_run_id: payroll_run.id,
          employee_id: delapan.id
        )

      # Bruto gaji pokok+tunjangan (hadir 0 di data uji) + THR.
      assert payslip.gross_amount == 4_750_000 + 3_166_666
      assert payslip.adjustment_add_total == 3_166_666
      assert payslip.tax_gross_amount > payslip.gross_amount
      assert payslip.pph21_method == "ter_bulanan"
      assert payslip.pph21_amount > 0

      assert {:ok, %{thr_adjustments_created: 0}} = Payroll.generate_payslips(payroll_run, hr)

      assert Repo.aggregate(
               from(a in Adjustment, where: a.thr_payslip_id == ^slip8.id),
               :count
             ) == 1

      payslip_ulang =
        Repo.get_by!(Hris.Payroll.Payslip,
          payroll_run_id: payroll_run.id,
          employee_id: delapan.id
        )

      assert payslip_ulang.gross_amount == payslip.gross_amount
      assert payslip_ulang.pph21_amount == payslip.pph21_amount
    end

    test "maker tidak menyetujui sendiri, penyetuju tidak menerbitkan, tolak beralasan" do
      admin = user_with_role_fixture("system_admin")
      hr = hr_user()
      employee_with_salary!(%{name: "Maker Checker", hire_date: ~D[2026-01-01]})

      run = create_thr_run!(admin)
      assert {:ok, _} = Thr.generate_payslips(run, admin)
      assert {:ok, submitted} = Thr.submit_run(run, admin)
      assert {:error, :maker_cannot_approve} = Thr.approve_run(submitted, admin)
      assert {:error, :maker_cannot_approve} = Thr.reject_run(submitted, admin, "alasan")

      checker = checker_user_fixture()
      assert {:error, :reason_required} = Thr.reject_run(submitted, checker, "")
      assert {:ok, rejected} = Thr.reject_run(submitted, checker, "periksa penerima lagi")
      assert rejected.status == "draft"

      # Pembuat tetap maker walau diajukan ulang orang lain.
      assert {:ok, submitted} = Thr.submit_run(rejected, hr)
      assert {:error, :maker_cannot_approve} = Thr.approve_run(submitted, admin)
      assert {:ok, approved} = Thr.approve_run(submitted, checker)
      assert {:ok, published} = Thr.publish_run(approved, hr)
      assert published.status == "published"

      events = Enum.map(Thr.list_approvals(published), & &1.event)
      assert events == ["diajukan", "ditolak", "diajukan", "disetujui", "diterbitkan"]

      # Penyetuju berizin publish tetap tidak menerbitkan run yang
      # sama: System Admin menyetujui run buatan HR, HR menerbitkan.
      run2 = create_thr_run!(hr, %{"holiday_key" => "natal", "holiday_date" => "2027-12-25"})
      assert {:ok, _} = Thr.generate_payslips(run2, hr)
      assert {:ok, submitted2} = Thr.submit_run(run2, hr)
      assert {:ok, approved2} = Thr.approve_run(submitted2, admin)
      assert {:error, :approver_cannot_publish} = Thr.publish_run(approved2, admin)
      assert {:ok, _published2} = Thr.publish_run(approved2, hr)
    end

    test "tanggal bayar lewat H-7 peringatan, lainnya teks bebas, pengali, daftar" do
      hr = hr_user()
      terpilih = employee_with_salary!(%{name: "Terpilih", hire_date: ~D[2025-01-01]})
      employee_with_salary!(%{name: "Tidak Terpilih", hire_date: ~D[2025-01-01]})

      run =
        create_thr_run!(hr, %{
          "holiday_key" => "lainnya",
          "holiday_name" => "Hari Raya Uji",
          "payment_date" => "2027-03-18",
          "multiplier" => "1,5",
          "recipient_mode" => "daftar",
          "recipient_employee_ids" => [terpilih.id]
        })

      assert run.holiday_name == "Hari Raya Uji"
      assert Run.payment_late?(run)
      assert run.multiplier_bp == 15_000

      assert {:ok, %{generated: 1, not_eligible: 0}} = Thr.generate_payslips(run, hr)
      assert slip_for(run, terpilih).final_amount == 7_125_000
    end
  end

  describe "incomplete, pengecualian, koreksi, dasar manual" do
    test "tanpa dasar upah blokir ajukan; dasar manual + koreksi teraudit" do
      hr = hr_user()
      employee = employee_fixture(%{name: "Tanpa Konfigurasi", hire_date: ~D[2026-01-01]})
      tax_profile_fixture(employee, 2027)

      run = create_thr_run!(hr)
      assert {:ok, %{incomplete: 1}} = Thr.generate_payslips(run, hr)
      slip = slip_for(run, employee)
      assert slip.incomplete
      assert slip.wage_base_amount == nil
      assert {:error, :incomplete_payslips} = Thr.submit_run(run, hr)

      assert {:error, :reason_required} = Thr.set_manual_base(slip, 4_000_000, "", hr)
      assert {:ok, saved} = Thr.set_manual_base(slip, 4_000_000, "dasar dari slip manual HR", hr)
      refute saved.incomplete
      assert saved.wage_base_source == "manual"
      assert saved.calculated_amount == 4_000_000
      assert saved.final_amount == 4_000_000

      assert {:ok, corrected} =
               Thr.correct_amount(saved, 4_250_000, "kebijakan perusahaan", hr)

      assert corrected.calculated_amount == 4_000_000
      assert corrected.final_amount == 4_250_000
      assert corrected.amount_corrected

      corrections = Repo.all(from c in Correction, order_by: [asc: c.id])
      assert Enum.map(corrections, & &1.field) == ["dasar_manual", "nominal_final"]

      assert Enum.map(corrections, & &1.reason) == [
               "dasar dari slip manual HR",
               "kebijakan perusahaan"
             ]

      assert {:ok, _submitted} = Thr.submit_run(run, hr)
    end

    test "pengecualian beralasan terlihat pemeriksa dan membuka blokir incomplete" do
      hr = hr_user()
      employee = employee_fixture(%{name: "Dikecualikan", hire_date: ~D[2026-01-01]})
      penerima = employee_with_salary!(%{name: "Penerima", hire_date: ~D[2026-01-01]})

      run = create_thr_run!(hr)
      assert {:ok, %{incomplete: 1}} = Thr.generate_payslips(run, hr)
      assert {:error, :incomplete_payslips} = Thr.submit_run(run, hr)

      assert {:ok, exclusion} =
               Thr.add_exclusion(run, employee.id, "hari rayanya berbeda", hr)

      assert exclusion.reason == "hari rayanya berbeda"
      assert [listed] = Thr.list_exclusions(run)
      assert listed.employee.id == employee.id

      totals = Thr.run_totals(run)
      assert totals["recipient_count"] == 1
      assert totals["excluded_count"] == 1
      assert totals["incomplete_count"] == 0
      assert totals["final_total"] == slip_for(run, penerima).final_amount

      published = publish_thr!(run, hr)
      assert Thr.list_published_payslips_for_employee(employee.id) == []
      assert length(Thr.list_published_payslips_for_employee(penerima.id)) == 1
      assert published.status == "published"
    end
  end

  describe "Harian rata-rata slip terbit" do
    defp published_payroll_slip!(employee, year, month, gross) do
      run =
        case Repo.get_by(Hris.Payroll.Run, payday_date: Date.new!(year, month, 25)) do
          nil ->
            {:ok, run} = Payroll.create_run(year, month, nil)
            run

          run ->
            run
        end

      {:ok, _slip} =
        %Hris.Payroll.Payslip{}
        |> Hris.Payroll.Payslip.changeset(%{
          payroll_run_id: run.id,
          employee_id: employee.id,
          employee_status: employee.status,
          gross_amount: gross,
          net_amount: gross,
          pph21_method: "ter_bulanan"
        })
        |> Repo.insert()

      {:ok, _run} =
        run |> Hris.Payroll.Run.changeset(%{status: "published"}) |> Repo.update()

      run
    end

    test "≥12 bulan rata-rata 12 bulan, bulan tanpa slip 0 ditandai" do
      hr = hr_user()

      employee =
        employee_fixture(%{name: "Harian Lama", status: "harian", hire_date: ~D[2025-01-01]})

      salary_config_fixture(employee)

      # Jendela 12 bulan payday s.d. Feb 2027: Mar 2026..Feb 2027,
      # satu bulan (Jun 2026) tanpa slip.
      for {year, month} <- Thr.average_target_months(@holiday, 12),
          {year, month} != {2026, 6} do
        published_payroll_slip!(employee, year, month, 1_200_000)
      end

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)
      slip = slip_for(run, employee)
      assert slip.wage_base_source == "rata_rata_slip"
      assert slip.average_months == 12
      assert slip.average_months_without_slip == 1
      assert slip.average_detail["2026-06"] == nil
      assert slip.wage_base_amount == 1_100_000
      assert slip.final_amount == 1_100_000
      assert Enum.any?(slip.warnings, &String.contains?(&1, "tanpa slip terbit"))
    end

    test "<12 bulan rata-rata selama masa kerja; tanpa slip incomplete + manual" do
      hr = hr_user()

      employee =
        employee_fixture(%{name: "Harian Baru", status: "harian", hire_date: ~D[2026-11-20]})

      salary_config_fixture(employee)

      for {year, month} <- Thr.average_target_months(@holiday, 4) do
        published_payroll_slip!(employee, year, month, 900_000)
      end

      tanpa_slip =
        employee_fixture(%{name: "Harian Tanpa Slip", status: "harian", hire_date: ~D[2026-01-01]})

      salary_config_fixture(tanpa_slip)

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)

      slip = slip_for(run, employee)
      assert slip.service_months == 4
      assert slip.average_months == 4
      assert slip.wage_base_amount == 900_000
      assert slip.final_amount == 300_000

      slip_tanpa = slip_for(run, tanpa_slip)
      assert slip_tanpa.incomplete

      assert Enum.any?(
               slip_tanpa.warnings,
               &String.contains?(&1, "belum ada slip payroll terbit")
             )

      assert {:ok, saved} =
               Thr.set_manual_base(
                 slip_tanpa,
                 1_000_000,
                 "rata-rata manual dari catatan upah",
                 hr
               )

      refute saved.incomplete
      assert saved.final_amount == 1_000_000
    end
  end

  describe "urutan pajak + rekonsiliasi Desember" do
    test "payroll terbit duluan: peringatan + masuk bulan berikut koreksi masa pajak" do
      hr = hr_user()
      employee = employee_with_salary!(%{name: "Urutan Pajak", hire_date: ~D[2025-01-01]})

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)

      # Payroll Maret terbit sebelum THR terbit.
      {:ok, payroll_maret} = Payroll.create_run(2027, 3, hr)
      assert {:ok, %{thr_adjustments_created: 0}} = Payroll.generate_payslips(payroll_maret, hr)
      assert {:ok, _published_payroll} = publish_via_approval!(payroll_maret, hr)

      assert [warning] = Thr.tax_order_warnings(run)
      assert warning =~ "sudah terbit lebih dulu"
      assert warning =~ "koreksi masa pajak"

      published = publish_thr!(run, hr)
      assert published.status == "published"

      {:ok, payroll_april} = Payroll.create_run(2027, 4, hr)
      assert {:ok, %{thr_adjustments_created: 1}} = Payroll.generate_payslips(payroll_april, hr)

      adjustment =
        Repo.get_by!(Adjustment, payroll_run_id: payroll_april.id, employee_id: employee.id)

      assert adjustment.thr_tax_correction
      assert adjustment.reason =~ "koreksi masa pajak"

      payslip =
        Repo.get_by!(Hris.Payroll.Payslip,
          payroll_run_id: payroll_april.id,
          employee_id: employee.id
        )

      assert Enum.any?(payslip.warnings, &String.contains?(&1, "koreksi masa pajak"))
      assert payslip.gross_amount == 4_750_000 + 4_750_000
    end

    test "THR terbit sesudah payroll digenerate: ajukan terblokir sampai generate ulang" do
      hr = hr_user()
      employee_with_salary!(%{name: "Blokir Ajukan", hire_date: ~D[2025-01-01]})

      {:ok, payroll_run} = Payroll.create_run(2027, 3, hr)
      assert {:ok, _} = Payroll.generate_payslips(payroll_run, hr)

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)
      publish_thr!(run, hr)

      assert [_pending] = Payroll.thr_pending_for_run(payroll_run)
      assert {:error, {:thr_not_included, [_]}} = Payroll.submit_run(payroll_run, hr)

      assert {:ok, %{thr_adjustments_created: 1}} = Payroll.generate_payslips(payroll_run, hr)
      assert Payroll.thr_pending_for_run(payroll_run) == []
      assert {:ok, _submitted} = Payroll.submit_run(payroll_run, hr)
    end

    test "rekonsiliasi Desember mencakup THR bulan pembayaran" do
      hr = hr_user()
      employee = employee_with_salary!(%{name: "Desember THR", hire_date: ~D[2025-01-01]})

      run =
        create_thr_run!(hr, %{
          "holiday_key" => "natal",
          "holiday_date" => "2027-12-25",
          "payment_date" => "2027-12-18"
        })

      assert {:ok, _} = Thr.generate_payslips(run, hr)
      publish_thr!(run, hr)

      {:ok, payroll_des} = Payroll.create_run(2027, 12, hr)
      assert {:ok, %{thr_adjustments_created: 1}} = Payroll.generate_payslips(payroll_des, hr)

      payslip =
        Repo.get_by!(Hris.Payroll.Payslip,
          payroll_run_id: payroll_des.id,
          employee_id: employee.id
        )

      assert payslip.pph21_method == "rekonsiliasi"
      assert payslip.gross_amount == 4_750_000 + 4_750_000
      # Bruto tahunan rekonsiliasi = bruto pajak masa ini (termasuk THR).
      assert payslip.tax_annual_gross == payslip.tax_gross_amount
      assert payslip.tax_annual_gross > 9_500_000
    end

    test "tanpa profil pajak THR tetap terbit dan panel menandai penerima" do
      hr = hr_user()
      employee = employee_fixture(%{name: "Tanpa Profil Pajak", hire_date: ~D[2025-01-01]})
      salary_config_fixture(employee, %{tax_profile: false})

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)
      assert [marked] = Thr.recipients_without_tax_profile(run)
      assert marked.id == employee.id

      published = publish_thr!(run, hr)
      assert published.status == "published"

      completeness = Payroll.tax_completeness(2027)
      assert Enum.any?(completeness.thr_missing_profile, &(&1.id == employee.id))
    end
  end

  describe "tambah manual pasca-PHK, duplikat setahun, pengingat, status bayar" do
    test "nonaktif PHK sejak 30 hari sebelum hari raya beralasan + penanda dasar" do
      hr = hr_user()

      employee =
        employee_with_salary!(%{name: "PHK Menjelang", hire_date: ~D[2025-06-01], active: false})

      run = create_thr_run!(hr)
      assert {:ok, %{generated: 0}} = Thr.generate_payslips(run, hr)

      assert {:error, :ended_before_window} =
               Thr.add_manual_recipient(
                 run,
                 %{
                   "employee_id" => employee.id,
                   "employment_end_date" => "2027-02-01",
                   "reason" => "PHK menjelang hari raya"
                 },
                 hr
               )

      assert {:ok, slip} =
               Thr.add_manual_recipient(
                 run,
                 %{
                   "employee_id" => employee.id,
                   "employment_end_date" => "2027-03-10",
                   "reason" => "PHK 10 hari sebelum hari raya"
                 },
                 hr
               )

      assert slip.manual_addition
      assert slip.service_months == 21
      assert slip.final_amount == 4_750_000
      assert slip.basis_note =~ "Pasal 7"

      # Generate ulang mempertahankan tambah manual.
      assert {:ok, %{manual_kept: 1}} = Thr.generate_payslips(run, hr)
      assert slip_for(run, employee).manual_addition

      published = publish_thr!(run, hr)
      assert length(Thr.list_published_payslips_for_employee(employee.id)) == 1

      # Status bayar manual per run + batal beralasan.
      assert {:ok, paid} =
               Thr.mark_paid(
                 published,
                 %{"paid_on" => "2027-03-13", "payment_note" => "transfer bank"},
                 hr
               )

      assert paid.payment_status == "terbayar"
      assert {:error, :reason_required} = Thr.cancel_paid(paid, "", hr)
      assert {:ok, cancelled} = Thr.cancel_paid(paid, "salah catat tanggal", hr)
      assert cancelled.payment_status == "belum_dibayar"

      events = Enum.map(Thr.list_approvals(cancelled), & &1.event)
      assert "dibayar" in events
      assert "batal_bayar" in events
    end

    test "peringatan karyawan sama dua run THR terbit setahun, tidak memblokir" do
      hr = hr_user()
      employee = employee_with_salary!(%{name: "Dua Hari Raya", hire_date: ~D[2025-01-01]})

      run1 = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run1, hr)
      publish_thr!(run1, hr)

      run2 =
        create_thr_run!(hr, %{
          "holiday_key" => "natal",
          "holiday_date" => "2027-12-25",
          "payment_date" => "2027-12-18"
        })

      assert {:ok, _} = Thr.generate_payslips(run2, hr)
      assert [warning] = Thr.duplicate_year_warnings(run2)
      assert warning.employee.id == employee.id
      assert warning.message =~ "1 kali setahun"

      # Perbandingan dengan run terbit sebelumnya tersedia pemeriksa.
      comparison = Thr.run_comparison(run2)
      assert comparison.previous_run.id == run1.id
      assert comparison.current["final_total"] == 4_750_000
      assert comparison.diffs["final_total"].diff == 0

      # Tetap bisa diajukan (peringatan saja).
      assert {:ok, _submitted} = Thr.submit_run(run2, hr)
    end

    test "pengingat H-30/14/7 belum terbit ke manage+approve dedupe" do
      hr = hr_user()
      _checker = checker_user_fixture()
      employee_with_salary!(%{name: "Pengingat", hire_date: ~D[2025-01-01]})
      run = create_thr_run!(hr)

      result = Thr.send_reminders(Date.add(@holiday, -30))
      assert result.created >= 2

      notifications =
        Repo.all(from n in Notification, where: n.category == "thr")

      assert Enum.all?(notifications, &(&1.event_type == "thr_reminder"))
      assert Enum.all?(notifications, &(&1.dedupe_key == "thr_reminder:#{run.id}:H-30"))

      # Dedupe: jalan lagi hari yang sama tidak menggandakan.
      assert Thr.send_reminders(Date.add(@holiday, -30)).created == 0
      # Bukan jarak pengingat: tidak ada kabar baru.
      assert Thr.send_reminders(Date.add(@holiday, -20)).created == 0
      assert Thr.send_reminders(Date.add(@holiday, -7)).created >= 2
    end
  end

  describe "notifikasi, laporan, permission" do
    test "notifikasi terbit kategori thr tanpa nominal di email/in-app" do
      hr = hr_user()
      employee_user = user_with_role_fixture("karyawan")

      employee =
        employee_with_salary!(%{
          name: "Penerima Kabar",
          hire_date: ~D[2025-01-01],
          user_id: employee_user.id
        })

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)
      publish_thr!(run, hr)

      notification =
        Repo.one!(
          from n in Notification,
            where: n.event_type == "thr_payslip_published" and n.category == "thr"
        )

      assert notification.recipient_user_id == employee_user.id
      refute notification.body =~ "4.750.000"
      refute notification.email_body =~ "4.750.000"
      refute notification.email_body =~ "4750000"
      assert employee.id
    end

    test "laporan THR ekspor teraudit izin reports.export_payroll" do
      hr = hr_user()
      employee_with_salary!(%{name: "Laporan THR", hire_date: ~D[2026-07-20]})
      employee_with_salary!(%{name: "Belum Berhak Laporan", hire_date: ~D[2027-03-01]})

      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)
      publish_thr!(run, hr)

      assert Reports.permission_for("thr") == "reports.export_payroll"

      assert {:ok, built} =
               Reports.build_file(
                 "thr",
                 %{"format" => "xlsx", "thr_run_id" => to_string(run.id)},
                 hr
               )

      assert Enum.map(built.datasets, & &1.key) == ["thr", "thr_ringkasan", "thr_belum_berhak"]

      logs = Reports.log_export!(hr, built)
      assert length(logs) == 3
      assert Repo.aggregate(from(l in ExportLog, where: l.report == "thr"), :count) == 1

      assert {:ok, csv} =
               Reports.build_file(
                 "thr",
                 %{"format" => "csv", "dataset" => "karyawan", "thr_run_id" => to_string(run.id)},
                 hr
               )

      assert csv.binary =~ "Laporan THR"
      assert csv.binary =~ "3166666"

      assert {:ok, pdf} =
               Reports.build_file(
                 "thr",
                 %{"format" => "pdf", "thr_run_id" => to_string(run.id)},
                 hr
               )

      assert Enum.map(pdf.datasets, & &1.key) == ["thr_ringkasan"]
    end

    test "tanpa permission baru (43) dan baris THR tidak bisa manual" do
      assert length(Authorization.permission_keys()) == 45

      hr = hr_user()
      employee = employee_with_salary!(%{name: "Guard THR", hire_date: ~D[2025-01-01]})
      run = create_thr_run!(hr)
      assert {:ok, _} = Thr.generate_payslips(run, hr)
      publish_thr!(run, hr)

      {:ok, payroll_run} = Payroll.create_run(2027, 3, hr)
      assert {:ok, _} = Payroll.generate_payslips(payroll_run, hr)

      adjustment =
        Repo.get_by!(Adjustment, payroll_run_id: payroll_run.id, employee_id: employee.id)

      assert {:error, :thr_system_adjustment} =
               Payroll.create_adjustment(
                 payroll_run,
                 %{
                   "employee_id" => employee.id,
                   "label" => "THR manual",
                   "category" => "thr",
                   "kind" => "penambah",
                   "amount" => 100_000,
                   "reason" => "coba manual"
                 },
                 hr
               )

      assert {:error, :thr_system_adjustment} =
               Payroll.update_adjustment(adjustment, %{"amount" => 1}, hr)

      assert {:error, :thr_system_adjustment} =
               Payroll.delete_adjustment(adjustment, hr, "coba tarik")

      # Notifikasi modul tetap sehat.
      assert Notifications.categories() |> Enum.member?("thr")
    end
  end
end
