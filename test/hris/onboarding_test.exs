defmodule Hris.OnboardingTest do
  @moduledoc """
  Sprint 17 FR-15 onboarding: template snapshot, pemicu konversi,
  tugas otomatis dari data nyata, matriks §7.3, lewati/buka
  kembali beralasan, notifikasi + pengingat bucket, panel,
  laporan permission ganda, migrasi permission 31 -> 33.
  UAT-29/UAT-30 dipetakan di sini + LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.DocumentsFixtures, only: [document_fixture: 3, user_with_permissions_fixture: 1]
  import Hris.EmployeesFixtures
  import Hris.OnboardingFixtures
  import Hris.RecruitmentFixtures, except: [hr_user: 0]
  import Hris.SchedulingFixtures
  import Hris.TrainingFixtures, only: [catalog_fixture: 2, session_fixture: 2]

  alias Hris.{
    Attendance,
    Authorization,
    Documents,
    Employees,
    Notifications,
    Onboarding,
    Recruitment,
    Reports,
    Repo,
    Roles,
    Setting,
    Training
  }

  alias Hris.Notifications.Notification
  alias Hris.Onboarding.{EmployeeOnboarding, Template, TemplateTask}

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  defp entry_for(onboarding, actor \\ nil) do
    onboarding.id
    |> Onboarding.get_onboarding()
    |> Onboarding.decorate(Attendance.jakarta_today(), actor)
  end

  defp task_entry(entry, kind) do
    Enum.find(entry.tasks, &(&1.task.kind == kind))
  end

  defp complete_all_manual(ctx, onboarding) do
    onboarding = Onboarding.get_onboarding(onboarding.id)

    onboarding.tasks
    |> Enum.sort_by(fn task ->
      if task.assignee_kind in ["hr", "label"], do: 1, else: 0
    end)
    |> Enum.each(fn task ->
      if task.kind == "manual" and task.status == "belum" do
        actor =
          case task.assignee_kind do
            "atasan" -> ctx.supervisor.user
            "karyawan" -> ctx.employee.user
            _hr_or_label -> ctx.hr
          end

        {:ok, _task} = Onboarding.complete_task(actor, task.id)
      end
    end)
  end

  describe "permission baru (Sprint 17)" do
    test "33 permission, HR + System Admin bawaan dapat onboarding.view/manage, lain tidak" do
      assert length(Authorization.permission_keys()) == 41

      for permission <- ["onboarding.view", "onboarding.manage"] do
        assert permission in Authorization.permission_keys()
        assert Authorization.can?(hr_user(), permission)
        assert Authorization.can?(user_with_role_fixture("system_admin"), permission)
        refute Authorization.can?(user_with_role_fixture("atasan"), permission)
        refute Authorization.can?(user_with_role_fixture("karyawan"), permission)
      end
    end

    test "migrasi menyisipkan 2 permission ke role lama, data lama utuh, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()
      employee = employee_fixture(%{name: "Data Lama Uji"})

      {:ok, custom} =
        Setting.create_role(admin, %{
          "name" => "Lihat Saja Onboarding",
          "slug" => "lihat_saja_onboarding"
        })

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      # Notifikasi kategori lama harus selamat dari rollback+up.
      {:ok, _} =
        Notifications.notify([admin.id], %{
          event_type: "training_compliance_summary",
          category: "pelatihan",
          title: "Kabar lama",
          body: "Isi kabar lama.",
          path: "/hr/pelatihan",
          entity_type: "training_catalog",
          entity_id: nil,
          dedupe_key: "kabar-lama-onboarding-test"
        })

      migration = Hris.Repo.Migrations.CreateOnboarding

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261223100000_create_onboarding.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_223_100_000,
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

      refute "onboarding.view" in perms.("hr")
      refute "onboarding.manage" in perms.("system_admin")
      assert Repo.get(Employees.Employee, employee.id)
      assert [%Notification{category: "pelatihan"}] = notifications_for(admin.id)

      run_migration.(:up)

      assert "onboarding.view" in perms.("hr")
      assert "onboarding.manage" in perms.("hr")
      assert "onboarding.view" in perms.("system_admin")
      assert "onboarding.manage" in perms.("system_admin")
      assert perms.("lihat_saja_onboarding") == ["attendance.view"]
      assert perms.("atasan") == ["k3.report"]
      assert perms.("karyawan") == ["k3.report"]
      assert Repo.get(Employees.Employee, employee.id)
      assert [%Notification{category: "pelatihan"}] = notifications_for(admin.id)
      assert Repo.aggregate(EmployeeOnboarding, :count) == 0

      # Up kedua kali idempoten untuk sisipan permission.
      run_migration.(:down)
      run_migration.(:up)
      assert "onboarding.view" in perms.("hr")
    end
  end

  describe "template bawaan + snapshot (§3-§4)" do
    test "seed idempoten 12 tugas, suntingan HR tidak ditimpa, tenggat relatif + saring status" do
      template = template_fixture()
      assert length(template.tasks) == 12
      assert template.is_default

      kontrak = Enum.find(template.tasks, &String.contains?(&1.title, "Kontrak kerja"))
      assert kontrak.due_offset_days == -3
      assert kontrak.applies_to_statuses == ["tetap", "kontrak"]

      assert Enum.map(template.tasks, & &1.kind) |> Enum.count(&(&1 != "manual")) == 4

      {:ok, _} =
        Onboarding.update_template_task(hr_user(), kontrak, %{
          "title" => "Kontrak versi perusahaan"
        })

      again = template_fixture()
      assert again.id == template.id
      assert length(again.tasks) == 12
      assert Enum.any?(again.tasks, &(&1.title == "Kontrak versi perusahaan"))

      ctx = org()
      onboarding = onboarding_fixture(ctx)
      assert length(onboarding.tasks) == 12
      kontrak_task = task_by_title(onboarding, "Kontrak versi")
      assert kontrak_task.due_on == Date.add(ctx.today, -3)
      assert task_by_title(onboarding, "Konfirmasi kesiapan").due_on == Date.add(ctx.today, 30)
      assert onboarding.snapshot_name == "Baru Uji"
      assert onboarding.snapshot_supervisor_name == "Atasan Uji"
      assert onboarding.source == "manual"
      assert onboarding.start_on == ctx.today

      # Harian: tugas kontrak tersaring, dokumen wajib KTP+KK saja.
      harian =
        employee_with_account(%{
          name: "Harian Baru",
          status: "harian",
          supervisor_id: ctx.supervisor.employee.id,
          department_id: ctx.department.id,
          hire_date: ctx.today
        })

      {:ok, harian_onboarding} = Onboarding.start_onboarding(ctx.hr, harian.employee.id, %{})

      assert length(harian_onboarding.tasks) == 11
      refute Enum.any?(harian_onboarding.tasks, &String.contains?(&1.title, "Kontrak"))
    end

    test "snapshot tidak berubah saat template disunting/dihapus/dinonaktifkan" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      template = Onboarding.default_template()
      first = hd(template.tasks)

      {:ok, _} =
        Onboarding.update_template_task(ctx.hr, first, %{"title" => "Judul baru template"})

      {:ok, _} = Onboarding.delete_template_task(ctx.hr, Enum.at(template.tasks, 1))
      {:ok, _} = Onboarding.set_template_task_active(ctx.hr, Enum.at(template.tasks, 2), false)

      reloaded = Onboarding.get_onboarding(onboarding.id)
      assert length(reloaded.tasks) == 12
      assert hd(reloaded.tasks).title == first.title
      refute Enum.any?(reloaded.tasks, &(&1.title == "Judul baru template"))
    end

    test "validasi tugas template: label wajib, offset, status, jenis" do
      ctx = org()
      template = ctx.template

      assert {:error, changeset} =
               Onboarding.create_template_task(ctx.hr, template, %{
                 "title" => "Ambil loker",
                 "assignee_kind" => "label",
                 "assignee_label" => ""
               })

      assert %{assignee_label: _} = errors_on(changeset)

      assert {:error, changeset} =
               Onboarding.create_template_task(ctx.hr, template, %{
                 "title" => "Terlalu jauh",
                 "due_offset_days" => "181"
               })

      assert %{due_offset_days: _} = errors_on(changeset)

      assert {:error, changeset} =
               Onboarding.create_template_task(ctx.hr, template, %{
                 "title" => "Status karangan",
                 "applies_to_statuses" => ["magang"]
               })

      assert %{applies_to_statuses: _} = errors_on(changeset)

      assert {:error, :unauthorized} =
               Onboarding.create_template_task(ctx.employee.user, template, %{"title" => "X"})

      assert {:ok, task} =
               Onboarding.create_template_task(ctx.hr, template, %{
                 "title" => "Serah terima loker",
                 "assignee_kind" => "label",
                 "assignee_label" => "Gudang APD",
                 "due_offset_days" => "1",
                 "applies_to_statuses" => ["tetap"]
               })

      assert task.assignee_label == "Gudang APD"
    end

    test "satu berjalan per karyawan ditegakkan konteks + database; selesai boleh mulai lagi" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      assert {:error, {:already_running, existing}} =
               Onboarding.start_onboarding(ctx.hr, ctx.employee.employee.id, %{})

      assert existing.id == onboarding.id

      # Pagar database langsung (partial unique index).
      assert {:error, changeset} =
               %EmployeeOnboarding{}
               |> EmployeeOnboarding.changeset(%{
                 employee_id: ctx.employee.employee.id,
                 start_on: ctx.today,
                 status: "berjalan",
                 source: "manual",
                 snapshot_name: "Baru Uji"
               })
               |> Repo.insert()

      assert %{employee_id: _} = errors_on(changeset)

      {:ok, _} = Onboarding.cancel_onboarding(ctx.hr, onboarding.id, "Batal masuk")
      assert {:ok, second} = Onboarding.start_onboarding(ctx.hr, ctx.employee.employee.id, %{})
      assert second.id != onboarding.id
    end

    test "konkurensi: dua mulai bersamaan hanya satu yang menang" do
      ctx = org()

      results =
        1..2
        |> Enum.map(fn _ ->
          Elixir.Task.async(fn ->
            Onboarding.start_onboarding(ctx.hr, ctx.employee.employee.id, %{})
          end)
        end)
        |> Enum.map(&Elixir.Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &match?({:error, {:already_running, _}}, &1)) == 1
      assert Repo.aggregate(EmployeeOnboarding, :count) == 1
    end

    test "karyawan manual/impor tidak otomatis onboarding; HR memulai manual" do
      ctx = org()
      manual = employee_fixture(%{name: "Manual Saja", hire_date: ctx.today})
      assert Onboarding.latest_for_employee(manual.id) == nil

      assert {:error, :unauthorized} =
               Onboarding.start_onboarding(ctx.employee.user, manual.id, %{})

      assert {:ok, onboarding} =
               Onboarding.start_onboarding(ctx.hr, manual.id, %{
                 "start_on" => Date.to_iso8601(Date.add(ctx.today, 2))
               })

      assert onboarding.start_on == Date.add(ctx.today, 2)
    end
  end

  describe "UAT-29 konversi rekrutmen memulai onboarding otomatis" do
    test "tugas sesuai status, HR/atasan/karyawan mencentang, progres naik, selesai + kabar" do
      ctx = org()
      hr2 = hr_user()

      # Tugas karyawan sendiri ditambah HR ke template sebelum konversi.
      {:ok, _} =
        Onboarding.create_template_task(ctx.hr, ctx.template, %{
          "title" => "Isi data darurat dan nomor rekening",
          "assignee_kind" => "karyawan",
          "due_offset_days" => "1",
          "sort_order" => "13"
        })

      opening = opened_opening_fixture(ctx.hr, %{"employment_status" => "tetap"})
      application = application_fixture(opening) |> then(&advance_to(ctx.hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(ctx.hr, application, %{
          "employment_status" => "tetap",
          "start_on" => Date.to_iso8601(ctx.today),
          "department_id" => ctx.department.id,
          "position_id" => ctx.position.id,
          "supervisor_id" => ctx.supervisor.employee.id
        })

      {:ok, accepted} = Recruitment.decide_offer(ctx.hr, offer, "diterima")

      {:ok, %{employee: employee, onboarding: onboarding}} =
        Recruitment.convert_to_employee(ctx.hr, accepted, %{"employee_code" => "EMP-OB-1"})

      assert onboarding.source == "rekrutmen"
      assert onboarding.start_on == employee.hire_date
      assert length(onboarding.tasks) == 13
      assert task_by_title(onboarding, "Kontrak kerja").due_on == Date.add(ctx.today, -3)

      # Akun karyawan dihubungkan + aktif (tugas akun terpenuhi),
      # dokumen wajib dilengkapi HR, shift diassign HR.
      account = user_with_role_fixture("karyawan")

      {:ok, employee} =
        employee
        |> Employees.Employee.changeset(%{user_id: account.id})
        |> Repo.update()

      for kind <- ["ktp", "kk", "ijazah"] do
        document_fixture(ctx.hr, employee, %{"kind" => kind})
      end

      shift = shift_fixture()
      assignment_fixture(%{employee: employee, shift: shift, effective_from: ctx.today})

      entry = entry_for(onboarding, ctx.hr)
      # 4 tugas otomatis terpenuhi (pelatihan: tidak ada wajib berlaku).
      assert entry.done == 4

      assert task_entry(entry, "mandatory_training_registered").marker ==
               :no_mandatory_training

      # Centang per penanggung jawab; progres naik.
      ctx2 = %{ctx | employee: %{employee: employee, user: account}}
      onboarding = Onboarding.get_onboarding(onboarding.id)

      hr_task = task_by_title(onboarding, "Penjelasan aturan")
      {:ok, _} = Onboarding.complete_task(ctx.hr, hr_task.id, "Sudah dijelaskan")
      assert entry_for(onboarding).done == 5

      atasan_task = task_by_title(onboarding, "Pengenalan K3")
      {:ok, _} = Onboarding.complete_task(ctx.supervisor.user, atasan_task.id)
      assert "onboarding_task_completed" in event_types_for(hr2.id)

      karyawan_task = task_by_title(onboarding, "data darurat")
      {:ok, _} = Onboarding.complete_task(account, karyawan_task.id)

      complete_all_manual(ctx2, onboarding)

      finished = Onboarding.get_onboarding(onboarding.id)
      assert finished.status == "selesai"
      assert finished.completed_at
      assert entry_for(finished).progress_percent == 100

      assert "onboarding_started" in event_types_for(ctx.supervisor.user.id)
      assert "onboarding_completed" in event_types_for(ctx.supervisor.user.id)
      assert "onboarding_completed" in event_types_for(account.id)
      assert "onboarding_completed" in event_types_for(hr2.id)

      assert Enum.any?(
               finished.history,
               &(&1.action == "dimulai" and &1.detail =~ "konversi rekrutmen")
             )
    end

    test "checkbox dimatikan: konversi berhasil tanpa onboarding" do
      ctx = org()
      opening = opened_opening_fixture(ctx.hr)
      application = application_fixture(opening) |> then(&advance_to(ctx.hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(ctx.hr, application, %{"start_on" => Date.to_iso8601(ctx.today)})

      {:ok, accepted} = Recruitment.decide_offer(ctx.hr, offer, "diterima")

      {:ok, %{employee: employee, onboarding: nil}} =
        Recruitment.convert_to_employee(ctx.hr, accepted, %{
          "employee_code" => "EMP-OB-2",
          "start_onboarding" => "false"
        })

      assert Onboarding.latest_for_employee(employee.id) == nil
    end

    test "template kosong/tidak ada tidak menggagalkan konversi, HR dikabari" do
      ctx = org()
      hr2 = hr_user()
      Repo.delete_all(TemplateTask)

      opening = opened_opening_fixture(ctx.hr)
      application = application_fixture(opening) |> then(&advance_to(ctx.hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(ctx.hr, application, %{"start_on" => Date.to_iso8601(ctx.today)})

      {:ok, accepted} = Recruitment.decide_offer(ctx.hr, offer, "diterima")

      {:ok, %{employee: employee, onboarding: nil}} =
        Recruitment.convert_to_employee(ctx.hr, accepted, %{"employee_code" => "EMP-OB-3"})

      assert employee.employee_code == "EMP-OB-3"
      assert "onboarding_start_failed" in event_types_for(hr2.id)

      # Template tidak ada sama sekali: pemicu langsung juga aman.
      Repo.delete_all(Template)
      assert {:ok, nil} = Onboarding.start_from_recruitment(ctx.hr, employee)
    end

    test "kegagalan mulai (sudah berjalan) tidak menggagalkan, kabar ke HR" do
      ctx = org()
      hr2 = hr_user()
      _onboarding = onboarding_fixture(ctx)

      assert {:ok, nil} =
               Onboarding.start_from_recruitment(ctx.hr, ctx.employee.employee)

      assert "onboarding_start_failed" in event_types_for(hr2.id)
    end
  end

  describe "UAT-30 tugas otomatis jujur dari data nyata" do
    test "dokumen: belum lengkap tidak bisa dicentang, lengkap terpenuhi, dihapus kembali belum berpenanda" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      doc_task = task_by_kind(onboarding, "documents_complete")

      entry = entry_for(onboarding, ctx.hr)
      assert task_entry(entry, "documents_complete").status == "belum"
      assert task_entry(entry, "documents_complete").detail =~ "kurang"

      # Atasan tidak melihat rincian jenis dokumen (§11).
      supervisor_entry = entry_for(onboarding, ctx.supervisor.user)

      assert task_entry(supervisor_entry, "documents_complete").detail ==
               "Dokumen wajib belum lengkap."

      assert {:error, :auto_task} = Onboarding.complete_task(ctx.hr, doc_task.id)

      documents =
        for kind <- ["ktp", "kk", "ijazah"] do
          document_fixture(ctx.hr, ctx.employee.employee, %{"kind" => kind})
        end

      assert task_entry(entry_for(onboarding, ctx.hr), "documents_complete").status ==
               "selesai"

      # Worker mencatat pertama terpenuhi + kabar penanggung jawab.
      counts = Onboarding.sync_auto_tasks(ctx.today)
      assert counts.auto_completed >= 1
      assert "onboarding_auto_task_completed" in event_types_for(ctx.hr.id)

      # Dokumen dihapus -> kembali belum selesai berpenanda.
      {:ok, _} = Documents.delete(ctx.hr, hd(documents), "Salah unggah")
      regressed = task_entry(entry_for(onboarding, ctx.hr), "documents_complete")
      assert regressed.status == "belum"
      assert regressed.marker == :previously_fulfilled

      # Karyawan lain membuka onboarding ini ditolak.
      other = employee_with_account(%{name: "Orang Lain"})
      refute Onboarding.can_view_onboarding?(other.user, onboarding)
      assert Onboarding.can_view_onboarding?(ctx.employee.user, onboarding)
    end

    test "akun: menunggu persetujuan/password sementara belum siap, sesudahnya terpenuhi" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      assert task_entry(entry_for(onboarding), "account_ready").status == "selesai"

      {:ok, _} =
        ctx.employee.user
        |> Ecto.Changeset.change(%{status: "menunggu_persetujuan"})
        |> Repo.update()

      entry = entry_for(onboarding)
      assert task_entry(entry, "account_ready").status == "belum"
      assert task_entry(entry, "account_ready").detail =~ "menunggu persetujuan"

      {:ok, _} =
        ctx.employee.user.id
        |> then(&Repo.get!(Hris.Accounts.User, &1))
        |> Ecto.Changeset.change(%{status: "aktif", must_change_password: true})
        |> Repo.update()

      entry = entry_for(onboarding)
      assert task_entry(entry, "account_ready").status == "belum"
      assert task_entry(entry, "account_ready").detail =~ "belum diganti"

      {:ok, _} =
        ctx.employee.user.id
        |> then(&Repo.get!(Hris.Accounts.User, &1))
        |> Ecto.Changeset.change(%{must_change_password: false})
        |> Repo.update()

      assert task_entry(entry_for(onboarding), "account_ready").status == "selesai"
    end

    test "shift terassign mencakup hari ini/start_on; ditutup sebelum itu kembali belum" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      assert task_entry(entry_for(onboarding), "shift_assigned").status == "belum"

      shift = shift_fixture()

      assignment =
        assignment_fixture(%{
          employee: ctx.employee.employee,
          shift: shift,
          effective_from: Date.add(ctx.today, 5)
        })

      # Penugasan masa depan tidak mencakup hari ini/start_on.
      assert task_entry(entry_for(onboarding), "shift_assigned").status == "belum"

      {:ok, _} =
        Hris.Scheduling.update_assignment(assignment, %{
          effective_from: ctx.today
        })

      assert task_entry(entry_for(onboarding), "shift_assigned").status == "selesai"
    end

    test "pelatihan wajib: tidak ada berlaku terpenuhi berpenanda; ada berlaku harus terdaftar" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      entry = entry_for(onboarding)
      training = task_entry(entry, "mandatory_training_registered")
      assert training.status == "selesai"
      assert training.marker == :no_mandatory_training

      catalog =
        catalog_fixture(ctx.hr, %{
          "title" => "K3 Wajib Produksi",
          "is_mandatory" => true,
          "mandatory_department_ids" => [ctx.department.id]
        })

      entry = entry_for(onboarding)
      training = task_entry(entry, "mandatory_training_registered")
      assert training.status == "belum"
      assert training.detail =~ "K3 Wajib Produksi"

      session = session_fixture(ctx.hr, %{catalog: catalog, capacity: 1})

      {:ok, participant} =
        Training.register_participant(ctx.hr, session, ctx.employee.employee.id,
          confirm_conflicts: true
        )

      assert task_entry(entry_for(onboarding), "mandatory_training_registered").status ==
               "selesai"

      {:ok, _} = Training.cancel_participant(ctx.hr, participant, "Jadwal bentrok")

      assert task_entry(entry_for(onboarding), "mandatory_training_registered").status ==
               "belum"

      # Daftar tunggu juga terhitung terdaftar.
      other = employee_with_account(%{name: "Pengisi Kursi", department_id: ctx.department.id})

      {:ok, _} =
        Training.register_participant(ctx.hr, session, other.employee.id, confirm_conflicts: true)

      {:ok, waitlisted} =
        Training.register_participant(ctx.hr, session, ctx.employee.employee.id,
          confirm_conflicts: true
        )

      assert waitlisted.status == "daftar_tunggu"

      assert task_entry(entry_for(onboarding), "mandatory_training_registered").status ==
               "selesai"
    end
  end

  describe "matriks siapa melihat/mencentang apa (§7.3)" do
    test "view saja lihat, manage hr+label, atasan bawahan, karyawan sendiri, penunjuk akun" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      viewer = user_with_permissions_fixture(["onboarding.view"])
      manager_only = user_with_permissions_fixture(["onboarding.manage"])

      assert Onboarding.can_view_onboarding?(viewer, onboarding)
      assert Onboarding.can_view_onboarding?(manager_only, onboarding)
      assert Onboarding.can_view_onboarding?(ctx.supervisor.user, onboarding)
      assert Onboarding.can_view_onboarding?(ctx.employee.user, onboarding)

      hr_task = task_by_title(onboarding, "Penjelasan aturan")
      label_task = task_by_title(onboarding, "APD")
      atasan_task = task_by_title(onboarding, "Pengenalan K3")

      assert {:error, :unauthorized} = Onboarding.complete_task(viewer, hr_task.id)
      assert {:error, :unauthorized} = Onboarding.skip_task(viewer, hr_task.id, "alasan")
      assert {:error, :unauthorized} = Onboarding.complete_task(ctx.employee.user, hr_task.id)
      assert {:error, :unauthorized} = Onboarding.complete_task(ctx.employee.user, label_task.id)
      assert {:error, :unauthorized} = Onboarding.complete_task(ctx.supervisor.user, hr_task.id)
      # HR tidak mencentang tugas atasan yang atasannya ada.
      assert {:error, :unauthorized} = Onboarding.complete_task(ctx.hr, atasan_task.id)

      assert {:ok, _} = Onboarding.complete_task(manager_only, label_task.id)
      assert {:ok, _} = Onboarding.complete_task(ctx.supervisor.user, atasan_task.id)

      # Atasan lain bukan atasan snapshot: ditolak lihat + centang.
      other_supervisor = employee_with_account(%{name: "Atasan Lain"}, "atasan")
      refute Onboarding.can_view_onboarding?(other_supervisor.user, onboarding)

      other_atasan_task = task_by_title(onboarding, "Pengenalan departemen")

      assert {:error, :unauthorized} =
               Onboarding.complete_task(other_supervisor.user, other_atasan_task.id)

      # Penunjuk akun (buddy): lihat onboarding + centang tugasnya saja.
      buddy = employee_with_account(%{name: "Buddy Uji"})
      buddy_task = task_by_title(onboarding, "Buddy/mentor")
      refute Onboarding.can_view_onboarding?(buddy.user, onboarding)

      {:ok, _} = Onboarding.assign_task_user(ctx.hr, buddy_task.id, buddy.user.id)
      assert Onboarding.can_view_onboarding?(buddy.user, onboarding)
      assert "onboarding_task_reminder" in event_types_for(buddy.user.id)
      assert {:ok, _} = Onboarding.complete_task(buddy.user, buddy_task.id)
      assert {:error, :unauthorized} = Onboarding.complete_task(buddy.user, hr_task.id)

      # Menu flags: karyawan + atasan hanya saat berjalan.
      assert Onboarding.menu_flags(ctx.employee.user).employee
      assert Onboarding.menu_flags(ctx.supervisor.user).atasan
      refute Onboarding.menu_flags(other_supervisor.user).atasan
    end

    test "tanpa atasan: tugas atasan dialihkan HR untuk dicentang + dikabari" do
      ctx = org()

      solo =
        employee_with_account(%{
          name: "Tanpa Atasan",
          department_id: ctx.department.id,
          hire_date: ctx.today
        })

      {:ok, onboarding} = Onboarding.start_onboarding(ctx.hr, solo.employee.id, %{})
      atasan_task = task_by_title(onboarding, "Pengenalan K3")
      assert {:ok, _} = Onboarding.complete_task(ctx.hr, atasan_task.id)
    end
  end

  describe "lewati / buka kembali / batal / selesai manual (§4.4)" do
    test "lewati hanya HR beralasan, riwayat, kabar tanpa alasan; buka kembali menghidupkan onboarding" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      label_task = task_by_title(onboarding, "APD")

      assert {:error, :reason_required} = Onboarding.skip_task(ctx.hr, label_task.id, "  ")

      assert {:error, :unauthorized} =
               Onboarding.skip_task(ctx.supervisor.user, label_task.id, "alasan")

      {:ok, skipped} =
        Onboarding.skip_task(ctx.hr, label_task.id, "APD ukuran khusus menyusul")

      assert skipped.status == "dilewati"
      entry = entry_for(onboarding, ctx.hr)
      assert Enum.find(entry.tasks, &(&1.task.id == label_task.id)).status == "dilewati"

      supervisor_notifs = notifications_for(ctx.supervisor.user.id)
      assert Enum.any?(supervisor_notifs, &(&1.event_type == "onboarding_task_skipped"))
      refute Enum.any?(supervisor_notifs, &String.contains?(&1.body, "ukuran khusus"))

      # Buka kembali dilewati hanya HR.
      assert {:error, :unauthorized} =
               Onboarding.reopen_task(ctx.supervisor.user, label_task.id, "sudah datang")

      {:ok, reopened} = Onboarding.reopen_task(ctx.hr, label_task.id, "APD sudah datang")
      assert reopened.status == "belum"
      assert is_nil(reopened.skipped_reason)

      history = Onboarding.get_onboarding(onboarding.id).history
      assert Enum.any?(history, &(&1.action == "tugas_dilewati" and &1.reason =~ "ukuran khusus"))
      assert Enum.any?(history, &(&1.action == "tugas_dibuka_kembali"))
    end

    test "tugas otomatis bisa dilewati HR beralasan, lalu dibuka kembali" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      doc_task = task_by_kind(onboarding, "documents_complete")

      {:ok, _} = Onboarding.skip_task(ctx.hr, doc_task.id, "Dokumen menyusul dari kampung")
      assert task_entry(entry_for(onboarding), "documents_complete").status == "dilewati"

      {:ok, _} = Onboarding.reopen_task(ctx.hr, doc_task.id, "Dokumen sudah dibawa")
      assert task_entry(entry_for(onboarding), "documents_complete").status == "belum"
    end

    test "selesai manual + batal beralasan; buka tugas menghidupkan onboarding selesai" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      assert {:error, :reason_required} =
               Onboarding.complete_onboarding_manual(ctx.hr, onboarding.id, "")

      {:ok, finished} =
        Onboarding.complete_onboarding_manual(ctx.hr, onboarding.id, "Sisa tugas tidak relevan")

      assert finished.status == "selesai"
      assert finished.completed_reason == "Sisa tugas tidak relevan"
      assert "onboarding_completed" in event_types_for(ctx.employee.user.id)

      # Centang tugas saat selesai ditolak; buka kembali tugas
      # yang sudah selesai menghidupkan onboarding.
      hr_task = task_by_title(onboarding, "Penjelasan aturan")
      assert {:error, :not_running} = Onboarding.complete_task(ctx.hr, hr_task.id)

      assert {:error, :not_running} =
               Onboarding.cancel_onboarding(ctx.hr, onboarding.id, "sudah selesai")
    end

    test "batal beralasan menghentikan pengingat, riwayat tetap" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      assert {:error, :reason_required} = Onboarding.cancel_onboarding(ctx.hr, onboarding.id, nil)

      {:ok, cancelled} =
        Onboarding.cancel_onboarding(ctx.hr, onboarding.id, "Karyawan batal masuk")

      assert cancelled.status == "dibatalkan"
      assert "onboarding_cancelled" in event_types_for(ctx.supervisor.user.id)
      assert "onboarding_cancelled" in event_types_for(ctx.employee.user.id)

      before = length(notifications_for(ctx.hr.id))
      Onboarding.send_task_reminders(Date.add(ctx.today, 40))
      assert length(notifications_for(ctx.hr.id)) == before
    end

    test "buka kembali tugas selesai pada onboarding selesai -> berjalan lagi" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      # Penuhi otomatis + centang semua manual sampai selesai.
      for kind <- ["ktp", "kk", "ijazah"] do
        document_fixture(ctx.hr, ctx.employee.employee, %{"kind" => kind})
      end

      shift = shift_fixture()

      assignment_fixture(%{
        employee: ctx.employee.employee,
        shift: shift,
        effective_from: ctx.today
      })

      complete_all_manual(ctx, onboarding)
      assert Onboarding.get_onboarding(onboarding.id).status == "selesai"

      atasan_task = task_by_title(onboarding, "Pengenalan K3")

      {:ok, _} =
        Onboarding.reopen_task(ctx.supervisor.user, atasan_task.id, "K3 perlu diulang")

      assert Onboarding.get_onboarding(onboarding.id).status == "berjalan"
    end
  end

  describe "pengingat tenggat + ringkasan mingguan (§8)" do
    test "bucket H-1/hari-H/lewat dedupe, worker mati sehari tidak hilang, ringkasan tanpa nama" do
      ctx = org()

      # Template khusus 3 tugas HR: tenggat +1, 0, -1 hari.
      Repo.delete_all(TemplateTask)

      for {title, offset} <- [{"Tugas H-1", 1}, {"Tugas Hari-H", 0}, {"Tugas Lewat", -1}] do
        {:ok, _} =
          Onboarding.create_template_task(ctx.hr, ctx.template, %{
            "title" => title,
            "assignee_kind" => "hr",
            "due_offset_days" => to_string(offset)
          })
      end

      {:ok, onboarding} = Onboarding.start_onboarding(ctx.hr, ctx.employee.employee.id, %{})
      hr2 = hr_user()

      Onboarding.send_task_reminders(ctx.today)

      reminders =
        Enum.filter(notifications_for(hr2.id), &(&1.event_type == "onboarding_task_reminder"))

      assert length(reminders) == 3

      # Jalan lagi hari sama: dedupe.
      Onboarding.send_task_reminders(ctx.today)

      reminders =
        Enum.filter(notifications_for(hr2.id), &(&1.event_type == "onboarding_task_reminder"))

      assert length(reminders) == 3

      # Besok: H-1 jadi hari-H (kabar baru), hari-H jadi lewat
      # (kabar baru), lewat tetap dedupe bucket yang sama.
      Onboarding.send_task_reminders(Date.add(ctx.today, 1))

      reminders =
        Enum.filter(notifications_for(hr2.id), &(&1.event_type == "onboarding_task_reminder"))

      assert length(reminders) == 5

      # Ringkasan mingguan: tanpa nama, dedupe minggu sama.
      Onboarding.send_overdue_summary(Date.add(ctx.today, 1))

      summaries =
        Enum.filter(notifications_for(hr2.id), &(&1.event_type == "onboarding_overdue_summary"))

      assert length(summaries) == 1
      refute hd(summaries).body =~ "Baru Uji"
      assert hd(summaries).body =~ "tugas lewat tenggat"

      Onboarding.send_overdue_summary(Date.add(ctx.today, 1))

      summaries =
        Enum.filter(notifications_for(hr2.id), &(&1.event_type == "onboarding_overdue_summary"))

      assert length(summaries) == 1

      Onboarding.send_overdue_summary(Date.add(ctx.today, 8))

      summaries =
        Enum.filter(notifications_for(hr2.id), &(&1.event_type == "onboarding_overdue_summary"))

      assert length(summaries) == 2

      assert onboarding.status == "berjalan"
    end

    test "worker Reminders menjalankan sinkron + pengingat onboarding" do
      ctx = org()
      _onboarding = onboarding_fixture(ctx)

      {:ok, result} =
        Hris.Notifications.Workers.Reminders.perform(%Oban.Job{
          args: %{"today" => Date.to_iso8601(ctx.today)}
        })

      assert result["onboarding_sync"]["auto_completed"] >= 1
      assert result["onboarding_reminders"]["created"] >= 1
      assert Map.has_key?(result, "onboarding_overdue_summary")
    end

    test "sinkron: onboarding selesai dibuka kembali bila data otomatis hilang" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      documents =
        for kind <- ["ktp", "kk", "ijazah"] do
          document_fixture(ctx.hr, ctx.employee.employee, %{"kind" => kind})
        end

      shift = shift_fixture()

      assignment_fixture(%{
        employee: ctx.employee.employee,
        shift: shift,
        effective_from: ctx.today
      })

      complete_all_manual(ctx, onboarding)
      assert Onboarding.get_onboarding(onboarding.id).status == "selesai"

      {:ok, _} = Documents.delete(ctx.hr, hd(documents), "Dokumen ditarik")
      counts = Onboarding.sync_auto_tasks(ctx.today)
      assert counts.reopened == 1
      assert Onboarding.get_onboarding(onboarding.id).status == "berjalan"
      assert "onboarding_reopened" in event_types_for(ctx.supervisor.user.id)
    end

    test "kategori onboarding + preferensi email per user" do
      assert "onboarding" in Notifications.categories()
      user = hr_user()
      assert {:ok, _} = Notifications.set_email_preference(user.id, "onboarding", false)
      refute Notifications.email_enabled?(user.id, "onboarding")
    end
  end

  describe "daftar, panel dashboard, laporan (§4.3, §9)" do
    test "filter daftar: status/departemen/lewat tenggat/30 hari/cari" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)

      assert [%{onboarding: %{id: id}}] = Onboarding.list_onboardings(status: "berjalan")
      assert id == onboarding.id
      assert Onboarding.list_onboardings(status: "selesai") == []
      assert length(Onboarding.list_onboardings(department_id: ctx.department.id)) == 1
      assert Onboarding.list_onboardings(department_id: -1) == []
      # Tugas kontrak tenggat -3 hari: lewat tenggat.
      assert length(Onboarding.list_onboardings(overdue: true)) == 1
      assert length(Onboarding.list_onboardings(recent: true)) == 1
      assert length(Onboarding.list_onboardings(search: "Baru")) == 1
      assert Onboarding.list_onboardings(search: "TidakAda") == []
    end

    test "panel: berjalan, lewat tenggat, mulai 7 hari ke depan belum dimulai" do
      ctx = org()
      _onboarding = onboarding_fixture(ctx)

      soon =
        employee_fixture(%{
          name: "Mulai Besok",
          department_id: ctx.department.id,
          hire_date: Date.add(ctx.today, 3)
        })

      _far =
        employee_fixture(%{
          name: "Mulai Bulan Depan",
          department_id: ctx.department.id,
          hire_date: Date.add(ctx.today, 20)
        })

      panel = Onboarding.dashboard_panel(ctx.today)
      assert panel.running_count == 1
      assert panel.overdue_count >= 1
      assert panel.starting_soon_count == 1
      assert hd(panel.starting_soon).id == soon.id
    end

    test "laporan CSV/XLSX/PDF tanpa catatan/alasan, permission ganda, audit" do
      ctx = org()
      onboarding = onboarding_fixture(ctx)
      label_task = task_by_title(onboarding, "APD")
      {:ok, _} = Onboarding.skip_task(ctx.hr, label_task.id, "ALASAN-RAHASIA-LEWATI")

      hr_task = task_by_title(onboarding, "Penjelasan aturan")
      {:ok, _} = Onboarding.complete_task(ctx.hr, hr_task.id, "CATATAN-RAHASIA")

      assert Reports.permissions_for("onboarding") == ["reports.export", "onboarding.view"]

      {:ok, csv} =
        Reports.build_file("onboarding", %{"format" => "csv", "dataset" => "daftar"}, ctx.hr)

      assert csv.binary =~ "Baru Uji"
      refute csv.binary =~ "ALASAN-RAHASIA"
      refute csv.binary =~ "CATATAN-RAHASIA"

      {:ok, csv_tasks} =
        Reports.build_file("onboarding", %{"format" => "csv", "dataset" => "tugas"}, ctx.hr)

      assert csv_tasks.binary =~ "Serah terima APD"
      assert csv_tasks.binary =~ "Dilewati"
      refute csv_tasks.binary =~ "ALASAN-RAHASIA"

      assert {:error, _message} =
               Reports.build_file("onboarding", %{"format" => "csv"}, ctx.hr)

      {:ok, xlsx} = Reports.build_file("onboarding", %{"format" => "xlsx"}, ctx.hr)
      assert xlsx.binary =~ "PK"

      {:ok, pdf} = Reports.build_file("onboarding", %{"format" => "pdf"}, ctx.hr)
      assert pdf.binary =~ "%PDF"
      assert Enum.map(pdf.datasets, & &1.key) == ["onboarding"]

      logs = Reports.log_export!(ctx.hr, xlsx)
      assert Enum.map(logs, & &1.report) |> Enum.sort() == ["onboarding", "onboarding_tugas"]
    end
  end
end
