defmodule Hris.ReimbursementsTest do
  use Hris.DataCase, async: false

  import Hris.EmployeesFixtures
  import Hris.PayrollFixtures
  import Hris.ReimbursementFixtures

  alias Hris.{Authorization, Notifications, Payroll, Repo, Reports, Reimbursements, Roles}
  alias Hris.Notifications.Notification
  alias Hris.Payroll.{Adjustment, Payslip}
  alias Hris.Reimbursements.{AccessLog, Category, Claim}

  @today ~D[2026-12-30]

  defp hr_user, do: user_with_role_fixture("hr")

  defp employee_with_user!(attrs \\ %{}) do
    user = Hris.AccountsFixtures.user_fixture()
    employee = employee_fixture(Map.merge(%{user_id: user.id}, attrs))
    {Authorization.preload_user(user), employee}
  end

  defp claim_attrs(category, overrides \\ %{}) do
    Map.merge(
      %{
        "category_id" => category.id,
        "expense_date" => "2026-12-29",
        "amount" => 200_000,
        "purpose" => "Transport operasional ke pelanggan"
      },
      overrides
    )
  end

  defp submit!(user, employee, category, overrides \\ %{}, file \\ receipt_file()) do
    {:ok, claim} =
      Reimbursements.create_claim(user, employee, claim_attrs(category, overrides), file,
        today: @today
      )

    claim
  end

  describe "permission + kategori" do
    test "45 permission, reimbursement/loans disisipkan ke System Admin+HR+Finance, bawaan HR selaras" do
      assert length(Authorization.permission_keys()) == 45
      assert "reimbursement.manage" in Authorization.permission_keys()
      assert "loans.manage" in Authorization.permission_keys()
      assert "reimbursement.manage" in Authorization.default_permissions("hr")
      assert "loans.manage" in Authorization.default_permissions("hr")
      refute "payroll.approve" in Authorization.default_permissions("hr")

      Roles.seed_builtin!()

      for slug <- ["system_admin", "hr", "finance"] do
        perms =
          slug
          |> Roles.get_role_by_slug!()
          |> Map.fetch!(:permissions)
          |> Enum.map(& &1.permission)

        assert "reimbursement.manage" in perms, slug
        assert "loans.manage" in perms, slug
      end
    end

    test "seed 6 label idempoten tanpa batas, suntingan HR tidak ditimpa/dibangkitkan" do
      categories = Reimbursements.seed_default_categories!()
      assert Enum.map(categories, & &1.name) == Reimbursements.seed_category_names()

      assert Enum.all?(
               categories,
               &(&1.active and is_nil(&1.max_per_claim) and is_nil(&1.max_per_month))
             )

      assert Enum.all?(categories, &(not &1.taxable and &1.requires_supervisor))

      hr = hr_user()
      [first | _] = categories

      {:ok, _} =
        Reimbursements.update_category(hr, first, %{
          "name" => "Transport Dinas",
          "max_per_claim" => "500000"
        })

      {:ok, _} = Reimbursements.delete_category(hr, List.last(categories))

      again = Reimbursements.seed_default_categories!()
      assert length(again) == 5
      assert hd(again).name == "Transport Dinas"
      assert hd(again).max_per_claim == 500_000
    end

    test "kategori CRUD hanya reimbursement.manage, batas kosong = tanpa batas, hapus terpakai ditolak" do
      hr = hr_user()
      {user, employee} = employee_with_user!()

      assert {:error, :unauthorized} =
               Reimbursements.create_category(user, %{"name" => "Ilegal"})

      {:ok, category} =
        Reimbursements.create_category(hr, %{
          "name" => "Parkir",
          "max_per_claim" => "",
          "taxable" => "true",
          "requires_supervisor" => "false"
        })

      assert is_nil(category.max_per_claim)
      assert category.taxable
      refute category.requires_supervisor

      claim = submit!(user, employee, category)
      assert claim.status == "menunggu_hr"
      assert claim.taxable
      assert {:error, :category_in_use} = Reimbursements.delete_category(hr, category)

      {:ok, inactive} =
        Reimbursements.update_category(hr, category, %{"active" => "false"})

      assert {:error, :category_inactive} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(inactive),
                 receipt_file(),
                 today: @today
               )
    end
  end

  describe "pengajuan" do
    test "validasi tanggal, nominal, keperluan, bukti wajib + magic bytes" do
      {user, employee} = employee_with_user!()
      category = category_fixture()

      assert {:error, :expense_date_future} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"expense_date" => "2026-12-31"}),
                 receipt_file(),
                 today: @today
               )

      assert {:error, :expense_date_too_old} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"expense_date" => "2026-10-30"}),
                 receipt_file(),
                 today: @today
               )

      # Tepat 60 hari boleh.
      assert {:ok, _claim} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"expense_date" => "2026-10-31"}),
                 receipt_file(),
                 today: @today
               )

      assert {:error, :amount_invalid} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"amount" => 0}),
                 receipt_file(),
                 today: @today
               )

      assert {:error, :purpose_required} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"purpose" => " "}),
                 receipt_file(),
                 today: @today
               )

      assert {:error, :document_file_required} =
               Reimbursements.create_claim(user, employee, claim_attrs(category), nil,
                 today: @today
               )

      assert {:error, :document_content_mismatch} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category),
                 %{binary: "bukan pdf", content_type: "application/pdf", filename: "struk.pdf"},
                 today: @today
               )
    end

    test "batas per klaim + per bulan ditegakkan, kosong tanpa batas" do
      hr = hr_user()
      {user, employee} = employee_with_user!()

      {:ok, category} =
        Reimbursements.create_category(hr, %{
          "name" => "Terbatas",
          "max_per_claim" => "300000",
          "max_per_month" => "500000",
          "requires_supervisor" => "false"
        })

      assert {:error, {:over_claim_cap, 300_000}} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"amount" => 300_001}),
                 receipt_file(),
                 today: @today
               )

      _first = submit!(user, employee, category, %{"amount" => 300_000})

      assert {:error, {:over_monthly_cap, 500_000}} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"amount" => 200_001}),
                 receipt_file(),
                 today: @today
               )

      assert {:ok, _second} =
               Reimbursements.create_claim(
                 user,
                 employee,
                 claim_attrs(category, %{"amount" => 200_000}),
                 receipt_file(),
                 today: @today
               )
    end

    test "hash struk anti dobel lintas pemilik; sesudah ditolak boleh diajukan lagi" do
      hr = hr_user()
      {user, employee} = employee_with_user!()
      {other_user, other_employee} = employee_with_user!()
      category = category_fixture()
      file = receipt_file()

      claim = submit!(user, employee, category, %{}, file)

      assert {:error, :duplicate_receipt} =
               Reimbursements.create_claim(
                 other_user,
                 other_employee,
                 claim_attrs(category),
                 file,
                 today: @today
               )

      # Tanpa atasan -> menunggu HR; HR menolak, hash bebas lagi.
      assert claim.status == "menunggu_hr"
      assert claim.supervisor_missing
      {:ok, _rejected} = Reimbursements.reject_hr(claim, hr, "Struk tidak terbaca")

      assert {:ok, _resubmitted} =
               Reimbursements.create_claim(
                 other_user,
                 other_employee,
                 claim_attrs(category),
                 file,
                 today: @today
               )
    end

    test "peringatan dobel nominal+tanggal+kategori 30 hari, bukan blokir" do
      {user, employee} = employee_with_user!()
      category = category_fixture()

      first = submit!(user, employee, category)
      second = submit!(user, employee, category)

      assert [%Claim{id: id}] = Reimbursements.duplicate_suspects(second)
      assert id == first.id
      assert Reimbursements.duplicate_counts([second])[second.id] == 1
    end

    test "HR input atas nama ditandai; bukan manage ditolak; klaim orang lain tanpa tanda ditolak" do
      hr = hr_user()
      {user, _employee} = employee_with_user!()
      employee = employee_fixture(%{name: "Tanpa Akun"})
      category = category_fixture()

      assert {:error, :unauthorized} =
               Reimbursements.create_claim(user, employee, claim_attrs(category), receipt_file(),
                 today: @today,
                 input_by_hr: true
               )

      assert {:error, :not_own_claim} =
               Reimbursements.create_claim(hr, employee, claim_attrs(category), receipt_file(),
                 today: @today
               )

      {:ok, claim} =
        Reimbursements.create_claim(hr, employee, claim_attrs(category), receipt_file(),
          today: @today,
          input_by_hr: true
        )

      assert claim.input_by_hr
      assert claim.submitted_by_id == hr.id
    end
  end

  describe "persetujuan" do
    setup do
      {supervisor_user, supervisor} = employee_with_user!(%{name: "Atasan"})
      {user, employee} = employee_with_user!(%{name: "Bawahan", supervisor_id: supervisor.id})

      %{
        hr: hr_user(),
        supervisor_user: supervisor_user,
        supervisor: supervisor,
        user: user,
        employee: employee,
        category: category_fixture()
      }
    end

    test "atasan -> HR, anti self-approve, tolak beralasan, riwayat lengkap", ctx do
      claim = submit!(ctx.user, ctx.employee, ctx.category)
      assert claim.status == "menunggu_atasan"
      assert claim.supervisor_id == ctx.supervisor.id
      assert [queued] = Reimbursements.list_supervisor_queue(ctx.supervisor.id)
      assert queued.id == claim.id

      # Karyawan sendiri + atasan lain tidak bisa memutuskan.
      assert {:error, :cannot_approve_own} =
               Reimbursements.approve_supervisor(claim, ctx.employee, ctx.user)

      {_other_user, other_supervisor} = employee_with_user!()

      assert {:error, :not_supervisor} =
               Reimbursements.approve_supervisor(claim, other_supervisor, ctx.supervisor_user)

      {:ok, waiting_hr} =
        Reimbursements.approve_supervisor(claim, ctx.supervisor, ctx.supervisor_user)

      assert waiting_hr.status == "menunggu_hr"

      assert {:error, :rejection_reason_required} =
               Reimbursements.reject_hr(waiting_hr, ctx.hr, " ")

      {:ok, approved} = Reimbursements.approve_hr(waiting_hr, ctx.hr, %{})
      assert approved.status == "disetujui"
      assert approved.approved_amount == 200_000
      assert approved.payout_method == "payroll"

      events =
        approved.id
        |> Reimbursements.get_claim!()
        |> Map.fetch!(:history)
        |> Enum.sort_by(& &1.id)
        |> Enum.map(& &1.event)

      assert events == ["diajukan", "disetujui_atasan", "disetujui_hr"]
    end

    test "setujui sebagian wajib alasan dan tidak melebihi diajukan", ctx do
      claim = submit!(ctx.user, ctx.employee, ctx.category)

      {:ok, waiting_hr} =
        Reimbursements.approve_supervisor(claim, ctx.supervisor, ctx.supervisor_user)

      assert {:error, :partial_reason_required} =
               Reimbursements.approve_hr(waiting_hr, ctx.hr, %{"approved_amount" => "150000"})

      assert {:error, :approved_over_claimed} =
               Reimbursements.approve_hr(waiting_hr, ctx.hr, %{
                 "approved_amount" => "200001",
                 "partial_reason" => "x"
               })

      {:ok, approved} =
        Reimbursements.approve_hr(waiting_hr, ctx.hr, %{
          "approved_amount" => "150000",
          "partial_reason" => "Sebagian bukan biaya perusahaan"
        })

      assert approved.approved_amount == 150_000
      assert approved.partial_reason =~ "Sebagian"
    end

    test "HR tidak bisa menyetujui klaim sendiri; batal hanya sebelum disetujui", ctx do
      hr_employee = employee_fixture(%{name: "HR Sendiri", user_id: ctx.hr.id})
      own = submit!(ctx.hr, hr_employee, ctx.category)
      assert own.status == "menunggu_hr"
      assert {:error, :cannot_approve_own} = Reimbursements.approve_hr(own, ctx.hr, %{})

      claim = submit!(ctx.user, ctx.employee, ctx.category)
      {:ok, cancelled} = Reimbursements.cancel_claim(claim, ctx.user, "Salah nominal")
      assert cancelled.status == "dibatalkan"

      claim2 = submit!(ctx.user, ctx.employee, ctx.category)

      {:ok, waiting_hr} =
        Reimbursements.approve_supervisor(claim2, ctx.supervisor, ctx.supervisor_user)

      {:ok, approved} = Reimbursements.approve_hr(waiting_hr, ctx.hr, %{})
      assert {:error, :invalid_status} = Reimbursements.cancel_claim(approved, ctx.user)
    end

    test "akses bukti: pemilik + atasan penyetuju + manage saja, audit tercatat", ctx do
      claim = submit!(ctx.user, ctx.employee, ctx.category)
      {stranger, _employee} = employee_with_user!()

      assert Reimbursements.access(ctx.user, claim) == :owner
      assert Reimbursements.access(ctx.supervisor_user, claim) == :supervisor
      assert Reimbursements.access(ctx.hr, claim) == :manage
      assert Reimbursements.access(stranger, claim) == :none

      {:ok, log} = Reimbursements.record_access(ctx.hr, claim, "bukti", "lihat")
      assert log.employee_name == ctx.employee.name
      assert Repo.aggregate(AccessLog, :count) == 1
    end

    test "notifikasi kategori reimbursement, email tanpa nominal/keperluan", ctx do
      claim = submit!(ctx.user, ctx.employee, ctx.category)

      supervisor_notifications =
        Repo.all(from n in Notification, where: n.recipient_user_id == ^ctx.supervisor_user.id)

      assert [
               %Notification{
                 category: "reimbursement",
                 event_type: "reimbursement_pending_supervisor"
               } = notif
             ] =
               supervisor_notifications

      refute notif.email_body =~ "200"
      refute notif.email_body =~ claim.purpose
      refute notif.body =~ "200.000"

      {:ok, waiting_hr} =
        Reimbursements.approve_supervisor(claim, ctx.supervisor, ctx.supervisor_user)

      {:ok, _approved} = Reimbursements.approve_hr(waiting_hr, ctx.hr, %{})

      employee_events =
        Repo.all(
          from n in Notification,
            where: n.recipient_user_id == ^ctx.user.id,
            order_by: [asc: n.id],
            select: n.event_type
        )

      assert employee_events == ["reimbursement_approved_supervisor", "reimbursement_approved"]
      assert Notifications.email_preferences(ctx.user.id)["reimbursement"]
      assert {:ok, _} = Notifications.set_email_preference(ctx.user.id, "reimbursement", false)
      refute Notifications.email_preferences(ctx.user.id)["reimbursement"]
    end
  end

  describe "UAT-44: cair via payroll + transfer manual" do
    test "atasan setujui -> HR sebagian -> baris slip tidak kena pajak -> terbit cair; struk sama ditolak; transfer tidak masuk slip" do
      hr = hr_user()
      {supervisor_user, supervisor} = employee_with_user!(%{name: "Atasan UAT"})

      {user, employee} =
        employee_with_user!(%{name: "Karyawan UAT", supervisor_id: supervisor.id})

      salary_config_fixture(employee)
      category = category_fixture()
      file = receipt_file()

      claim = submit!(user, employee, category, %{"amount" => 200_000}, file)
      {:ok, waiting_hr} = Reimbursements.approve_supervisor(claim, supervisor, supervisor_user)

      {:ok, approved} =
        Reimbursements.approve_hr(waiting_hr, hr, %{
          "approved_amount" => "180000",
          "partial_reason" => "Parkir pribadi tidak diganti",
          "payout_method" => "payroll"
        })

      # Struk sama diajukan lagi ditolak.
      assert {:error, :duplicate_receipt} =
               Reimbursements.create_claim(user, employee, claim_attrs(category), file,
                 today: @today
               )

      {:ok, run} = Payroll.create_run(2027, 1, hr)
      assert {:ok, %{reimbursement_adjustments_created: 1}} = Payroll.generate_payslips(run, hr)

      adjustment = Repo.get_by!(Adjustment, reimbursement_claim_id: approved.id)
      assert adjustment.label == "Reimbursement — #{category.name}"
      assert adjustment.category == "reimbursement"
      assert adjustment.kind == "penambah"
      assert adjustment.amount == 180_000
      refute adjustment.taxable

      payslip = Repo.get_by!(Payslip, payroll_run_id: run.id, employee_id: employee.id)
      assert payslip.adjustment_add_total == 180_000

      # Generate ulang tidak dobel; klaim belum cair sebelum terbit.
      assert {:ok, %{reimbursement_adjustments_created: 0}} = Payroll.generate_payslips(run, hr)

      assert Repo.aggregate(
               from(a in Adjustment, where: a.reimbursement_claim_id == ^approved.id),
               :count
             ) == 1

      assert Reimbursements.get_claim!(approved.id).status == "disetujui"

      # Baris sistem tidak bisa diubah/ditarik manual.
      assert {:error, :reimbursement_system_adjustment} =
               Payroll.create_adjustment(
                 run,
                 %{
                   "employee_id" => employee.id,
                   "label" => "Manual",
                   "category" => "reimbursement",
                   "kind" => "penambah",
                   "amount" => 1,
                   "reason" => "coba manual"
                 },
                 hr
               )

      assert {:error, :reimbursement_system_adjustment} =
               Payroll.delete_adjustment(adjustment, hr, "coba tarik")

      {:ok, published} = publish_via_approval!(run, hr)
      assert published.status == "published"

      paid = Reimbursements.get_claim!(approved.id)
      assert paid.status == "cair"
      assert paid.paid_on == ~D[2027-01-25]
      assert paid.paid_payroll_run_id == run.id

      # Slip karyawan memuat barisnya.
      assert [slip] = Payroll.list_published_payslips_for_employee(employee.id)
      assert [row] = Payroll.list_adjustments_for(slip.payroll_run_id, employee.id)
      assert row.label == "Reimbursement — #{category.name}"
      assert row.amount == 180_000

      # Transfer manual: tidak masuk slip/run berikutnya.
      claim2 = submit!(user, employee, category, %{"amount" => 75_000})
      {:ok, waiting2} = Reimbursements.approve_supervisor(claim2, supervisor, supervisor_user)

      {:ok, approved2} =
        Reimbursements.approve_hr(waiting2, hr, %{"payout_method" => "transfer_manual"})

      {:ok, paid2} =
        Reimbursements.mark_paid_manual(
          approved2,
          hr,
          %{"paid_on" => "2026-12-30", "payout_note" => "Transfer bank"},
          receipt_file("bukti-transfer.pdf")
        )

      assert paid2.status == "cair"
      assert paid2.proof_storage_key
      assert is_nil(Repo.get_by(Adjustment, reimbursement_claim_id: paid2.id))
    end

    test "klaim disetujui sesudah generate memblokir ajukan run sampai generate ulang" do
      hr = hr_user()
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      category = category_fixture()

      {:ok, run} = Payroll.create_run(2027, 1, hr)
      assert {:ok, _} = Payroll.generate_payslips(run, hr)

      claim = submit!(user, employee, category)
      {:ok, _approved} = Reimbursements.approve_hr(claim, hr, %{})

      assert {:error, {:reimbursement_not_included, [_pending]}} = Payroll.submit_run(run, hr)

      assert {:ok, %{reimbursement_adjustments_created: 1}} = Payroll.generate_payslips(run, hr)
      assert {:ok, _submitted} = Payroll.submit_run(run, hr)
    end

    test "run draf dihapus -> klaim kembali menunggu, masuk run berikutnya" do
      hr = hr_user()
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      category = category_fixture()

      claim = submit!(user, employee, category)
      {:ok, approved} = Reimbursements.approve_hr(claim, hr, %{})

      {:ok, run} = Payroll.create_run(2027, 1, hr)
      assert {:ok, %{reimbursement_adjustments_created: 1}} = Payroll.generate_payslips(run, hr)

      assert {:ok, _deleted} = Payroll.delete_draft_run(run, hr)
      assert Reimbursements.get_claim!(approved.id).status == "disetujui"
      assert is_nil(Repo.get_by(Adjustment, reimbursement_claim_id: approved.id))

      {:ok, next_run} = Payroll.create_run(2027, 2, hr)

      assert {:ok, %{reimbursement_adjustments_created: 1}} =
               Payroll.generate_payslips(next_run, hr)
    end

    test "karyawan dikecualikan saat run terbit -> baris dilepas, klaim tidak cair diam-diam" do
      hr = hr_user()
      {user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      # Karyawan lain ber-slip supaya run tetap bisa terbit.
      {_other_user, other} = employee_with_user!()
      salary_config_fixture(other)
      category = category_fixture()

      claim = submit!(user, employee, category)
      {:ok, approved} = Reimbursements.approve_hr(claim, hr, %{})

      {:ok, run} = Payroll.create_run(2027, 1, hr)
      assert {:ok, %{reimbursement_adjustments_created: 1}} = Payroll.generate_payslips(run, hr)

      # Karyawan keluar + dikecualikan beralasan, generate ulang
      # tidak membuat slipnya; baris lama tetap ada.
      employee |> Ecto.Changeset.change(active: false) |> Repo.update!()
      {:ok, _} = Payroll.add_run_exclusion(run, employee.id, "Keluar sebelum gajian", hr)
      assert {:ok, _} = Payroll.generate_payslips(run, hr)

      {:ok, _published} = publish_via_approval!(run, hr)

      released = Reimbursements.get_claim!(approved.id)
      assert released.status == "disetujui"
      assert is_nil(Repo.get_by(Adjustment, reimbursement_claim_id: approved.id))
      assert [unpaid] = Reimbursements.list_unpaid()
      assert unpaid.id == approved.id
    end
  end

  describe "laporan" do
    test "CSV/XLSX/PDF ringkas tanpa keperluan/bukti, izin export payroll + manage" do
      hr = hr_user()
      {user, employee} = employee_with_user!()
      category = category_fixture()
      claim = submit!(user, employee, category)
      {:ok, _approved} = Reimbursements.approve_hr(claim, hr, %{})

      assert Reports.permissions_for("reimbursement") == [
               "reports.export_payroll",
               "reimbursement.manage"
             ]

      params = %{"date_from" => "2026-12-01", "date_to" => "2026-12-31"}

      {:ok, csv} =
        Reports.build_file(
          "reimbursement",
          Map.merge(params, %{"format" => "csv", "dataset" => "klaim"}),
          hr
        )

      assert csv.binary =~ employee.name
      assert csv.binary =~ category.name
      refute csv.binary =~ claim.purpose
      refute csv.binary =~ claim.receipt_storage_key

      {:ok, xlsx} =
        Reports.build_file("reimbursement", Map.put(params, "format", "xlsx"), hr)

      assert length(xlsx.datasets) == 3

      {:ok, pdf} =
        Reports.build_file("reimbursement", Map.put(params, "format", "pdf"), hr)

      assert Enum.map(pdf.datasets, & &1.key) == [
               "reimbursement_kategori",
               "reimbursement_karyawan"
             ]

      assert pdf.binary =~ "%PDF"
    end
  end

  describe "migrasi FR-24 rollback + up di atas data lama" do
    test "run/slip lama utuh, tabel klaim hilang lalu kembali, permission dicabut lalu disisipkan lagi" do
      hr = hr_user()
      {_user, employee} = employee_with_user!()
      salary_config_fixture(employee)
      {:ok, run} = Payroll.create_run(2026, 12, hr)
      assert {:ok, _} = Payroll.generate_payslips(run, hr)
      slip = Repo.get_by!(Payslip, payroll_run_id: run.id, employee_id: employee.id)

      migration = Hris.Repo.Migrations.Sprint24Fr24Reimbursement

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261230100000_sprint24_fr24_reimbursement.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_230_100_000,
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

      run_migration.(:down)

      assert Repo.one!(from r in "payroll_runs", where: r.id == ^run.id, select: r.status) ==
               "draft"

      assert Repo.one!(from p in "payslips", where: p.id == ^slip.id, select: p.net_amount) ==
               slip.net_amount

      refute table_exists?.("reimbursement_claims")
      refute table_exists?.("reimbursement_categories")

      hr_perms =
        "hr" |> Roles.get_role_by_slug!() |> Map.fetch!(:permissions) |> Enum.map(& &1.permission)

      refute "reimbursement.manage" in hr_perms
      refute "loans.manage" in hr_perms

      run_migration.(:up)

      assert table_exists?.("reimbursement_claims")
      assert Repo.aggregate(Category, :count) == 0
      assert length(Reimbursements.seed_default_categories!()) == 6

      hr_perms =
        "hr" |> Roles.get_role_by_slug!() |> Map.fetch!(:permissions) |> Enum.map(& &1.permission)

      assert "reimbursement.manage" in hr_perms
      assert "loans.manage" in hr_perms

      run_migration.(:down)
      run_migration.(:up)
      assert table_exists?.("reimbursement_claims")
    end
  end
end
