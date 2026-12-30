defmodule Hris.LoansTest do
  use Hris.DataCase, async: false

  import Ecto.Query
  import Hris.EmployeesFixtures
  import Hris.LoanFixtures
  import Hris.PayrollFixtures
  import Hris.ReimbursementFixtures, only: [receipt_file: 0, receipt_file: 1]

  alias Hris.{Authorization, Loans, Notifications, Payroll, Repo, Reports}
  alias Hris.Loans.{Config, Loan, Repayment}
  alias Hris.Notifications.Notification
  alias Hris.Payroll.{Adjustment, Payslip}

  @today ~D[2026-12-30]

  defp run!(year, month, maker) do
    {:ok, run} = Payroll.create_run(year, month, maker)
    {:ok, result} = Payroll.generate_payslips(run, maker)
    {Repo.get!(Payroll.Run, run.id), result}
  end

  defp loan_adjustments(run_id) do
    Repo.all(
      from a in Adjustment,
        where: a.payroll_run_id == ^run_id and a.category == "cicilan_kasbon",
        order_by: a.id
    )
  end

  describe "konfigurasi batas" do
    test "kosong default belum dikonfigurasi, seed idempoten tanpa menimpa suntingan" do
      config = Loans.seed_default_config!()
      assert Config.unconfigured?(config)
      assert config.agreement_mode == "aplikasi"

      hr = hr_user()
      {:ok, updated} = Loans.update_config(hr, %{"max_amount" => "2000000"})
      assert updated.max_amount == 2_000_000

      again = Loans.seed_default_config!()
      assert again.max_amount == 2_000_000
      assert Repo.aggregate(Config, :count) == 1
    end

    test "update konfigurasi hanya loans.manage, kosong kembali belum dikonfigurasi" do
      {user, _employee} = employee_with_user!()
      assert {:error, :unauthorized} = Loans.update_config(user, %{"max_amount" => "1"})

      hr = hr_user()
      {:ok, _} = Loans.update_config(hr, %{"max_amount" => "2000000"})
      {:ok, cleared} = Loans.update_config(hr, %{"max_amount" => ""})
      assert is_nil(cleared.max_amount)
      assert Config.unconfigured?(cleared)
    end

    test "batas terisi menolak di atas batas: nominal, tenor, masa kerja, aktif bersamaan" do
      {user, employee} = employee_with_user!(%{hire_date: ~D[2026-06-01]})
      hr = hr_user()

      {:ok, _} =
        Loans.update_config(hr, %{
          "max_amount" => "1000000",
          "max_tenor_months" => "6",
          "min_tenure_months" => "12",
          "max_active_loans" => "1"
        })

      assert {:error, {:over_max_amount, 1_000_000}} =
               Loans.create_loan(user, employee, loan_attrs(%{"amount" => 1_500_000}),
                 today: @today
               )

      assert {:error, {:over_max_tenor, 6}} =
               Loans.create_loan(user, employee, loan_attrs(%{"tenor_months" => 12}),
                 today: @today
               )

      # Masa kerja Jun->Des 2026 = 6 bulan < 12.
      assert {:error, {:tenure_below_min, 12, 6}} =
               Loans.create_loan(user, employee, loan_attrs(), today: @today)

      {:ok, _} =
        Loans.update_config(hr, %{
          "max_amount" => "1000000",
          "max_tenor_months" => "6",
          "min_tenure_months" => "",
          "max_active_loans" => "1"
        })

      _first = active_loan_fixture(user, employee)

      # Satu aktif, batas 1: pengajuan kedua ditolak batas
      # aktif bersamaan.
      assert {:error, {:over_max_active, 1}} =
               Loans.create_loan(user, employee, loan_attrs(%{"amount" => 300_000}),
                 today: @today
               )
    end

    test "kelipatan gaji pokok: gaji belum dikonfigurasi ditolak jujur, di atas kelipatan ditolak" do
      {user, employee} = employee_with_user!()
      hr = hr_user()
      {:ok, _} = Loans.update_config(hr, %{"max_salary_multiple" => "1.5"})

      assert {:error, :basic_salary_not_configured} =
               Loans.create_loan(user, employee, loan_attrs(), today: @today)

      salary_config_fixture(employee)
      # 1.5 x 4.300.000 = 6.450.000
      assert {:error, {:over_salary_multiple, _multiple, 6_450_000}} =
               Loans.create_loan(user, employee, loan_attrs(%{"amount" => 7_000_000}),
                 today: @today
               )

      assert {:ok, _loan} =
               Loans.create_loan(user, employee, loan_attrs(%{"amount" => 6_000_000}),
                 today: @today
               )
    end
  end

  describe "pengajuan" do
    test "simulasi jadwal rata sisa pembulatan cicilan terakhir" do
      schedule = Loans.schedule(1_000_000, 3, ~D[2027-01-25])
      assert Enum.map(schedule, & &1.amount) == [333_333, 333_333, 333_334]
      assert Enum.map(schedule, & &1.period) == [~D[2027-01-25], ~D[2027-02-25], ~D[2027-03-25]]
      assert List.last(schedule).remaining_after == 0
    end

    test "alasan wajib, periode lampau ditolak, harian/probation boleh, HR atas nama" do
      {user, employee} = employee_with_user!(%{status: "harian"})

      assert {:error, :reason_required} =
               Loans.create_loan(user, employee, loan_attrs(%{"reason" => ""}), today: @today)

      assert {:error, {:start_period_past, ~D[2027-01-25]}} =
               Loans.create_loan(user, employee, loan_attrs(%{"start_period" => "2026-12"}),
                 today: @today
               )

      assert {:ok, loan} = Loans.create_loan(user, employee, loan_attrs(), today: @today)
      assert loan.status == "menunggu_pemeriksaan"

      {prob_user, prob_employee} =
        employee_with_user!(%{probation_until: ~D[2027-03-01]})

      assert {:ok, _prob_loan} =
               Loans.create_loan(prob_user, prob_employee, loan_attrs(), today: @today)

      refute loan.input_by_hr

      other = employee_fixture()
      hr = hr_user()

      assert {:ok, on_behalf} =
               Loans.create_loan(hr, other, loan_attrs(), input_by_hr: true, today: @today)

      assert on_behalf.input_by_hr
      assert on_behalf.submitted_by_id == hr.id

      # Karyawan biasa tidak bisa input atas nama orang lain.
      assert {:error, :unauthorized} =
               Loans.create_loan(user, other, loan_attrs(), input_by_hr: true, today: @today)
    end

    test "akses hanya pemilik + loans.manage, atasan tidak pernah" do
      {supervisor_user, supervisor} = employee_with_user!(%{name: "Atasan"})
      {user, employee} = employee_with_user!(%{supervisor_id: supervisor.id})
      loan = loan_fixture(user, employee)

      assert Loans.access(user, loan) == :owner
      assert Loans.access(hr_user(), loan) == :manage
      assert Loans.access(supervisor_user, loan) == :none
      refute Loans.can_view_file?(supervisor_user, loan)

      # Atasan tidak menerima notifikasi kasbon.
      supervisor_id = supervisor_user.id

      refute Repo.exists?(
               from n in Notification,
                 where: n.recipient_user_id == ^supervisor_id and n.category == "kasbon"
             )
    end
  end

  describe "persetujuan dua orang + kesepakatan + pencairan" do
    test "pemeriksa != penyetuju, anti kasbon sendiri, ubah beralasan jadwal ulang" do
      {user, employee} = employee_with_user!()
      loan = loan_fixture(user, employee)
      hr = hr_user()

      {:ok, loan} = Loans.review_loan(loan, hr)
      assert {:error, :reviewer_cannot_approve} = Loans.approve_loan(loan, hr, %{})

      finance = finance_user()

      assert {:error, :change_reason_required} =
               Loans.approve_loan(loan, finance, %{"approved_amount" => "600000"})

      {:ok, loan} =
        Loans.approve_loan(loan, finance, %{
          "approved_amount" => "600000",
          "approved_tenor_months" => "2",
          "change_reason" => "Kemampuan potong dinilai cukup 2 bulan"
        })

      assert loan.status == "menunggu_kesepakatan"
      assert Loan.final_amount(loan) == 600_000
      assert Enum.map(Loans.loan_schedule(loan), & &1.amount) == [300_000, 300_000]

      # Kasbon HR sendiri tidak bisa diperiksa/disetujui sendiri.
      hr_employee = employee_fixture(%{user_id: hr.id})
      own = loan_fixture(hr, hr_employee)
      assert {:error, :cannot_approve_own} = Loans.review_loan(own, hr)
    end

    test "tolak beralasan + riwayat; batal sebelum cair, sesudah cair tidak bisa" do
      {user, employee} = employee_with_user!()
      loan = loan_fixture(user, employee)

      assert {:error, :reason_required} = Loans.reject_loan(loan, hr_user(), "")
      {:ok, rejected} = Loans.reject_loan(loan, hr_user(), "Batas internal tercapai")
      assert rejected.status == "ditolak"
      assert Enum.any?(Loans.get_loan!(rejected.id).history, &(&1.event == "ditolak"))

      loan2 = loan_fixture(user, employee)
      {:ok, cancelled} = Loans.cancel_loan(loan2, user, "Tidak jadi perlu")
      assert cancelled.status == "dibatalkan"

      active = active_loan_fixture(user, employee)
      assert {:error, :invalid_status} = Loans.cancel_loan(active, user, "batal")
      refute function_exported?(Loans, :delete_loan, 2)
    end

    test "kesepakatan aplikasi tercatat siapa/kapan, ringkasan tanpa alasan, cair aktif" do
      {user, employee} = employee_with_user!()
      loan = loan_fixture(user, employee)
      {:ok, loan} = Loans.review_loan(loan, hr_user())
      {:ok, loan} = Loans.approve_loan(loan, finance_user(), %{})

      # Belum kesepakatan: belum bisa cair.
      assert {:error, :invalid_status} =
               Loans.disburse_loan(
                 loan,
                 hr_user(),
                 %{"disbursed_on" => "2026-12-30", "disbursement_method" => "transfer"},
                 nil
               )

      {:ok, loan} = Loans.agree_agreement(loan, user)
      assert loan.status == "siap_cair"
      assert loan.agreement_agreed_by_id == user.id
      assert loan.agreement_agreed_at

      text = Loans.agreement_text(loan)
      assert text =~ "Rp 900.000"
      assert text =~ "Cicilan ke-1 dari 3"
      assert text =~ "50%"
      assert text =~ "pesangon/kompensasi"
      refute text =~ "Keperluan keluarga"

      {:ok, active} =
        Loans.disburse_loan(
          loan,
          hr_user(),
          %{"disbursed_on" => "2026-12-30", "disbursement_method" => "transfer"},
          receipt_file("bukti-cair.pdf")
        )

      assert active.status == "aktif"
      assert active.outstanding_amount == 900_000
      assert active.disbursement_proof_storage_key
    end

    test "mode tanda tangan + keduanya ditegakkan dari snapshot konfigurasi" do
      hr = hr_user()
      {:ok, _} = Loans.update_config(hr, %{"agreement_mode" => "tanda_tangan"})

      {user, employee} = employee_with_user!()
      loan = loan_fixture(user, employee)
      {:ok, loan} = Loans.review_loan(loan, hr_user())
      {:ok, loan} = Loans.approve_loan(loan, finance_user(), %{})
      assert loan.agreement_mode == "tanda_tangan"

      {:ok, loan} = Loans.agree_agreement(loan, user)
      assert loan.status == "menunggu_kesepakatan"

      {:ok, loan} = Loans.upload_signature(loan, user, receipt_file("tanda-tangan.pdf"))
      assert loan.status == "siap_cair"
      assert loan.signature_storage_key

      {:ok, _} = Loans.update_config(hr, %{"agreement_mode" => "keduanya"})
      {user2, employee2} = employee_with_user!()
      loan2 = loan_fixture(user2, employee2)
      {:ok, loan2} = Loans.review_loan(loan2, hr_user())
      {:ok, loan2} = Loans.approve_loan(loan2, finance_user(), %{})
      {:ok, loan2} = Loans.upload_signature(loan2, user2, receipt_file())
      assert loan2.status == "menunggu_kesepakatan"
      {:ok, loan2} = Loans.agree_agreement(loan2, user2)
      assert loan2.status == "siap_cair"
    end
  end

  describe "UAT-45 cicilan payroll" do
    test "cicilan otomatis 3 periode, sisa berkurang hanya saat terbit, idempoten" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      loan = active_loan_fixture(user, employee)
      maker = hr_user()

      {run1, result} = run!(2027, 1, maker)
      assert result.loan_installments_created == 1
      assert result.loan_installments_capped == 0

      [adjustment] = loan_adjustments(run1.id)
      assert adjustment.label == "Cicilan kasbon (ke-1 dari 3)"
      assert adjustment.kind == "pengurang"
      assert adjustment.amount == 300_000
      refute adjustment.taxable
      assert adjustment.pasal63
      assert Adjustment.pasal63?(adjustment)

      # Sisa belum berkurang sebelum terbit.
      assert Loans.get_loan!(loan.id).outstanding_amount == 900_000

      # Generate ulang tidak dobel.
      {:ok, again} = Payroll.generate_payslips(run1, maker)
      assert again.loan_installments_created == 0
      assert length(loan_adjustments(run1.id)) == 1

      {:ok, _published} = publish_via_approval!(run1, maker)
      loan = Loans.get_loan!(loan.id)
      assert loan.outstanding_amount == 600_000
      assert loan.installments_paid_count == 1

      {run2, _} = run!(2027, 2, maker)
      [adj2] = loan_adjustments(run2.id)
      assert adj2.label == "Cicilan kasbon (ke-2 dari 3)"
      {:ok, _} = publish_via_approval!(run2, maker)
      assert Loans.get_loan!(loan.id).outstanding_amount == 300_000

      {run3, _} = run!(2027, 3, maker)
      [adj3] = loan_adjustments(run3.id)
      assert adj3.label == "Cicilan kasbon (ke-3 dari 3)"
      {:ok, _} = publish_via_approval!(run3, maker)

      loan = Loans.get_loan!(loan.id)
      assert loan.status == "lunas"
      assert loan.outstanding_amount == 0
      assert Enum.count(loan.repayments, &(&1.status == "terbit")) == 3
    end

    test "run draf dihapus / karyawan dikecualikan: cicilan kembali menunggu" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      loan = active_loan_fixture(user, employee)
      maker = hr_user()

      {run1, _} = run!(2027, 1, maker)
      assert length(loan_adjustments(run1.id)) == 1
      {:ok, _} = Payroll.delete_draft_run(run1, maker)

      loan = Loans.get_loan!(loan.id)
      assert loan.outstanding_amount == 900_000
      assert Enum.any?(loan.repayments, &(&1.status == "dilepas"))
      assert is_nil(Loans.waiting_installment(loan.id))

      # Masuk run berikutnya, lalu dikecualikan: dilepas lagi.
      {run2, _} = run!(2027, 1, maker)
      assert length(loan_adjustments(run2.id)) == 1
      {:ok, _} = Payroll.add_run_exclusion(run2, employee.id, "data uji", maker)
      assert loan_adjustments(run2.id) == []
      assert is_nil(Loans.waiting_installment(loan.id))
      assert Loans.get_loan!(loan.id).outstanding_amount == 900_000
    end

    test "kasbon cair sesudah generate memblokir submit sampai generate ulang" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      maker = hr_user()
      {run, _} = run!(2027, 1, maker)

      _loan = active_loan_fixture(user, employee)
      assert {:error, {:loan_not_included, [_pending]}} = Payroll.submit_run(run, maker)

      {:ok, _} = Payroll.generate_payslips(run, maker)
      assert length(loan_adjustments(run.id)) == 1
      assert {:ok, _submitted} = Payroll.submit_run(run, maker)
    end

    test "baris cicilan sistem tidak bisa dibuat/diubah/ditarik manual" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      _loan = active_loan_fixture(user, employee)
      maker = hr_user()
      {run, _} = run!(2027, 1, maker)
      [adjustment] = loan_adjustments(run.id)

      assert {:error, :loan_system_adjustment} =
               Payroll.create_adjustment(
                 run,
                 %{
                   "employee_id" => employee.id,
                   "label" => "Cicilan manual",
                   "category" => "cicilan_kasbon",
                   "kind" => "pengurang",
                   "amount" => "1000",
                   "reason" => "uji"
                 },
                 maker
               )

      assert {:error, :loan_system_adjustment} =
               Payroll.update_adjustment(adjustment, %{"amount" => "1"}, maker)

      assert {:error, :loan_system_adjustment} =
               Payroll.delete_adjustment(adjustment, maker, "uji")
    end
  end

  describe "batas 50% Pasal 65" do
    test "potongan lain default Pasal 63 menyusutkan cicilan, bergeser, menunggak, notifikasi" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      loan = active_loan_fixture(user, employee)
      maker = hr_user()
      {run1, _} = run!(2027, 1, maker)

      # Bruto upah 4.300.000+450.000=4.750.000, batas 2.375.000.
      # Potongan lain 2.200.000 -> ruang cicilan 175.000.
      {:ok, _} =
        Payroll.create_adjustment(
          run1,
          %{
            "employee_id" => employee.id,
            "label" => "Potongan seragam",
            "category" => "potongan_lain",
            "kind" => "pengurang",
            "amount" => "2200000",
            "reason" => "data uji batas 50%"
          },
          maker
        )

      [adjustment] = loan_adjustments(run1.id)
      assert adjustment.amount == 175_000

      waiting = Loans.waiting_installment(loan.id)
      assert waiting.capped
      assert waiting.cap_shortfall == 125_000
      assert waiting.planned_amount == 300_000

      [entry] = Payroll.pasal63_report(run1)
      assert entry.base == 4_750_000
      assert entry.limit == 2_375_000
      assert entry.non_loan_total == 2_200_000
      assert entry.loan_total == 175_000
      assert entry.capped?
      refute entry.over?

      payslip = Repo.get_by!(Payslip, payroll_run_id: run1.id, employee_id: employee.id)
      assert Enum.any?(payslip.warnings || [], &String.contains?(&1, "batas 50%"))

      {:ok, _} = publish_via_approval!(run1, maker)
      loan = Loans.get_loan!(loan.id)
      assert loan.outstanding_amount == 725_000
      # Jadwal memanjang: 725rb butuh 3 periode, tersisa 2.
      assert loan.status == "menunggak_jadwal"

      assert Repo.exists?(
               from n in Notification,
                 where: n.category == "kasbon" and n.event_type == "loan_overdue_schedule"
             )

      assert Repo.exists?(
               from n in Notification,
                 where: n.category == "kasbon" and n.event_type == "loan_installment_capped"
             )

      # Periode berikut cicilan kembali 300.000, selisih di ekor.
      {run2, _} = run!(2027, 2, maker)
      [adj2] = loan_adjustments(run2.id)
      assert adj2.amount == 300_000
      assert adj2.label == "Cicilan kasbon (ke-2 dari 3)"
    end

    test "ditandai bukan Pasal 63 tidak dihitung; non-kasbon saja >50% memblokir submit" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      _loan = active_loan_fixture(user, employee)
      maker = hr_user()
      {run, _} = run!(2027, 1, maker)

      {:ok, marked} =
        Payroll.create_adjustment(
          run,
          %{
            "employee_id" => employee.id,
            "label" => "Potongan bukan Pasal 63",
            "category" => "potongan_lain",
            "kind" => "pengurang",
            "amount" => "2200000",
            "pasal63" => "false",
            "reason" => "ditandai HR bukan Pasal 63"
          },
          maker
        )

      refute Adjustment.pasal63?(marked)
      [adjustment] = loan_adjustments(run.id)
      assert adjustment.amount == 300_000

      {:ok, _} =
        Payroll.update_adjustment(marked, %{"pasal63" => "true", "amount" => "2400000"}, maker)

      [entry] = Payroll.pasal63_report(run)
      assert entry.non_loan_over?
      assert entry.loan_total == 0
      # Ruang nol: tidak ada baris cicilan Rp 0, repayment menunggu capped.
      assert loan_adjustments(run.id) == []

      assert {:error, {:pasal63_over_limit, [_entry]}} = Payroll.submit_run(run, maker)
    end

    test "base batas mengecualikan reimbursement/THR, BPJS/PPh21 tidak dihitung" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      _loan = active_loan_fixture(user, employee)
      maker = hr_user()
      {run, _} = run!(2027, 1, maker)

      # Baris sistem reimbursement/THR disisipkan langsung
      # (jalur manual menolak kategori sistem).
      for {category, label} <- [{"reimbursement", "Reimbursement"}, {"thr", "THR"}] do
        {:ok, _} =
          %Adjustment{}
          |> Adjustment.changeset(%{
            payroll_run_id: run.id,
            employee_id: employee.id,
            label: label,
            category: category,
            kind: "penambah",
            amount: 5_000_000,
            taxable: false,
            reason: "data uji base Pasal 65"
          })
          |> Repo.insert()
      end

      {:ok, _} = Payroll.generate_payslips(run, maker)
      [entry] = Payroll.pasal63_report(run)
      assert entry.base == 4_750_000
      assert entry.limit == 2_375_000
      # BPJS/PPh21 slip ada tetapi tidak masuk total Pasal 63.
      assert entry.non_loan_total == 0
      assert entry.loan_total == 300_000
    end
  end

  describe "pelunasan dipercepat + penghapusan + offboarding" do
    test "pembayaran luar slip menyusutkan dari belakang sampai lunas" do
      {user, employee} = employee_with_user!()
      loan = active_loan_fixture(user, employee)

      assert {:error, {:over_outstanding, 900_000}} =
               Loans.record_external_payment(
                 loan,
                 user,
                 %{"amount" => "1000000", "paid_on" => "2026-12-30", "method" => "tunai"},
                 nil
               )

      {:ok, loan} =
        Loans.record_external_payment(
          loan,
          user,
          %{"amount" => "600000", "paid_on" => "2026-12-30", "method" => "transfer"},
          receipt_file("bukti-bayar.pdf")
        )

      assert loan.outstanding_amount == 300_000
      assert Loans.planned_installment_amount(loan) == 300_000

      {:ok, loan} =
        Loans.record_external_payment(
          loan,
          user,
          %{"amount" => "300000", "paid_on" => "2026-12-30", "method" => "tunai"},
          nil
        )

      assert loan.status == "lunas"
      assert loan.outstanding_amount == 0
    end

    test "potong lebih besar run berikut masuk cicilan, tetap batas 50%" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      loan = active_loan_fixture(user, employee)

      {:ok, loan} =
        Loans.set_extra_next(loan, user, %{
          "extra_next_amount" => "200000",
          "extra_next_reason" => "ingin cepat lunas"
        })

      assert Loans.planned_installment_amount(loan) == 500_000

      maker = hr_user()
      {run, _} = run!(2027, 1, maker)
      [adjustment] = loan_adjustments(run.id)
      assert adjustment.amount == 500_000
      {:ok, _} = publish_via_approval!(run, maker)
      assert Loans.get_loan!(loan.id).outstanding_amount == 400_000
    end

    test "pembayaran luar diblokir saat cicilan menunggu run draf" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      loan = active_loan_fixture(user, employee)
      {_run, _} = run!(2027, 1, hr_user())

      assert {:error, :installment_in_draft_run} =
               Loans.record_external_payment(
                 loan,
                 user,
                 %{"amount" => "100000", "paid_on" => "2026-12-30", "method" => "tunai"},
                 nil
               )
    end

    test "penghapusan berpersetujuan kedua beralasan" do
      {user, employee} = employee_with_user!()
      loan = active_loan_fixture(user, employee)
      hr = hr_user()

      assert {:error, :reason_required} = Loans.request_writeoff(loan, hr, "")
      {:ok, loan} = Loans.request_writeoff(loan, hr, "Karyawan meninggal, keputusan direksi")
      assert {:error, :writeoff_requester_cannot_approve} = Loans.approve_writeoff(loan, hr)

      {:ok, loan} = Loans.approve_writeoff(loan, finance_user())
      assert loan.status == "dihapuskan"
      assert loan.outstanding_amount == 0

      assert Enum.any?(
               Loans.get_loan!(loan.id).repayments,
               &(&1.kind == "penghapusan" and &1.amount == 900_000)
             )
    end

    test "penanda offboarding + pilihan penyelesaian, dihapuskan butuh persetujuan kedua" do
      {user, employee} = employee_with_user!()
      loan = active_loan_fixture(user, employee)

      marker = Loans.offboarding_marker(employee.id)
      assert marker.count == 1
      assert marker.total_outstanding == 900_000

      hr = hr_user()

      {:ok, loan} =
        Loans.record_exit_settlement(loan, hr, %{
          "exit_settlement_choice" => "potong_terakhir",
          "exit_settlement_note" => "Disepakati potong slip terakhir maks 50%"
        })

      assert loan.exit_settlement_choice == "potong_terakhir"
      assert loan.outstanding_amount == 900_000

      {:ok, loan} =
        Loans.record_exit_settlement(loan, hr, %{
          "exit_settlement_choice" => "dihapuskan",
          "exit_settlement_note" => "Keputusan direksi, menunggu persetujuan kedua"
        })

      assert loan.status == "aktif"
      assert loan.writeoff_requested_at
      {:ok, loan} = Loans.approve_writeoff(loan, finance_user())
      assert loan.status == "dihapuskan"
      assert is_nil(Loans.offboarding_marker(employee.id))
    end
  end

  describe "notifikasi + laporan" do
    test "kategori kasbon, email tanpa nominal/alasan" do
      _hr = hr_user()
      {user, employee} = employee_with_user!()
      _loan = loan_fixture(user, employee)

      notifications = Repo.all(from n in Notification, where: n.category == "kasbon")
      assert notifications != []

      for notification <- notifications do
        refute notification.body =~ "900"
        refute notification.body =~ "Keperluan keluarga"
        assert Notification.category_label(notification.category) == "Kasbon"
      end

      # Preferensi kategori kasbon bisa dimatikan karyawan.
      assert {:ok, _pref} = Notifications.set_email_preference(user.id, "kasbon", false)
    end

    test "laporan aktif/sisa, potongan periode, menunggak, tanpa alasan, permission ganda" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      _loan = active_loan_fixture(user, employee)
      maker = hr_user()
      {run, _} = run!(2027, 1, maker)
      {:ok, _} = publish_via_approval!(run, maker)

      assert Reports.permissions_for("kasbon") == ["reports.export_payroll", "loans.manage"]

      # loans.manage tanpa export payroll: controller menolak
      # karena permissions_for memuat keduanya.
      only_loans = Hris.DocumentsFixtures.user_with_permissions_fixture(["loans.manage"])
      refute Hris.Authorization.can?(only_loans, "reports.export_payroll")
      assert Hris.Authorization.can?(only_loans, "loans.manage")

      params = %{"date_from" => "2027-01-01", "date_to" => "2027-01-31"}

      for dataset <- ["aktif", "potongan", "menunggak"] do
        assert {:ok, export} =
                 Reports.build_file(
                   "kasbon",
                   Map.merge(params, %{"format" => "csv", "dataset" => dataset}),
                   maker
                 )

        refute export.binary =~ "Keperluan keluarga"
      end

      assert {:ok, aktif} =
               Reports.build_file(
                 "kasbon",
                 Map.merge(params, %{"format" => "csv", "dataset" => "aktif"}),
                 maker
               )

      assert aktif.binary =~ "600000"
      assert {:ok, xlsx} = Reports.build_file("kasbon", Map.put(params, "format", "xlsx"), maker)
      assert length(xlsx.datasets) == 3
      assert {:ok, pdf} = Reports.build_file("kasbon", Map.put(params, "format", "pdf"), maker)
      assert Enum.map(pdf.datasets, & &1.key) == ["kasbon_aktif"]
      assert pdf.binary =~ "%PDF"
    end
  end

  describe "migrasi rollback + up di atas data lama" do
    test "down FR-25 membuang tabel/kolom kasbon, data lama utuh, up lagi config kosong" do
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      _loan = active_loan_fixture(user, employee)
      maker = hr_user()
      {run, _} = run!(2027, 1, maker)
      {:ok, _} = publish_via_approval!(run, maker)
      slip = Repo.get_by!(Payslip, payroll_run_id: run.id, employee_id: employee.id)

      migration = Hris.Repo.Migrations.Sprint24Fr25Kasbon
      version = 20_261_230_110_000

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261230110000_sprint24_fr25_kasbon.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          version,
          migration,
          :forward,
          operation,
          operation,
          log: false
        )
      end

      table_exists? = fn name ->
        %{rows: [[exists]]} =
          Repo.query!(
            "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = $1)",
            [name]
          )

        exists
      end

      column_exists? = fn table, column ->
        %{rows: [[exists]]} =
          Repo.query!(
            "SELECT EXISTS (SELECT 1 FROM information_schema.columns " <>
              "WHERE table_name = $1 AND column_name = $2)",
            [table, column]
          )

        exists
      end

      run_migration.(:down)

      refute table_exists?.("employee_loans")
      refute table_exists?.("loan_configs")
      refute table_exists?.("loan_repayments")
      refute column_exists?.("payroll_adjustments", "pasal63")
      refute column_exists?.("payroll_adjustments", "loan_repayment_id")

      # Slip/run lama utuh, baris cicilan kasbon terbuang.
      assert Repo.one!(from p in "payslips", where: p.id == ^slip.id, select: p.net_amount) ==
               slip.net_amount

      assert Repo.one!(
               from a in "payroll_adjustments",
                 where: a.payroll_run_id == ^run.id,
                 select: count(a.id)
             ) == 0

      run_migration.(:up)

      assert table_exists?.("employee_loans")
      assert Config.unconfigured?(Loans.get_config())
      assert Repo.aggregate(Loan, :count) == 0
      assert Repo.aggregate(Repayment, :count) == 0
      assert length(Authorization.permission_keys()) == 45

      run_migration.(:down)
      run_migration.(:up)
      assert table_exists?.("employee_loans")
      assert Config.unconfigured?(Loans.get_config())
    end
  end
end
