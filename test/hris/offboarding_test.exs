defmodule Hris.OffboardingTest do
  @moduledoc """
  Sprint 18 FR-16: template snapshot 14 tugas saring status +
  jenis keluar, sensitivitas rincian/tugas, enam tugas otomatis
  data nyata, penonaktifan manual HR lewat jalur Setting,
  peringatan keterkaitan, penanda payroll, notifikasi netral +
  pengingat, panel, laporan permission ganda, migrasi permission
  33 -> 35. UAT-31/UAT-32 dipetakan di sini + LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.DocumentsFixtures, only: [document_fixture: 3, user_with_permissions_fixture: 1]
  import Hris.EmployeesFixtures
  import Hris.OffboardingFixtures
  import Hris.SchedulingFixtures

  alias Hris.{
    Accounts,
    Attendance,
    Authorization,
    Documents,
    Employees,
    Leave,
    Notifications,
    Offboarding,
    Onboarding,
    Overtime,
    Payroll,
    Repo,
    Reports,
    Roles,
    Setting
  }

  alias Hris.Accounts.UserToken
  alias Hris.Notifications.Notification
  alias Hris.Offboarding.EmployeeOffboarding

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  defp task_entry(entry, fragment) do
    Enum.find(entry.tasks, &String.contains?(&1.task.title, fragment))
  end

  defp publish_payslip(employee, effective_on, status \\ "published") do
    period =
      if effective_on.day <= 20 do
        Payroll.period_for_payday(effective_on.year, effective_on.month)
      else
        {year, month} =
          if effective_on.month == 12,
            do: {effective_on.year + 1, 1},
            else: {effective_on.year, effective_on.month + 1}

        Payroll.period_for_payday(year, month)
      end

    {:ok, run} =
      %Payroll.Run{}
      |> Payroll.Run.changeset(
        Map.merge(period, %{
          status: status,
          published_at: if(status == "published", do: Attendance.utc_now())
        })
      )
      |> Repo.insert()

    {:ok, payslip} =
      %Payroll.Payslip{}
      |> Payroll.Payslip.changeset(%{
        payroll_run_id: run.id,
        employee_id: employee.id,
        employee_status: employee.status
      })
      |> Repo.insert()

    {run, payslip}
  end

  describe "permission baru (Sprint 18)" do
    test "41 permission (38 + 3 K3 Sprint 21), HR + System Admin bawaan dapat offboarding.view/manage, lain tidak" do
      assert length(Authorization.permission_keys()) == 41

      for permission <- ["offboarding.view", "offboarding.manage"] do
        assert permission in Authorization.permission_keys()
      end

      hr = user_with_role_fixture("hr")
      admin = user_with_role_fixture("system_admin")
      atasan = user_with_role_fixture("atasan")
      karyawan = user_with_role_fixture("karyawan")

      assert Offboarding.can_view?(hr)
      assert Offboarding.can_manage?(hr)
      assert Offboarding.can_manage?(admin)
      refute Offboarding.can_view?(atasan)
      refute Offboarding.can_view?(karyawan)
    end

    test "migrasi menyisipkan 2 permission ke role lama, data lama utuh, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()
      employee = employee_fixture(%{name: "Data Lama Uji"})

      {:ok, custom} =
        Setting.create_role(admin, %{
          "name" => "Lihat Saja Offboarding",
          "slug" => "lihat_saja_offboarding"
        })

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      {:ok, _} =
        Notifications.notify([admin.id], %{
          event_type: "onboarding_overdue_summary",
          category: "onboarding",
          title: "Kabar lama",
          body: "Isi kabar lama.",
          path: "/hr/onboarding",
          entity_type: "employee_onboarding",
          entity_id: nil,
          dedupe_key: "kabar-lama-offboarding-test"
        })

      # Dokumen paklaring ada sebelum rollback: rollback menghapusnya
      # supaya check constraint jenis lama bisa dipasang lagi.
      hr = user_with_role_fixture("hr")
      paklaring = document_fixture(hr, employee, %{"kind" => "paklaring"})

      migration = Hris.Repo.Migrations.CreateOffboarding

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261223110000_create_offboarding.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_223_110_000,
          migration,
          :forward,
          operation,
          operation,
          log: false
        )
      end

      run_migration.(:down)

      perms = fn slug ->
        slug |> Roles.get_role_by_slug!() |> Map.fetch!(:permissions) |> Enum.map(& &1.permission)
      end

      refute "offboarding.view" in perms.("hr")
      refute "offboarding.manage" in perms.("system_admin")
      assert Repo.get(Employees.Employee, employee.id)

      # Kolom email_body ikut ter-rollback: baca kategori saja.
      assert ["onboarding"] =
               Repo.all(
                 from n in Notification,
                   where: n.recipient_user_id == ^admin.id,
                   select: n.category
               )

      refute Repo.get(Documents.EmployeeDocument, paklaring.id)

      run_migration.(:up)

      assert "offboarding.view" in perms.("hr")
      assert "offboarding.manage" in perms.("hr")
      assert "offboarding.view" in perms.("system_admin")
      assert "offboarding.manage" in perms.("system_admin")
      assert perms.("lihat_saja_offboarding") == ["attendance.view"]
      assert perms.("atasan") == ["k3.report"]
      assert perms.("karyawan") == ["k3.report"]
      assert Repo.get(Employees.Employee, employee.id)
      assert [%Notification{category: "onboarding"}] = notifications_for(admin.id)
      assert Repo.aggregate(EmployeeOffboarding, :count) == 0

      # Up kedua kali idempoten untuk sisipan permission.
      run_migration.(:down)
      run_migration.(:up)
      assert "offboarding.view" in perms.("hr")
    end
  end

  describe "template bawaan + snapshot (§4-§5)" do
    test "seed idempoten 14 tugas, suntingan HR tidak ditimpa, tenggat relatif hari terakhir" do
      ctx = org()
      template = Offboarding.seed_default_template!()
      assert template.id == ctx.template.id
      assert length(template.tasks) == 14

      auto_kinds = template.tasks |> Enum.map(& &1.kind) |> Enum.reject(&(&1 == "manual"))
      assert length(auto_kinds) == 6

      sensitive = Enum.filter(template.tasks, & &1.sensitive)
      assert length(sensitive) == 2
      assert Enum.all?(sensitive, &(&1.assignee_kind == "hr"))

      # Suntingan HR tidak ditimpa seed ulang.
      first = hd(template.tasks)
      {:ok, _} = Offboarding.update_template_task(ctx.hr, first, %{"title" => "Judul HR"})
      template = Offboarding.seed_default_template!()
      assert hd(template.tasks).title == "Judul HR"

      offboarding = offboarding_fixture(ctx)
      assert length(offboarding.tasks) == 14
      assert offboarding.snapshot_name == "Keluar Uji"
      assert offboarding.snapshot_code == ctx.employee.employee.employee_code
      assert offboarding.snapshot_status == "tetap"
      assert offboarding.notify_employee

      exit_task = task_by_title(offboarding, "Exit interview")
      assert exit_task.due_on == Date.add(ctx.effective_on, -1)
      assert exit_task.sensitive

      account_task = task_by_kind(offboarding, "account_deactivated")
      assert account_task.due_on == Date.add(ctx.effective_on, 1)

      # Masa kerja snapshot terhitung, bukan dasar pesangon.
      assert Offboarding.tenure(offboarding).years == 2
    end

    test "saring status + jenis: harian tanpa cuti/penyelesaian, meninggal tanpa karyawan/exit/paklaring, phk tanpa exit" do
      ctx = org()

      harian =
        employee_with_account(%{
          name: "Harian Keluar",
          status: "harian",
          supervisor_id: ctx.supervisor.employee.id,
          department_id: ctx.department.id
        })

      {:ok, harian_off} =
        Offboarding.start_offboarding(ctx.hr, harian.employee.id, %{
          "exit_type" => "resign",
          "effective_on" => Date.to_iso8601(ctx.effective_on)
        })

      refute task_by_kind(harian_off, "leave_balance_recorded")
      refute task_by_title(harian_off, "Penyelesaian hak")
      assert task_by_title(harian_off, "Exit interview")

      meninggal =
        employee_with_account(%{
          name: "Meninggal Uji",
          supervisor_id: ctx.supervisor.employee.id,
          department_id: ctx.department.id
        })

      {:ok, meninggal_off} =
        Offboarding.start_offboarding(ctx.hr, meninggal.employee.id, %{
          "exit_type" => "meninggal",
          "effective_on" => Date.to_iso8601(ctx.today),
          "notify_employee" => "true"
        })

      refute meninggal_off.notify_employee
      refute task_by_title(meninggal_off, "Exit interview")
      refute task_by_kind(meninggal_off, "paklaring_archived")
      refute task_by_title(meninggal_off, "Serah terima pekerjaan")
      assert Enum.all?(meninggal_off.tasks, &(&1.assignee_kind != "karyawan"))
      # Karyawan meninggal tidak dikabari apa pun.
      assert notifications_for(meninggal.user.id) == []
      assert Offboarding.my_offboarding(meninggal.employee.id, meninggal.user) == nil
      refute Offboarding.menu_flags(meninggal.user).employee
      refute Offboarding.can_view_offboarding?(meninggal.user, meninggal_off)

      phk =
        employee_with_account(%{
          name: "PHK Uji",
          supervisor_id: ctx.supervisor.employee.id,
          department_id: ctx.department.id
        })

      {:ok, phk_off} =
        Offboarding.start_offboarding(ctx.hr, phk.employee.id, %{
          "exit_type" => "phk",
          "effective_on" => Date.to_iso8601(ctx.today),
          "notify_employee" => "false",
          "exit_reason_detail" => "Rincian sangat sensitif"
        })

      refute task_by_title(phk_off, "Exit interview")
      refute phk_off.notify_employee
      assert notifications_for(phk.user.id) == []
      refute Offboarding.can_view_offboarding?(phk.user, phk_off)
    end

    test "snapshot tidak berubah saat template disunting; validasi template" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)
      template_task = hd(ctx.template.tasks)

      {:ok, _} =
        Offboarding.update_template_task(ctx.hr, template_task, %{"title" => "Berubah"})

      {:ok, _} = Offboarding.delete_template_task(ctx.hr, Enum.at(ctx.template.tasks, 1))

      reloaded = Offboarding.get_offboarding(offboarding.id)
      assert length(reloaded.tasks) == 14
      refute Enum.any?(reloaded.tasks, &(&1.title == "Berubah"))

      assert {:error, %Ecto.Changeset{}} =
               Offboarding.create_template_task(ctx.hr, ctx.template, %{
                 "title" => "Label tanpa nama",
                 "assignee_kind" => "label"
               })

      assert {:error, %Ecto.Changeset{}} =
               Offboarding.create_template_task(ctx.hr, ctx.template, %{
                 "title" => "Offset jauh",
                 "due_offset_days" => "91"
               })

      assert {:error, %Ecto.Changeset{}} =
               Offboarding.create_template_task(ctx.hr, ctx.template, %{
                 "title" => "Sensitif atasan",
                 "assignee_kind" => "atasan",
                 "sensitive" => "true"
               })

      assert {:error, %Ecto.Changeset{}} =
               Offboarding.create_template_task(ctx.hr, ctx.template, %{
                 "title" => "Jenis aneh",
                 "applies_to_exit_types" => ["kabur"]
               })

      # Tugas karyawan custom tidak pernah tersalin untuk meninggal.
      {:ok, _} =
        Offboarding.create_template_task(ctx.hr, ctx.template, %{
          "title" => "Tugas karyawan sendiri",
          "assignee_kind" => "karyawan",
          "sort_order" => "99"
        })

      meninggal = employee_with_account(%{name: "Meninggal Dua"})

      {:ok, meninggal_off} =
        Offboarding.start_offboarding(ctx.hr, meninggal.employee.id, %{
          "exit_type" => "meninggal",
          "effective_on" => Date.to_iso8601(ctx.today)
        })

      refute task_by_title(meninggal_off, "Tugas karyawan sendiri")
    end

    test "satu berjalan per karyawan, mulai wajib jenis + hari terakhir, karyawan nonaktif boleh susulan" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)

      assert {:error, {:already_running, running}} =
               Offboarding.start_offboarding(ctx.hr, ctx.employee.employee.id, %{
                 "exit_type" => "resign",
                 "effective_on" => Date.to_iso8601(ctx.effective_on)
               })

      assert running.id == offboarding.id

      other = employee_with_account(%{name: "Tanpa Jenis"})

      assert {:error, :invalid_exit_type} =
               Offboarding.start_offboarding(ctx.hr, other.employee.id, %{
                 "effective_on" => Date.to_iso8601(ctx.today)
               })

      assert {:error, :effective_on_required} =
               Offboarding.start_offboarding(ctx.hr, other.employee.id, %{
                 "exit_type" => "resign"
               })

      assert {:error, :unauthorized} =
               Offboarding.start_offboarding(ctx.supervisor.user, other.employee.id, %{
                 "exit_type" => "resign",
                 "effective_on" => Date.to_iso8601(ctx.today)
               })

      # Susulan: karyawan sudah nonaktif tetap boleh dimulai,
      # tugas karyawan nonaktif tampil terpenuhi.
      {:ok, _} =
        other.employee
        |> Employees.Employee.changeset(%{active: false})
        |> Repo.update()

      {:ok, susulan} =
        Offboarding.start_offboarding(ctx.hr, other.employee.id, %{
          "exit_type" => "kontrak_selesai",
          "effective_on" => Date.to_iso8601(Date.add(ctx.today, -3))
        })

      entry = Offboarding.decorate(susulan, ctx.today, ctx.hr)
      assert task_entry(entry, "Data karyawan dinonaktifkan").status == "selesai"
    end
  end

  describe "UAT-31 resign sampai selesai" do
    test "atasan centang, karyawan lihat Saya, cuti/shift/paklaring/slip, nonaktifkan, selesai + kabar" do
      ctx = org()
      employee = ctx.employee.employee

      assignment_fixture(%{
        employee: employee,
        effective_from: Date.add(ctx.today, -30)
      })

      offboarding = offboarding_fixture(ctx)

      # Kabar mulai ke atasan + karyawan, netral tanpa jenis di email.
      assert "offboarding_started" in event_types_for(ctx.supervisor.user.id)
      assert "offboarding_started" in event_types_for(ctx.employee.user.id)

      for notification <-
            notifications_for(ctx.supervisor.user.id) ++
              notifications_for(ctx.employee.user.id) do
        refute notification.email_body =~ "Keluar Uji"
        refute notification.email_body =~ "Resign"
        refute notification.body =~ "Resign"
      end

      # Atasan mencentang serah terima; HR dikabari.
      handover = task_by_title(offboarding, "Serah terima pekerjaan")
      assert {:ok, _} = Offboarding.complete_task(ctx.supervisor.user, handover.id, "Beres")
      assert "offboarding_task_completed" in event_types_for(ctx.hr.id)

      # Karyawan melihat Offboarding Saya tanpa tugas sensitif.
      my = Offboarding.my_offboarding(employee.id, ctx.employee.user)
      assert my.total == 12
      refute task_entry(my, "Penyelesaian hak")
      refute task_entry(my, "Exit interview")

      # HR mencatat sisa cuti: snapshot tampil dan tidak berubah
      # walau saldo berubah sesudahnya.
      {:ok, summary} = Leave.balance_summary(employee, ctx.effective_on)
      assert summary.total_remaining == 12

      {:ok, offboarding} = Offboarding.record_leave_balance(ctx.hr, offboarding.id)
      assert offboarding.leave_remaining_days == 12
      assert offboarding.leave_snapshot_year == ctx.effective_on.year

      assert {:error, :reason_required} =
               Offboarding.record_leave_balance(ctx.hr, offboarding.id)

      balance = Repo.get_by!(Leave.Balance, employee_id: employee.id, year: ctx.effective_on.year)

      {:ok, _} =
        balance |> Leave.Balance.changeset(%{used_days: 5}) |> Repo.update()

      reloaded = Offboarding.get_offboarding(offboarding.id)
      assert reloaded.leave_remaining_days == 12

      # Tutup shift pada hari terakhir.
      entry = Offboarding.decorate(reloaded, ctx.today, ctx.hr)
      assert task_entry(entry, "Penugasan shift").status == "belum"

      assert {:ok, %{closed: 1, removed_future: 0}} =
               Offboarding.close_shift_assignments(ctx.hr, offboarding.id)

      entry =
        Offboarding.get_offboarding(offboarding.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      assert task_entry(entry, "Penugasan shift").status == "selesai"

      # Paklaring terarsip sebagai jenis dokumen baru.
      assert "paklaring" in Documents.kinds()
      refute "paklaring" in Documents.supervisor_visible_kinds()
      document_fixture(ctx.hr, employee, %{"kind" => "paklaring"})

      entry =
        Offboarding.get_offboarding(offboarding.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      assert task_entry(entry, "Paklaring").status == "selesai"

      # Slip periode hari terakhir terbit -> tugas slip terpenuhi.
      marker = Offboarding.payroll_marker(reloaded)
      assert marker.status == :no_run
      publish_payslip(employee, ctx.effective_on)
      assert Offboarding.payroll_marker(reloaded).status == :published

      entry =
        Offboarding.get_offboarding(offboarding.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      assert task_entry(entry, "Slip gaji terakhir").status == "selesai"

      # Selesaikan semua tugas manual tersisa oleh HR/atasan.
      offboarding = Offboarding.get_offboarding(offboarding.id)

      for task <- offboarding.tasks, task.kind == "manual", task.status == "belum" do
        actor = if task.assignee_kind == "atasan", do: ctx.supervisor.user, else: ctx.hr
        assert {:ok, _} = Offboarding.complete_task(actor, task.id)
      end

      # Nonaktifkan akun + karyawan sesudah hari terakhir.
      hr2 = hr_user()
      after_effective = Date.add(ctx.effective_on, 1)

      assert {:ok, _} =
               Offboarding.deactivate_account(ctx.hr, offboarding.id, nil, after_effective)

      assert {:ok, _} =
               Offboarding.deactivate_employee(ctx.hr, offboarding.id, nil, after_effective)

      # Semua tuntas -> selesai otomatis + kabar HR/atasan.
      finished = Offboarding.get_offboarding(offboarding.id)
      assert finished.status == "selesai"
      assert finished.completed_at
      assert "offboarding_completed" in event_types_for(ctx.supervisor.user.id)
      assert "offboarding_account_deactivated" in event_types_for(hr2.id)
      assert "offboarding_employee_deactivated" in event_types_for(hr2.id)

      # Karyawan tidak bisa login lagi (akun nonaktif).
      user = Accounts.get_user!(ctx.employee.user.id)
      assert user.status == "nonaktif"
      refute Authorization.can?(user, "offboarding.view")
      assert Repo.get!(Employees.Employee, employee.id).active == false
    end
  end

  describe "tugas otomatis enam-enamnya (§6)" do
    test "akun: tanpa akun terpenuhi, aktif belum, nonaktif terpenuhi, aktif lagi kembali belum berpenanda" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)
      entry = Offboarding.decorate(offboarding, ctx.today, ctx.hr)
      assert task_entry(entry, "Akun HRIS").status == "belum"

      # Tugas otomatis tidak bisa dicentang manual.
      account_task = task_by_kind(offboarding, "account_deactivated")
      assert {:error, :auto_task} = Offboarding.complete_task(ctx.hr, account_task.id)

      assert {:ok, _} =
               Offboarding.deactivate_account(
                 ctx.hr,
                 offboarding.id,
                 "Efektif segera",
                 ctx.today
               )

      # Sinkron mencatat terpenuhi + kabar sekali.
      assert %{auto_completed: count} = Offboarding.sync_auto_tasks(ctx.today)
      assert count >= 1
      assert "offboarding_auto_task_completed" in event_types_for(ctx.hr.id)

      # Akun diaktifkan kembali di Setting -> kembali belum berpenanda.
      admin = user_with_role_fixture("system_admin")
      user = Accounts.get_user!(ctx.employee.user.id)
      assert {:ok, _, _} = Setting.set_user_status(admin, user, "aktif")

      entry =
        Offboarding.get_offboarding(offboarding.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      account_entry = task_entry(entry, "Akun HRIS")
      assert account_entry.status == "belum"
      assert account_entry.marker == :previously_fulfilled

      # Tanpa akun sama sekali = terpenuhi.
      no_account = employee_with_account(%{name: "Tanpa Akun", account: false})

      {:ok, no_account_off} =
        Offboarding.start_offboarding(ctx.hr, no_account.employee.id, %{
          "exit_type" => "pensiun",
          "effective_on" => Date.to_iso8601(ctx.today)
        })

      entry = Offboarding.decorate(no_account_off, ctx.today, ctx.hr)
      assert task_entry(entry, "Akun HRIS").status == "selesai"

      assert {:error, :no_account} =
               Offboarding.deactivate_account(
                 ctx.hr,
                 no_account_off.id,
                 nil,
                 Date.add(ctx.today, 1)
               )
    end

    test "shift: penugasan masa depan dihapus, yang berakhir sebelum hari terakhir terpenuhi sejak awal" do
      ctx = org()
      employee = ctx.employee.employee

      assignment_fixture(%{
        employee: employee,
        effective_from: Date.add(ctx.today, -60),
        effective_until: Date.add(ctx.effective_on, -1)
      })

      offboarding = offboarding_fixture(ctx)
      entry = Offboarding.decorate(offboarding, ctx.today, ctx.hr)
      assert task_entry(entry, "Penugasan shift").status == "selesai"

      future_employee = employee_with_account(%{name: "Shift Masa Depan"})

      assignment_fixture(%{
        employee: future_employee.employee,
        effective_from: Date.add(ctx.effective_on, 7)
      })

      {:ok, future_off} =
        Offboarding.start_offboarding(ctx.hr, future_employee.employee.id, %{
          "exit_type" => "resign",
          "effective_on" => Date.to_iso8601(ctx.effective_on)
        })

      entry = Offboarding.decorate(future_off, ctx.today, ctx.hr)
      assert task_entry(entry, "Penugasan shift").status == "belum"

      assert {:ok, %{closed: 0, removed_future: 1}} =
               Offboarding.close_shift_assignments(ctx.hr, future_off.id)

      entry =
        Offboarding.get_offboarding(future_off.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      assert task_entry(entry, "Penugasan shift").status == "selesai"
    end

    test "cuti Harian berpenanda TBD; slip draf belum terpenuhi; paklaring dihapus kembali belum" do
      ctx = org()

      harian = employee_with_account(%{name: "Harian Cuti", status: "harian"})

      {:ok, harian_off} =
        Offboarding.start_offboarding(ctx.hr, harian.employee.id, %{
          "exit_type" => "kontrak_selesai",
          "effective_on" => Date.to_iso8601(ctx.effective_on)
        })

      # Tugas cuti tidak tersalin untuk Harian, tapi pencatatan
      # manual tetap berpenanda TBD tanpa angka.
      {:ok, harian_off} = Offboarding.record_leave_balance(ctx.hr, harian_off.id)
      assert harian_off.leave_daily_tbd
      assert harian_off.leave_remaining_days == nil

      offboarding = offboarding_fixture(ctx)
      publish_payslip(ctx.employee.employee, ctx.effective_on, "draft")
      entry = Offboarding.decorate(offboarding, ctx.today, ctx.hr)
      assert task_entry(entry, "Slip gaji terakhir").status == "belum"
      assert Offboarding.payroll_marker(offboarding).status == :draft

      paklaring = document_fixture(ctx.hr, ctx.employee.employee, %{"kind" => "paklaring"})
      Offboarding.sync_auto_tasks(ctx.today)

      entry =
        Offboarding.get_offboarding(offboarding.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      assert task_entry(entry, "Paklaring").status == "selesai"

      assert {:ok, _} = Documents.delete(ctx.hr, paklaring, "Salah unggah")

      entry =
        Offboarding.get_offboarding(offboarding.id) |> Offboarding.decorate(ctx.today, ctx.hr)

      paklaring_entry = task_entry(entry, "Paklaring")
      assert paklaring_entry.status == "belum"
      assert paklaring_entry.marker == :previously_fulfilled
    end
  end

  describe "penonaktifan manual HR (§5.3) + UAT-32 guard" do
    test "sebelum hari terakhir wajib alasan; token sesi terhapus; akun sendiri + System Admin terakhir ditolak" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)

      assert {:error, :early_reason_required} =
               Offboarding.deactivate_account(ctx.hr, offboarding.id, nil, ctx.today)

      assert {:error, :early_reason_required} =
               Offboarding.deactivate_employee(ctx.hr, offboarding.id, "", ctx.today)

      # Token sesi karyawan ada, lalu terhapus saat dinonaktifkan.
      {:ok, _token} =
        Repo.insert(%UserToken{
          user_id: ctx.employee.user.id,
          token: :crypto.strong_rand_bytes(32),
          context: "session"
        })

      assert {:ok, _} =
               Offboarding.deactivate_account(
                 ctx.hr,
                 offboarding.id,
                 "PHK efektif segera",
                 ctx.today
               )

      assert Repo.all_by(UserToken, user_id: ctx.employee.user.id) == []

      assert {:error, :already_inactive} =
               Offboarding.deactivate_account(ctx.hr, offboarding.id, "lagi", ctx.today)

      # Akun sendiri: HR memulai offboarding dirinya, tidak bisa
      # menonaktifkan akunnya sendiri dari detail.
      hr_employee = employee_with_account(%{name: "HR Sendiri", user_id: nil}, "hr")
      # Hubungkan karyawan ke akun HR yang sama.
      {:ok, hr_employee_record} =
        hr_employee.employee
        |> Employees.Employee.changeset(%{user_id: ctx.hr.id})
        |> Repo.update()

      {:ok, own_off} =
        Offboarding.start_offboarding(ctx.hr, hr_employee_record.id, %{
          "exit_type" => "resign",
          "effective_on" => Date.to_iso8601(ctx.today)
        })

      assert {:error, :cannot_change_own_status} =
               Offboarding.deactivate_account(
                 ctx.hr,
                 own_off.id,
                 nil,
                 Date.add(ctx.today, 1)
               )

      # System Admin aktif terakhir tidak bisa dinonaktifkan,
      # bahkan oleh HR manage lain.
      admin = user_with_role_fixture("system_admin")
      admin_employee = employee_with_account(%{name: "Admin Terakhir", account: false})

      {:ok, admin_employee_record} =
        admin_employee.employee
        |> Employees.Employee.changeset(%{user_id: admin.id})
        |> Repo.update()

      {:ok, admin_off} =
        Offboarding.start_offboarding(ctx.hr, admin_employee_record.id, %{
          "exit_type" => "pensiun",
          "effective_on" => Date.to_iso8601(ctx.today)
        })

      # Pastikan hanya satu System Admin aktif: nonaktifkan admin
      # lain yang mungkin dibuat fixture sebelumnya di test ini.
      for other <- Authorization.users_with_role_slugs(["system_admin"]),
          other.id != admin.id do
        {:ok, _, _} = Setting.set_user_status(admin, other, "nonaktif")
      end

      assert Setting.active_admin_count() == 1

      assert {:error, :last_system_admin} =
               Offboarding.deactivate_account(
                 ctx.hr,
                 admin_off.id,
                 nil,
                 Date.add(ctx.today, 1)
               )

      assert Accounts.get_user!(admin.id).status == "aktif"
    end

    test "batal tidak mengaktifkan kembali akun/karyawan; lewati/buka kembali beralasan + riwayat" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)
      after_effective = Date.add(ctx.effective_on, 1)

      {:ok, _} = Offboarding.deactivate_account(ctx.hr, offboarding.id, nil, after_effective)
      {:ok, _} = Offboarding.deactivate_employee(ctx.hr, offboarding.id, nil, after_effective)

      assert {:error, :reason_required} =
               Offboarding.cancel_offboarding(ctx.hr, offboarding.id, "")

      {:ok, cancelled} = Offboarding.cancel_offboarding(ctx.hr, offboarding.id, "Batal resign")
      assert cancelled.status == "dibatalkan"
      assert Accounts.get_user!(ctx.employee.user.id).status == "nonaktif"
      assert Repo.get!(Employees.Employee, ctx.employee.employee.id).active == false
      assert "offboarding_cancelled" in event_types_for(ctx.supervisor.user.id)

      # Lewati/buka kembali pada offboarding lain.
      other =
        employee_with_account(%{name: "Lewati Uji", supervisor_id: ctx.supervisor.employee.id})

      {:ok, other_off} =
        Offboarding.start_offboarding(ctx.hr, other.employee.id, %{
          "exit_type" => "resign",
          "effective_on" => Date.to_iso8601(ctx.effective_on)
        })

      task = task_by_title(other_off, "Bawahan dialihkan")
      assert {:error, :unauthorized} = Offboarding.skip_task(ctx.supervisor.user, task.id, "x")
      assert {:error, :reason_required} = Offboarding.skip_task(ctx.hr, task.id, "")
      assert {:ok, _} = Offboarding.skip_task(ctx.hr, task.id, "Tidak punya bawahan")

      # Kabar lewati ke penanggung jawab + atasan tanpa alasan.
      skipped =
        Enum.filter(
          notifications_for(ctx.supervisor.user.id),
          &(&1.event_type == "offboarding_task_skipped")
        )

      assert skipped != []
      refute hd(skipped).body =~ "Tidak punya bawahan"
      refute hd(skipped).email_body =~ "Tidak punya bawahan"

      assert {:ok, _} = Offboarding.reopen_task(ctx.hr, task.id, "Ternyata punya bawahan")

      history_actions =
        Offboarding.get_offboarding(other_off.id).history |> Enum.map(& &1.action)

      assert "tugas_dilewati" in history_actions
      assert "tugas_dibuka_kembali" in history_actions
    end
  end

  describe "matriks + sensitivitas (§10.3, UAT-32)" do
    test "view tanpa rincian, atasan/karyawan tanpa tugas sensitif, penunjuk akun, orang lain ditolak" do
      ctx = org()

      {:ok, offboarding} =
        Offboarding.start_offboarding(ctx.hr, ctx.employee.employee.id, %{
          "exit_type" => "phk",
          "effective_on" => Date.to_iso8601(ctx.effective_on),
          "exit_reason_detail" => "Rincian PHK rahasia"
        })

      viewer = user_with_permissions_fixture(["offboarding.view"])
      assert Offboarding.can_view_offboarding?(viewer, offboarding)
      refute Offboarding.can_manage?(viewer)

      view_entry = Offboarding.decorate(offboarding, ctx.today, viewer)
      assert view_entry.total == length(offboarding.tasks)

      supervisor_entry = Offboarding.decorate(offboarding, ctx.today, ctx.supervisor.user)
      refute task_entry(supervisor_entry, "Penyelesaian hak")
      assert supervisor_entry.total == view_entry.total - 1

      employee_entry = Offboarding.decorate(offboarding, ctx.today, ctx.employee.user)
      refute task_entry(employee_entry, "Penyelesaian hak")

      # Tugas sensitif hanya dicentang manage.
      sensitive = task_by_title(offboarding, "Penyelesaian hak")
      refute Offboarding.can_complete_task?(ctx.supervisor.user, offboarding, sensitive)
      refute Offboarding.can_complete_task?(viewer, offboarding, sensitive)
      assert Offboarding.can_complete_task?(ctx.hr, offboarding, sensitive)
      assert {:ok, _} = Offboarding.complete_task(ctx.hr, sensitive.id, "Catatan hak rahasia")

      # Penunjuk akun: bisa lihat + centang tugasnya, sensitif
      # tidak boleh ditunjuk ke non-manage.
      assignee = user_with_role_fixture("karyawan")
      handover = task_by_title(offboarding, "Serah terima pekerjaan")

      assert {:error, :sensitive_task} =
               Offboarding.assign_task_user(ctx.hr, sensitive.id, assignee.id)

      assert {:ok, _} = Offboarding.assign_task_user(ctx.hr, handover.id, assignee.id)
      assert Offboarding.can_view_offboarding?(assignee, offboarding)
      assert {:ok, _} = Offboarding.complete_task(assignee, handover.id)

      stranger = user_with_role_fixture("karyawan")
      refute Offboarding.can_view_offboarding?(stranger, offboarding)

      # Atasan bukan bawahan ditolak.
      other_supervisor = employee_with_account(%{name: "Atasan Lain"}, "atasan")
      refute Offboarding.can_view_offboarding?(other_supervisor.user, offboarding)

      # Jenis diubah hanya manage beralasan; detail riwayat netral.
      assert {:error, :unauthorized} =
               Offboarding.change_exit_type(viewer, offboarding.id, "resign", "x")

      assert {:error, :reason_required} =
               Offboarding.change_exit_type(ctx.hr, offboarding.id, "resign", "")

      {:ok, changed} =
        Offboarding.change_exit_type(ctx.hr, offboarding.id, "resign", "Koreksi HR")

      assert changed.exit_type == "resign"

      history = Offboarding.get_offboarding(offboarding.id).history
      jenis_history = Enum.find(history, &(&1.action == "jenis_diubah"))
      refute to_string(jenis_history.detail) =~ "phk"
      refute to_string(jenis_history.detail) =~ "resign"
    end
  end

  describe "peringatan keterkaitan (§5.2)" do
    test "appraisal/pelatihan/bawahan/antrean/cuti mendatang/onboarding muncul, tidak memblokir" do
      ctx = org()
      employee = ctx.employee.employee

      # Bawahan aktif.
      _subordinate =
        employee_with_account(%{name: "Bawahan Uji", supervisor_id: employee.id})

      # Antrean cuti menunggu karyawan ini sebagai atasan.
      requester =
        employee_with_account(%{name: "Pengaju Uji", supervisor_id: employee.id})

      {:ok, _leave} =
        Leave.create_request(requester.employee, %{
          leave_type: "tahunan",
          start_date: Date.add(ctx.today, 3),
          end_date: Date.add(ctx.today, 4),
          reason: "Keperluan"
        })

      # Cuti disetujui sesudah hari terakhir untuk karyawan keluar.
      {:ok, future_leave} =
        Leave.create_request(employee, %{
          leave_type: "tahunan",
          start_date: Date.add(ctx.effective_on, 7),
          end_date: Date.add(ctx.effective_on, 8),
          reason: "Liburan"
        })

      {:ok, future_leave} =
        future_leave
        |> Leave.Request.changeset(%{status: "disetujui"})
        |> Repo.update()

      assert future_leave.status == "disetujui"

      # Lembur disetujui sesudah hari terakhir.
      {:ok, overtime} =
        Overtime.create_request(employee, %{
          planned_start_at:
            Attendance.jakarta_to_utc(
              NaiveDateTime.new!(Date.add(ctx.effective_on, 2), ~T[16:00:00])
            ),
          planned_end_at:
            Attendance.jakarta_to_utc(
              NaiveDateTime.new!(Date.add(ctx.effective_on, 2), ~T[18:00:00])
            ),
          reason: "Mengejar target",
          rate_mode: "per_jam",
          day_type: "biasa"
        })

      {:ok, _} =
        overtime |> Overtime.Request.changeset(%{status: "disetujui"}) |> Repo.update()

      # Appraisal berjalan: siklus dibuka sesudah karyawan ada.
      cycle = Hris.AppraisalFixtures.opened_cycle_fixture(ctx.hr)
      assert cycle.status == "berjalan"

      # Pelatihan sesi mendatang sesudah hari terakhir.
      session =
        Hris.TrainingFixtures.session_fixture(ctx.hr, %{
          "starts_at" =>
            Hris.TrainingFixtures.jakarta_datetime(Date.add(ctx.effective_on, 5), ~T[09:00:00]),
          "ends_at" =>
            Hris.TrainingFixtures.jakarta_datetime(Date.add(ctx.effective_on, 5), ~T[15:00:00])
        })

      _participant = Hris.TrainingFixtures.participant_fixture(ctx.hr, session, employee)

      # Onboarding masih berjalan.
      Onboarding.seed_default_template!()
      {:ok, _onboarding} = Onboarding.start_onboarding(ctx.hr, employee.id, %{})

      warnings = Offboarding.warnings(employee.id, ctx.effective_on)
      kinds = Enum.map(warnings, & &1.kind)
      assert :appraisal in kinds
      assert :training in kinds
      assert :subordinates in kinds
      assert :approval_queue in kinds
      assert :future_approved in kinds
      assert :onboarding in kinds

      # Peringatan tidak memblokir mulai offboarding.
      assert {:ok, _offboarding} =
               Offboarding.start_offboarding(ctx.hr, employee.id, %{
                 "exit_type" => "resign",
                 "effective_on" => Date.to_iso8601(ctx.effective_on)
               })
    end
  end

  describe "pengingat + sinkron + ringkasan (§9)" do
    test "bucket H-1/hari-H/lewat dedupe, meninggal/tidak dikabari tanpa kabar, ringkasan akun menonjol" do
      ctx = org()

      # Hari terakhir besok: tugas tenggat hari terakhir = H-1,
      # exit interview tenggat hari ini = hari-H.
      {:ok, offboarding} =
        Offboarding.start_offboarding(ctx.hr, ctx.employee.employee.id, %{
          "exit_type" => "resign",
          "effective_on" => Date.to_iso8601(Date.add(ctx.today, 1))
        })

      result = Offboarding.send_task_reminders(ctx.today)
      assert result.created > 0
      assert "offboarding_task_reminder" in event_types_for(ctx.supervisor.user.id)

      # Dedupe: jalan lagi tidak menggandakan.
      assert Offboarding.send_task_reminders(ctx.today).created == 0

      # Lewat tenggat: worker mati beberapa hari, bucket lewat tetap terkirim sekali.
      later = Date.add(ctx.today, 10)
      assert Offboarding.send_task_reminders(later).created > 0
      assert Offboarding.send_task_reminders(later).created == 0

      # Ringkasan mingguan tanpa nama/jenis, akun ditandai.
      assert Offboarding.send_overdue_summary(later).created > 0

      summary =
        notifications_for(ctx.hr.id)
        |> Enum.find(&(&1.event_type == "offboarding_overdue_summary"))

      assert summary.body =~ "akun belum dinonaktifkan"
      refute summary.body =~ "Keluar Uji"
      refute summary.email_body =~ "Keluar Uji"
      refute summary.email_body =~ "Resign"

      # Karyawan tidak dikabari: tidak ada pengingat ke karyawan.
      quiet =
        employee_with_account(%{name: "Diam Uji", supervisor_id: ctx.supervisor.employee.id})

      {:ok, _quiet_off} =
        Offboarding.start_offboarding(ctx.hr, quiet.employee.id, %{
          "exit_type" => "phk",
          "effective_on" => Date.to_iso8601(ctx.today),
          "notify_employee" => "false"
        })

      Offboarding.send_task_reminders(Date.add(ctx.today, 3))
      assert notifications_for(quiet.user.id) == []

      # Kategori + preferensi email.
      assert "offboarding" in Notifications.categories()
      assert Notifications.email_preferences(ctx.hr.id)["offboarding"]
      assert {:ok, _} = Notifications.set_email_preference(ctx.hr.id, "offboarding", false)
      refute Notifications.email_preferences(ctx.hr.id)["offboarding"]

      # Worker Reminders menjalankan sinkron + pengingat offboarding.
      assert {:ok, result} =
               Hris.Notifications.Workers.Reminders.perform(%Oban.Job{
                 args: %{"today" => Date.to_iso8601(later)}
               })

      assert Map.has_key?(result, "offboarding_sync")
      assert Map.has_key?(result, "offboarding_reminders")
      assert Map.has_key?(result, "offboarding_overdue_summary")
      assert offboarding.id
    end

    test "sinkron membuka kembali selesai bila data otomatis hilang" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)

      # Selesaikan manual semua + otomatis terpenuhi, lalu selesai.
      publish_payslip(ctx.employee.employee, ctx.effective_on)
      document_fixture(ctx.hr, ctx.employee.employee, %{"kind" => "paklaring"})
      {:ok, _} = Offboarding.record_leave_balance(ctx.hr, offboarding.id)
      {:ok, _} = Offboarding.close_shift_assignments(ctx.hr, offboarding.id)

      after_effective = Date.add(ctx.effective_on, 1)
      {:ok, _} = Offboarding.deactivate_account(ctx.hr, offboarding.id, nil, after_effective)
      {:ok, _} = Offboarding.deactivate_employee(ctx.hr, offboarding.id, nil, after_effective)

      offboarding = Offboarding.get_offboarding(offboarding.id)

      for task <- offboarding.tasks, task.kind == "manual", task.status == "belum" do
        actor = if task.assignee_kind == "atasan", do: ctx.supervisor.user, else: ctx.hr
        assert {:ok, _} = Offboarding.complete_task(actor, task.id)
      end

      assert Offboarding.get_offboarding(offboarding.id).status == "selesai"
      Offboarding.sync_auto_tasks(ctx.today)

      # Akun diaktifkan kembali -> sinkron membuka kembali.
      admin = user_with_role_fixture("system_admin")
      user = Accounts.get_user!(ctx.employee.user.id)
      {:ok, _, _} = Setting.set_user_status(admin, user, "aktif")

      assert %{reopened: 1} = Offboarding.sync_auto_tasks(ctx.today)
      assert Offboarding.get_offboarding(offboarding.id).status == "berjalan"
      assert "offboarding_reopened" in event_types_for(ctx.supervisor.user.id)
    end
  end

  describe "daftar, panel dashboard, laporan (§10)" do
    test "filter daftar + panel kontrak berakhir 30 hari belum dimulai tanpa jenis" do
      ctx = org()
      offboarding = offboarding_fixture(ctx)

      contract_employee =
        employee_with_account(%{
          name: "Kontrak Mau Habis",
          status: "kontrak",
          contract_until: Date.add(ctx.today, 20),
          department_id: ctx.department.id
        })

      entries = Offboarding.list_offboardings(actor: ctx.hr, status: "berjalan")
      assert Enum.map(entries, & &1.offboarding.id) == [offboarding.id]
      assert Offboarding.list_offboardings(actor: ctx.hr, exit_type: "phk") == []
      assert Offboarding.list_offboardings(actor: ctx.hr, search: "Keluar") != []
      assert Offboarding.list_offboardings(actor: ctx.hr, effective_soon: true) != []

      panel = Offboarding.dashboard_panel(ctx.today)
      assert panel.running_count == 1
      assert panel.contract_ending_count == 1
      assert hd(panel.contract_ending).id == contract_employee.employee.id

      # Sesudah offboarding dimulai, sinyal kontrak hilang.
      {:ok, _} =
        Offboarding.start_offboarding(ctx.hr, contract_employee.employee.id, %{
          "exit_type" => "kontrak_selesai",
          "effective_on" => Date.to_iso8601(Date.add(ctx.today, 20))
        })

      assert Offboarding.dashboard_panel(ctx.today).contract_ending_count == 0
    end

    test "laporan CSV/XLSX/PDF tanpa rincian/catatan/snapshot, permission ganda, audit" do
      ctx = org()

      {:ok, offboarding} =
        Offboarding.start_offboarding(ctx.hr, ctx.employee.employee.id, %{
          "exit_type" => "phk",
          "effective_on" => Date.to_iso8601(ctx.effective_on),
          "exit_reason_detail" => "Rincian PHK rahasia"
        })

      sensitive = task_by_title(offboarding, "Penyelesaian hak")
      {:ok, _} = Offboarding.complete_task(ctx.hr, sensitive.id, "Catatan hak rahasia")
      {:ok, _} = Offboarding.record_leave_balance(ctx.hr, offboarding.id)

      assert Reports.permissions_for("offboarding") == ["reports.export", "offboarding.view"]

      params = %{
        "format" => "csv",
        "dataset" => "daftar",
        "date_from" => Date.to_iso8601(Date.add(ctx.today, -30)),
        "date_to" => Date.to_iso8601(Date.add(ctx.today, 60))
      }

      assert {:ok, file} = Reports.build_file("offboarding", params, ctx.hr)
      assert file.binary =~ "Keluar Uji"
      assert file.binary =~ "PHK"
      refute file.binary =~ "Rincian PHK rahasia"
      refute file.binary =~ "Catatan hak rahasia"

      assert {:ok, tugas_file} =
               Reports.build_file(
                 "offboarding",
                 Map.put(params, "dataset", "tugas"),
                 ctx.hr
               )

      assert tugas_file.binary =~ "Penyelesaian hak"
      refute tugas_file.binary =~ "Catatan hak rahasia"
      refute tugas_file.binary =~ "Rincian PHK rahasia"

      assert {:ok, xlsx} =
               Reports.build_file("offboarding", Map.put(params, "format", "xlsx"), ctx.hr)

      assert xlsx.binary != ""

      assert {:ok, pdf} =
               Reports.build_file("offboarding", Map.put(params, "format", "pdf"), ctx.hr)

      assert pdf.binary =~ "%PDF"
      assert Enum.map(pdf.datasets, & &1.key) == ["offboarding"]

      logs = Reports.log_export!(ctx.hr, file)
      assert [%{report: "offboarding"}] = logs
    end
  end
end
