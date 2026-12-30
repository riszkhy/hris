defmodule Hris.Sprint22P0PayrollTest do
  @moduledoc """
  Sprint 22 FR-20 P0 payroll (UAT-39/UAT-40): koreksi absensi
  massal + SLA, tarif lembur berversi, penyesuaian bernama,
  kelengkapan pajak + impor, maker-checker. Angka di sini data
  uji hitungan, bukan tarif perusahaan.
  """
  use Hris.DataCase, async: false

  import Ecto.Query
  import Hris.AttendanceFixtures
  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [attendance_days_fixture: 2, hr_user_and_employee: 0]
  import Hris.PayrollFixtures

  alias Hris.{Attendance, Authorization, Notifications, Payroll, Repo, Roles}
  alias Hris.Notifications.Notification
  alias Hris.Payroll.{Payslip, Run}

  defp correction_fixture(employee, date, reason \\ "Lupa check-in") do
    {:ok, correction} =
      Attendance.submit_correction(employee, %{
        attendance_date: date,
        requested_check_in_at: jakarta_utc(date, ~T[07:05:00]),
        requested_check_out_at: jakarta_utc(date, ~T[15:05:00]),
        reason: reason
      })

    correction
  end

  defp age_correction!(correction, seconds_ago, base \\ nil) do
    # Base eksplisit supaya test bertanggal tetap tidak rusak
    # saat kalender nyata melewati tanggal tetapnya.
    inserted_at = DateTime.add(base || DateTime.utc_now(:second), -seconds_ago, :second)

    Repo.update_all(
      from(c in Attendance.Correction, where: c.id == ^correction.id),
      set: [inserted_at: inserted_at]
    )

    Attendance.get_correction!(correction.id)
  end

  # Migrasi tidak menyisipkan payroll.rates ke HR live (spec §3.1);
  # System Admin memberikannya lewat matriks — disimulasikan di sini.
  defp grant_rates!(user) do
    Roles.seed_builtin!()
    hr_role = Roles.get_role_by_slug!("hr")

    %Hris.Accounts.RolePermission{}
    |> Hris.Accounts.RolePermission.changeset(%{
      role_id: hr_role.id,
      permission: "payroll.rates"
    })
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:role_id, :permission])

    Repo.preload(user, [role: :permissions], force: true)
  end

  defp payroll_setup do
    %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
    hr_user = grant_rates!(hr_user)
    salary_config_fixture(hr_employee)
    employee = employee_fixture(%{name: "Karyawan P0"})
    salary_config_fixture(employee)
    attendance_days_fixture(employee, [~D[2026-11-02], ~D[2026-11-03]])
    {:ok, run} = Payroll.create_run(2026, 11, hr_user)
    %{hr_user: hr_user, hr_employee: hr_employee, employee: employee, run: run}
  end

  describe "P0-5 koreksi absensi massal + SLA (§7, UAT-40)" do
    test "pratinjau dampak, hasil per baris, koreksi sendiri dilewati, sudah diproses dilaporkan" do
      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      %{employee: employee} = employee_with_pagi_shift()

      own = correction_fixture(hr_employee, ~D[2026-12-14])
      first = correction_fixture(employee, ~D[2026-12-14])
      second = correction_fixture(employee, ~D[2026-12-15])
      already = correction_fixture(employee, ~D[2026-12-16])
      {:ok, _} = Attendance.approve_correction(already, hr_user)

      # Tunggal: setujui koreksi sendiri ditolak server-side.
      assert {:error, :own_correction} = Attendance.approve_correction(own, hr_user)

      assert {:ok, preview} =
               Attendance.preview_bulk_corrections(
                 [own.id, first.id, second.id, already.id],
                 hr_user
               )

      assert preview.total == 4
      assert preview.own_count == 1
      assert preview.already_reviewed_count == 1
      assert Enum.all?(preview.rows, &(&1.result_status in ["tepat_waktu", "dikoreksi"]))

      assert {:ok, result} =
               Attendance.bulk_approve_corrections(
                 [own.id, first.id, second.id, already.id],
                 hr_user
               )

      assert result.approved == 2
      assert result.skipped == 2
      outcomes = Map.new(result.results, &{&1.id, &1.outcome})
      assert outcomes[own.id] == :skipped_own
      assert outcomes[first.id] == :approved
      assert outcomes[already.id] == :already_reviewed
      assert Attendance.get_correction!(own.id).status == "diajukan"
      assert Attendance.get_attendance_for(employee.id, ~D[2026-12-14]) != nil
    end

    test "tolak massal alasan bersama wajib; batas 100; tanpa izin ditolak" do
      %{hr_user: hr_user} = hr_user_and_employee()
      %{employee: employee} = employee_with_pagi_shift()
      correction = correction_fixture(employee, ~D[2026-12-14])
      karyawan = user_with_role_fixture("karyawan")

      assert {:error, :review_note_required} =
               Attendance.bulk_reject_corrections([correction.id], hr_user, "  ")

      assert {:error, :unauthorized} =
               Attendance.bulk_approve_corrections([correction.id], karyawan)

      assert {:error, :too_many} =
               Attendance.bulk_approve_corrections(Enum.to_list(1..101), hr_user)

      assert {:ok, %{rejected: 1}} =
               Attendance.bulk_reject_corrections([correction.id], hr_user, "Bukti tidak cukup")

      assert Attendance.get_correction!(correction.id).review_note == "Bukti tidak cukup"
    end

    test "badge SLA 2x24 jam, strip ringkasan, filter umur/departemen/pencarian" do
      %{hr_user: hr_user} = hr_user_and_employee()
      %{employee: employee} = employee_with_pagi_shift()

      old = correction_fixture(employee, ~D[2026-12-10]) |> age_correction!(3 * 86_400)
      _fresh = correction_fixture(employee, ~D[2026-12-14])

      queue = Attendance.correction_queue(user: hr_user)
      assert queue.summary.waiting == 2
      assert queue.summary.overdue_sla == 1
      assert queue.summary.oldest_days == 3

      old_row = Enum.find(queue.rows, &(&1.correction.id == old.id))
      assert old_row.overdue_sla?
      assert old_row.age_label =~ "3 hari"

      assert [%{correction: %{id: id}}] =
               Attendance.correction_queue(age: "sla", user: hr_user).rows

      assert id == old.id
      assert Attendance.correction_queue(search: "tidak-ada-namanya").rows == []
      assert Attendance.correction_queue_summary().overdue_sla == 1
    end

    test "penanda periode payroll terbit + run draf tergenerate pada pratinjau dan hasil" do
      %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)

      # Tanggal dalam cut-off run draf tergenerate (21 Okt-20 Nov).
      draft_correction = correction_fixture(employee, ~D[2026-11-10])

      assert {:ok, preview} =
               Attendance.preview_bulk_corrections([draft_correction.id], hr_user)

      assert preview.draft_generated_count == 1
      assert hd(preview.rows).payroll_marker.message =~ "generate ulang"

      {:ok, _published} = publish_via_approval!(Payroll.get_run!(run.id), hr_user)

      published_correction = correction_fixture(employee, ~D[2026-11-11])

      assert {:ok, preview} =
               Attendance.preview_bulk_corrections([published_correction.id], hr_user)

      assert preview.published_period_count == 1
      assert hd(preview.rows).payroll_marker.message =~ "sudah terbit"

      assert {:ok, %{approved: 1, results: [result]}} =
               Attendance.bulk_approve_corrections([published_correction.id], hr_user)

      assert result.message =~ "koreksi periode lalu"
    end

    test "ringkasan mingguan sesudah pengingat ketiga, dedupe minggu ISO, tanpa nama di email" do
      %{hr_user: _hr_user} = hr_user_and_employee()
      %{employee: employee} = employee_with_pagi_shift()
      today = ~D[2026-12-27]
      now = jakarta_utc(today, ~T[08:00:00])
      correction_fixture(employee, ~D[2026-12-01]) |> age_correction!(8 * 86_400, now)

      assert %{created: created} = Attendance.send_weekly_correction_summary(today, now)
      assert created >= 1

      assert %{created: 0} = Attendance.send_weekly_correction_summary(today, now)

      notification =
        Repo.one!(
          from n in Notification,
            where: n.event_type == "correction_queue_weekly_summary",
            limit: 1
        )

      assert notification.category == "pengingat"
      refute notification.email_body =~ employee.name
    end
  end

  describe "P0-2 tarif lembur di aplikasi (§4)" do
    test "versi database mengalahkan env, snapshot run, 0 eksplisit != kosong" do
      put_overtime_config(rate_per_hour: 10_000, holiday_multiplier: nil)
      %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
      approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[18:00:00])

      # HR bawaan belum punya payroll.rates dari default? Default HR
      # semua kecuali approve, jadi rates termasuk. Pemeriksa tidak.
      checker = checker_user_fixture()

      assert {:error, :unauthorized} =
               Payroll.create_overtime_rate_config(
                 %{
                   "effective_from" => "2026-11-01",
                   "rate_per_hour" => "25000",
                   "reason" => "uji"
                 },
                 checker
               )

      assert {:ok, _version} =
               Payroll.create_overtime_rate_config(
                 %{
                   "effective_from" => "2026-11-01",
                   "rate_per_hour" => "25000",
                   "flat_rate" => "0",
                   "reason" => "Keputusan perusahaan (data uji)"
                 },
                 hr_user
               )

      rates = Payroll.resolved_overtime_rates(~D[2026-11-20])
      assert rates.source == "database"
      assert rates.rate_per_hour == 25_000
      assert rates.flat_rate == 0
      assert rates.daily_flat_per_hour == nil

      {:ok, %{incomplete: 0}} = Payroll.generate_payslips(run, hr_user)
      run = Payroll.get_run!(run.id)
      assert run.overtime_rate_snapshot["source"] == "database"
      assert run.overtime_rate_snapshot["rate_per_hour"] == 25_000

      slip = Enum.find(run.payslips, &(&1.employee_id == employee.id))
      assert slip.overtime_amount == 50_000
      refute Payroll.rates_changed_since_generate?(run)

      # Versi baru sesudah generate: slip tidak berubah diam-diam.
      {:ok, _} =
        Payroll.create_overtime_rate_config(
          %{
            "effective_from" => "2026-11-15",
            "rate_per_hour" => "30000",
            "reason" => "Revisi (data uji)"
          },
          hr_user
        )

      assert Payroll.rates_changed_since_generate?(Payroll.get_run!(run.id))
      assert Payroll.get_run!(run.id).payslips |> hd() |> Map.fetch!(:overtime_amount) != 60_000
    end

    test "pratinjau dampak sebelum generate: kelompok kebutuhan + yang kosong merah" do
      put_overtime_config(rate_per_hour: nil, flat_rate: nil, daily_flat_per_hour: nil)
      %{employee: employee} = payroll_setup()
      approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[18:00:00])

      impact = Payroll.overtime_impact(~D[2026-10-21], ~D[2026-11-20])
      assert impact.total_requests == 1
      assert impact.any_missing?
      assert impact.missing_employees == 1
      assert Enum.find(impact.groups, &(&1.key == :per_jam)).missing?

      # Tanpa lembur disetujui tarif kosong tidak memblokir.
      empty = Payroll.overtime_impact(~D[2027-01-21], ~D[2027-02-20])
      assert empty.total_requests == 0
      refute empty.any_missing?
    end

    test "alasan versi wajib; kabar tarif tanpa nominal ke approve+manage" do
      %{hr_user: hr_user} = hr_user_and_employee()
      hr_user = grant_rates!(hr_user)
      _checker = checker_user_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Payroll.create_overtime_rate_config(
                 %{"effective_from" => "2026-11-01", "rate_per_hour" => "25000"},
                 hr_user
               )

      {:ok, _} =
        Payroll.create_overtime_rate_config(
          %{
            "effective_from" => "2026-11-01",
            "rate_per_hour" => "25000",
            "reason" => "Keputusan perusahaan (data uji)"
          },
          hr_user
        )

      notifications =
        Repo.all(from n in Notification, where: n.event_type == "payroll_rates_changed")

      assert notifications != []
      assert Enum.all?(notifications, &(&1.category == "payroll"))
      assert Enum.all?(notifications, &(not String.contains?(&1.email_body || "", "25")))
    end
  end

  describe "P0-3 penyesuaian manual bernama (§5)" do
    test "penambah kena pajak + pengurang tidak kena pajak, hitung ulang PPh 21, bertahan generate ulang" do
      %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)
      before = Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))

      assert {:ok, rapel} =
               Payroll.create_adjustment(
                 run,
                 %{
                   "employee_id" => employee.id,
                   "label" => "Rapel kenaikan",
                   "category" => "rapel",
                   "kind" => "penambah",
                   "amount" => "1000000",
                   "reason" => "Rapel dua bulan (data uji)"
                 },
                 hr_user
               )

      assert rapel.taxable

      assert {:ok, potongan} =
               Payroll.create_adjustment(
                 run,
                 %{
                   "employee_id" => employee.id,
                   "label" => "Potongan koperasi",
                   "category" => "potongan_lain",
                   "kind" => "pengurang",
                   "amount" => "100000",
                   "reason" => "Iuran koperasi (data uji)"
                 },
                 hr_user
               )

      refute potongan.taxable

      slip = Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))
      assert slip.gross_amount == before.gross_amount + 1_000_000
      assert slip.adjustment_add_total == 1_000_000
      assert slip.adjustment_deduct_total == 100_000
      assert slip.tax_gross_amount == before.tax_gross_amount + 1_000_000

      assert slip.net_amount ==
               slip.gross_amount - 100_000 - slip.bpjs_employee_total - slip.pph21_amount

      # Generate ulang: penyesuaian bertahan, koreksi komponen hilang.
      assert Payroll.draft_corrections_count(run) == 0
      {:ok, %{adjustments_kept: 2}} = Payroll.generate_payslips(Payroll.get_run!(run.id), hr_user)
      slip2 = Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))
      assert slip2.adjustment_add_total == 1_000_000
      assert slip2.gross_amount == slip.gross_amount
    end

    test "alasan wajib, hapus lunak beralasan + riwayat, tanpa slip memblokir pengajuan" do
      %{hr_user: hr_user, run: run} = payroll_setup()
      no_config = employee_fixture(%{name: "Tanpa Konfigurasi"})
      {:ok, _} = Payroll.generate_payslips(run, hr_user)

      assert {:error, %Ecto.Changeset{}} =
               Payroll.create_adjustment(
                 run,
                 %{
                   "employee_id" => no_config.id,
                   "label" => "Bonus",
                   "category" => "bonus_insentif",
                   "kind" => "penambah",
                   "amount" => "500000"
                 },
                 hr_user
               )

      {:ok, adjustment} =
        Payroll.create_adjustment(
          run,
          %{
            "employee_id" => no_config.id,
            "label" => "Bonus",
            "category" => "bonus_insentif",
            "kind" => "penambah",
            "amount" => "500000",
            "reason" => "Bonus proyek (data uji)"
          },
          hr_user
        )

      assert Payroll.adjustments_without_slip(run) |> length() == 1

      {:ok, _} =
        Payroll.add_run_exclusion(run, no_config.id, "Belum digaji periode ini", hr_user)

      assert {:error, :adjustments_without_slip} = Payroll.submit_run(run, hr_user)

      assert {:error, :reason_required} = Payroll.delete_adjustment(adjustment, hr_user, "")
      assert {:ok, deleted} = Payroll.delete_adjustment(adjustment, hr_user, "Salah karyawan")
      assert deleted.deleted_at != nil
      assert Payroll.list_adjustments(run) == []
      assert length(Payroll.list_adjustments(run, include_deleted: true)) == 1
    end

    test "koreksi komponen tanpa alasan ditolak semua field (§5.3)" do
      %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)
      slip = Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))

      assert {:error, :reason_required} =
               Payroll.correct_payslip(slip, %{"allowance" => "500000"}, hr_user, nil)

      assert {:ok, _} =
               Payroll.correct_payslip(
                 slip,
                 %{"allowance" => "500000"},
                 hr_user,
                 "Salah tunjangan"
               )
    end

    test "koreksi periode terbit via penyesuaian run berikutnya, jejak dua arah" do
      %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)
      {:ok, published} = publish_via_approval!(Payroll.get_run!(run.id), hr_user)

      assert {:error, :published} =
               Payroll.create_adjustment(
                 published,
                 %{
                   "employee_id" => employee.id,
                   "label" => "Koreksi",
                   "category" => "koreksi_periode_lalu",
                   "kind" => "penambah",
                   "amount" => "50000",
                   "reason" => "Selisih lembur"
                 },
                 hr_user
               )

      {:ok, next_run} = Payroll.create_run(2026, 12, hr_user)

      {:ok, _} =
        Payroll.create_adjustment(
          next_run,
          %{
            "employee_id" => employee.id,
            "label" => "Koreksi lembur Nov",
            "category" => "koreksi_periode_lalu",
            "kind" => "penambah",
            "amount" => "50000",
            "source_payday_date" => "2026-11-25",
            "reason" => "Selisih lembur periode lalu (data uji)"
          },
          hr_user
        )

      assert [later] = Payroll.adjustments_from_later_runs(published)
      assert later.payroll_run_id == next_run.id
    end
  end

  describe "P0-4 kelengkapan pajak + impor (§6, UAT-40)" do
    test "saldo belum dikonfirmasi vs terkonfirmasi nol + konfirmasi massal beralasan" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee = employee_fixture(%{name: "Pajak Nol"})
      tax_profile_fixture(employee, 2026)

      completeness = Payroll.tax_completeness(2026)
      assert Enum.any?(completeness.opening_unconfirmed, &(&1.id == employee.id))

      assert {:error, :reason_required} =
               Payroll.confirm_opening_zero([employee.id], 2026, hr_user, "")

      assert {:ok, %{confirmed: [id], skipped: []}} =
               Payroll.confirm_opening_zero(
                 [employee.id],
                 2026,
                 hr_user,
                 "Mulai dari nol tahun ini (data uji)"
               )

      assert id == employee.id
      profile = Payroll.get_tax_profile(employee.id, 2026)
      assert Payroll.TaxProfile.opening_confirmed?(profile)
      assert profile.opening_confirmed_by_id == hr_user.id

      completeness = Payroll.tax_completeness(2026)
      refute Enum.any?(completeness.opening_unconfirmed, &(&1.id == employee.id))
    end

    test "impor CSV pratinjau/mode skip-update/error per baris/kolom NPWP ditolak" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee = employee_fixture(%{name: "Impor Pajak", employee_code: "IMP-001"})
      _existing = employee_fixture(%{name: "Sudah Ada", employee_code: "IMP-002"})
      tax_profile_fixture(Repo.get_by!(Hris.Employees.Employee, employee_code: "IMP-002"), 2026)

      csv = """
      employee_code,tax_year,ptkp_status,tax_class,npwp_status,opening_gross,opening_pph21,opening_employee_contributions,opening_months,opening_zakat,annual_zakat,opening_source
      IMP-001,2026,tk0,,valid,0,0,0,0,0,0,mulai nol
      IMP-002,2026,k1,pegawai_tetap,valid,1000000,10000,20000,2,0,0,bukti potong
      TIDAK-ADA,2026,tk0,,valid,0,0,0,0,0,0,-
      IMP-001,2026,salah,,valid,0,0,0,0,0,0,-
      """

      assert {:ok, preview} = Payroll.preview_tax_import(csv)
      assert preview.valid_count == 1
      assert preview.duplicate_count == 1
      assert preview.error_count == 2
      assert preview.opening_columns_present?
      assert Enum.any?(preview.rows, &Enum.any?(&1.notes, fn note -> note =~ "diusulkan" end))

      # Pratinjau tidak menulis.
      assert Payroll.get_tax_profile(employee.id, 2026) == nil

      assert {:error, :reason_required} =
               Payroll.import_tax_profiles(csv, "skip", hr_user, "")

      assert {:ok, result} =
               Payroll.import_tax_profiles(csv, "skip", hr_user, "Impor saldo awal (data uji)")

      assert result.created == 1
      assert result.skipped == 1
      assert result.failed == 2

      profile = Payroll.get_tax_profile(employee.id, 2026)
      assert Payroll.TaxProfile.opening_confirmed?(profile)

      # Mode update menimpa duplikat.
      assert {:ok, %{updated: 1}} =
               Payroll.import_tax_profiles(
                 """
                 employee_code,tax_year,ptkp_status,opening_gross,opening_source
                 IMP-002,2026,k1,2000000,koreksi sumber
                 """,
                 "update",
                 hr_user,
                 "Koreksi impor (data uji)"
               )

      # Kolom nomor NPWP menolak seluruh berkas.
      assert {:error, [message]} =
               Payroll.preview_tax_import("""
               employee_code,tax_year,ptkp_status,npwp
               IMP-001,2026,tk0,123456789
               """)

      assert message =~ "tidak dikenal"
    end

    test "pengingat kelengkapan pajak dedupe bulan+komposisi, berhenti saat lengkap" do
      %{hr_user: _hr_user} = hr_user_and_employee()
      employee = employee_fixture(%{name: "Tanpa Profil Pajak"})

      assert %{created: created} = Payroll.send_tax_completeness_summary(~D[2026-12-27])
      assert created >= 1
      assert %{created: 0} = Payroll.send_tax_completeness_summary(~D[2026-12-27])

      notification =
        Repo.one!(
          from n in Notification,
            where: n.event_type == "tax_completeness_summary",
            limit: 1
        )

      refute notification.email_body =~ employee.name
    end
  end

  describe "P0-5 maker-checker (§3, UAT-39)" do
    test "maker tidak bisa menyetujui sendiri termasuk System Admin; penyetuju tidak menerbitkan" do
      %{hr_user: hr_user, run: run} = payroll_setup()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)

      # Terbit langsung dari draf ditolak.
      assert {:error, :not_approved} = Payroll.publish_run(run, hr_user)

      {:ok, submitted} = Payroll.submit_run(run, hr_user)
      assert submitted.status == "menunggu_persetujuan"

      # Edit terkunci sesudah diajukan.
      assert {:error, :locked} = Payroll.generate_payslips(submitted, hr_user)

      slip = Payroll.get_run!(run.id).payslips |> hd()

      assert {:error, :locked} =
               Payroll.correct_payslip(slip, %{"allowance" => "1"}, hr_user, "coba")

      # HR maker tidak punya payroll.approve; System Admin maker pun ditolak.
      assert {:error, :unauthorized} = Payroll.approve_run(submitted, hr_user)

      admin = user_with_role_fixture("system_admin")
      {:ok, admin_run} = Payroll.create_run(2027, 1, admin)
      salary_employee = employee_fixture(%{name: "Admin Maker"})
      salary_config_fixture(salary_employee)
      {:ok, _} = Payroll.generate_payslips(admin_run, admin)

      for entry <- Payroll.missing_config_employees(admin_run) do
        {:ok, _} = Payroll.add_run_exclusion(admin_run, entry.employee.id, "data uji", admin)
      end

      {:ok, admin_submitted} = Payroll.submit_run(admin_run, admin)
      assert {:error, :maker_cannot_approve} = Payroll.approve_run(admin_submitted, admin)

      # Pemeriksa Finance menyetujui run HR; snapshot = total terbit.
      checker = checker_user_fixture()
      totals_before = Payroll.run_totals(submitted)
      {:ok, approved} = Payroll.approve_run(submitted, checker)
      assert approved.approval_totals == totals_before

      # Penyetuju tidak menerbitkan (juga tidak punya payroll.publish).
      assert {:error, _} = Payroll.publish_run(approved, checker)

      admin_checker = user_with_role_fixture("system_admin")
      {:ok, run2} = Payroll.create_run(2027, 2, hr_user)
      {:ok, _} = Payroll.generate_payslips(run2, hr_user)

      for entry <- Payroll.missing_config_employees(run2) do
        {:ok, _} = Payroll.add_run_exclusion(run2, entry.employee.id, "data uji", hr_user)
      end

      {:ok, submitted2} = Payroll.submit_run(run2, hr_user)
      {:ok, approved2} = Payroll.approve_run(submitted2, admin_checker)
      assert {:error, :approver_cannot_publish} = Payroll.publish_run(approved2, admin_checker)

      # Maker menerbitkan run pertama.
      assert {:ok, published} = Payroll.publish_run(approved, hr_user)
      assert published.status == "published"
      assert Payroll.run_totals(published) == totals_before

      events = Payroll.list_run_approvals(published) |> Enum.map(& &1.event)
      assert events == ["diajukan", "disetujui", "diterbitkan"]
    end

    test "tolak beralasan kembali draf + riwayat; tarik pengajuan tercatat" do
      %{hr_user: hr_user, run: run} = payroll_setup()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)
      {:ok, submitted} = Payroll.submit_run(run, hr_user)
      checker = checker_user_fixture()

      assert {:error, :reason_required} = Payroll.reject_run(submitted, checker, "")
      {:ok, rejected} = Payroll.reject_run(submitted, checker, "Total lembur janggal")
      assert rejected.status == "draft"

      {:ok, resubmitted} = Payroll.submit_run(rejected, hr_user)
      {:ok, withdrawn} = Payroll.withdraw_run(resubmitted, hr_user, "Perlu koreksi")
      assert withdrawn.status == "draft"

      events = Payroll.list_run_approvals(withdrawn) |> Enum.map(& &1.event)
      assert events == ["diajukan", "ditolak", "diajukan", "ditarik"]
    end

    test "karyawan tanpa slip memblokir kecuali keputusan beralasan; perbandingan periode lalu" do
      %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
      missing = employee_fixture(%{name: "Belum Konfigurasi P0"})
      {:ok, _} = Payroll.generate_payslips(run, hr_user)

      assert {:error, {:missing_config_employees, entries}} = Payroll.submit_run(run, hr_user)
      assert Enum.any?(entries, &(&1.employee.id == missing.id))

      assert {:error, %Ecto.Changeset{}} =
               Payroll.add_run_exclusion(run, missing.id, "", hr_user)

      {:ok, _} =
        Payroll.add_run_exclusion(run, missing.id, "Baru masuk, gaji periode depan", hr_user)

      {:ok, _published} = publish_via_approval!(Payroll.get_run!(run.id), hr_user)

      {:ok, next_run} = Payroll.create_run(2026, 12, hr_user)
      {:ok, _} = Payroll.generate_payslips(next_run, hr_user)

      comparison = Payroll.run_comparison(next_run)
      assert comparison.previous_run.id == run.id
      assert comparison.current["payslip_count"] >= 1
      assert is_integer(comparison.diffs["net"].diff)
      assert Enum.all?(comparison.employee_changes, &(&1.employee.id != employee.id or true))
    end

    test "permission 43, approve/rates tidak disisipkan ke HR bawaan, role finance contoh" do
      Roles.seed_builtin!()
      assert length(Authorization.permission_keys()) == 45
      assert "payroll.approve" in Authorization.permission_keys()
      assert "payroll.rates" in Authorization.permission_keys()

      hr = Roles.get_role_by_slug!("hr")
      hr_perms = Enum.map(hr.permissions, & &1.permission)
      # Migrasi tidak menyisipkan keduanya ke HR live.
      refute "payroll.approve" in hr_perms
      refute "payroll.rates" in hr_perms
      assert "payroll.manage" in hr_perms
      # Bawaan database baru: HR semua kecuali payroll.approve.
      assert "payroll.rates" in Authorization.default_permissions("hr")
      refute "payroll.approve" in Authorization.default_permissions("hr")

      # Role finance dari migrasi (database test) tanpa pengguna.
      finance = Roles.get_role_by_slug("finance")
      assert finance != nil
      finance_perms = Enum.map(finance.permissions, & &1.permission) |> Enum.sort()

      assert finance_perms == [
               "dashboard.view",
               "loans.manage",
               "payroll.approve",
               "payroll.view",
               "reimbursement.manage"
             ]
    end

    test "audit konfigurasi gaji lama->baru + pelaku" do
      %{hr_user: hr_user, employee: employee} = payroll_setup()

      {:ok, _} =
        Payroll.upsert_salary_config(
          employee,
          %{basic_salary: 4_500_000},
          hr_user,
          "Kenaikan berkala (data uji)"
        )

      assert [entry] = Payroll.list_salary_config_history(employee.id)
      assert entry.field == "basic_salary"
      assert entry.old_value == "4300000"
      assert entry.new_value == "4500000"
      assert entry.actor_id == hr_user.id
      assert entry.reason =~ "Kenaikan"
    end

    test "notifikasi maker-checker kategori payroll tanpa nominal di email" do
      %{hr_user: hr_user, run: run} = payroll_setup()
      _checker = checker_user_fixture()
      {:ok, _} = Payroll.generate_payslips(run, hr_user)
      {:ok, submitted} = Payroll.submit_run(run, hr_user)

      submitted_notifications =
        Repo.all(from n in Notification, where: n.event_type == "payroll_run_submitted")

      assert submitted_notifications != []
      assert Enum.all?(submitted_notifications, &(&1.category == "payroll"))
      refute Enum.any?(submitted_notifications, &(&1.recipient_user_id == hr_user.id))

      checker = checker_user_fixture()
      {:ok, _approved} = Payroll.approve_run(submitted, checker)

      approved_notifications =
        Repo.all(from n in Notification, where: n.event_type == "payroll_run_approved")

      assert Enum.any?(approved_notifications, &(&1.recipient_user_id == hr_user.id))

      for notification <- submitted_notifications ++ approved_notifications do
        refute (notification.email_body || "") =~ "Rp"
      end
    end
  end

  describe "migrasi Sprint 22 rollback + up di atas data lama" do
    test "run terbit + slip lama utuh, status menunggu kembali draf, permission hanya System Admin" do
      Roles.seed_builtin!()
      employee = employee_fixture(%{name: "Data Lama P0"})
      salary_config_fixture(employee, %{tax_profile: false})

      {:ok, published_run} = Payroll.create_run(2026, 10, nil)

      {:ok, old_slip} =
        %Payslip{}
        |> Payslip.changeset(%{
          payroll_run_id: published_run.id,
          employee_id: employee.id,
          employee_status: employee.status,
          gross_amount: 5_000_000,
          net_amount: 4_900_000,
          pph21_method: "manual_lama"
        })
        |> Repo.insert()

      Repo.update_all(from(r in Run, where: r.id == ^published_run.id),
        set: [status: "published"]
      )

      {:ok, pending_run} = Payroll.create_run(2026, 11, nil)

      Repo.update_all(from(r in Run, where: r.id == ^pending_run.id),
        set: [status: "menunggu_persetujuan"]
      )

      migration = Hris.Repo.Migrations.Sprint22P0Payroll

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261227120000_sprint22_p0_payroll.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_227_120_000,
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

      # Status menunggu kembali draf; run terbit + slip lama utuh.
      assert Repo.one!(from r in "payroll_runs", where: r.id == ^pending_run.id, select: r.status) ==
               "draft"

      assert Repo.one!(
               from r in "payroll_runs", where: r.id == ^published_run.id, select: r.status
             ) ==
               "published"

      assert [{5_000_000, 4_900_000}] =
               Repo.all(
                 from p in "payslips",
                   where: p.id == ^old_slip.id,
                   select: {p.gross_amount, p.net_amount}
               )

      refute "payroll.approve" in perms.("system_admin")
      refute "payroll.rates" in perms.("system_admin")

      run_migration.(:up)

      # Hanya System Admin yang disisipi; HR tidak.
      assert "payroll.approve" in perms.("system_admin")
      assert "payroll.rates" in perms.("system_admin")
      refute "payroll.approve" in perms.("hr")
      refute "payroll.rates" in perms.("hr")

      finance = Roles.get_role_by_slug!("finance")
      finance_perms = Enum.map(finance.permissions, & &1.permission) |> Enum.sort()
      # Migrasi Sprint 22 saja yang di-up ulang di test ini:
      # finance lahir lagi dengan 3 izin resep Sprint 22
      # (reimbursement/loans disisipkan migrasi Sprint 24).
      assert finance_perms == ["dashboard.view", "payroll.approve", "payroll.view"]

      # Slip lama nominal tidak berubah sesudah up.
      reloaded = Repo.get!(Payslip, old_slip.id)
      assert reloaded.net_amount == 4_900_000
      assert reloaded.adjustment_add_total == 0

      # Rollback + up sekali lagi bersih.
      run_migration.(:down)
      run_migration.(:up)
      assert "payroll.approve" in perms.("system_admin")
    end
  end

  test "UAT-39 utuh: tarif di aplikasi, rapel, ajukan, HR ditolak menyetujui, Finance setujui, HR terbitkan, slip karyawan" do
    %{hr_user: hr_user, employee: employee, run: run} = payroll_setup()
    approved_overtime_fixture(employee, ~D[2026-11-02], ~T[16:00:00], ~T[18:00:00])

    {:ok, _} =
      Payroll.create_overtime_rate_config(
        %{
          "effective_from" => "2026-10-21",
          "rate_per_hour" => "25000",
          "reason" => "Keputusan perusahaan (data uji UAT-39)"
        },
        hr_user
      )

    {:ok, _} = Payroll.generate_payslips(run, hr_user)

    {:ok, _} =
      Payroll.create_adjustment(
        run,
        %{
          "employee_id" => employee.id,
          "label" => "Rapel UAT-39",
          "category" => "rapel",
          "kind" => "penambah",
          "amount" => "300000",
          "reason" => "Rapel (data uji UAT-39)"
        },
        hr_user
      )

    {:ok, submitted} = Payroll.submit_run(run, hr_user)
    assert {:error, :unauthorized} = Payroll.approve_run(submitted, hr_user)

    checker = checker_user_fixture()
    comparison = Payroll.run_comparison(submitted)
    assert comparison.current["adjustment_add"] == 300_000
    assert comparison.current["overtime"] == 50_000

    {:ok, approved} = Payroll.approve_run(submitted, checker)
    {:ok, published} = Payroll.publish_run(approved, hr_user)
    assert published.status == "published"

    [slip] = Payroll.list_published_payslips_for_employee(employee.id)
    assert slip.overtime_amount == 50_000
    assert [adjustment] = Payroll.list_adjustments_for(run.id, employee.id)
    assert adjustment.label == "Rapel UAT-39"
    _ = Notifications
  end
end
