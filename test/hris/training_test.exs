defmodule Hris.TrainingTest do
  @moduledoc """
  Sprint 16 FR-14 pelatihan: katalog/sesi/peserta/daftar tunggu
  terkunci baris, peringatan bentrok, kehadiran/nilai/penyelesaian,
  sertifikat masuk dokumen FR-11, pelatihan wajib + kepatuhan
  OI-31, notifikasi kategori pelatihan UAT-28, laporan permission
  ganda, migrasi permission 29 -> 31. UAT-27 ujung ke ujung
  dipetakan di sini + LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.DocumentsFixtures,
    only: [pdf_file: 0, pdf_file: 1, user_with_permissions_fixture: 1]

  import Hris.EmployeesFixtures
  import Hris.SchedulingFixtures
  import Hris.TrainingFixtures

  alias Hris.{
    Attendance,
    Authorization,
    Documents,
    Employees,
    Notifications,
    Reports,
    Repo,
    Roles,
    Setting,
    Training
  }

  alias Hris.Documents.{AccessLog, EmployeeDocument}
  alias Hris.Notifications.{Delivery, Notification}
  alias Hris.Training.{Catalog, Participant, Session}

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  defp org do
    hr = hr_user()
    department = department_fixture()
    position = position_fixture(%{department_id: department.id})

    supervisor =
      employee_with_account(
        %{name: "Atasan Uji", department_id: department.id, position_id: position.id},
        "atasan"
      )

    tetap =
      employee_with_account(%{
        name: "Tetap Uji",
        status: "tetap",
        supervisor_id: supervisor.employee.id,
        department_id: department.id,
        position_id: position.id
      })

    kontrak =
      employee_with_account(%{
        name: "Kontrak Uji",
        status: "kontrak",
        contract_until: Date.add(Attendance.jakarta_today(), 300),
        supervisor_id: supervisor.employee.id,
        department_id: department.id
      })

    harian =
      employee_with_account(%{
        name: "Harian Uji",
        status: "harian",
        supervisor_id: supervisor.employee.id,
        department_id: department.id
      })

    tanpa_akun =
      employee_with_account(%{
        name: "Tanpa Akun",
        status: "harian",
        supervisor_id: supervisor.employee.id,
        department_id: department.id,
        account: false
      })

    nonaktif =
      employee_with_account(%{
        name: "Nonaktif Uji",
        active: false,
        supervisor_id: supervisor.employee.id,
        department_id: department.id
      })

    %{
      hr: hr,
      department: department,
      position: position,
      supervisor: supervisor,
      tetap: tetap,
      kontrak: kontrak,
      harian: harian,
      tanpa_akun: tanpa_akun,
      nonaktif: nonaktif
    }
  end

  describe "permission baru (Sprint 16)" do
    test "31 permission, HR + System Admin bawaan dapat training.view/manage, lain tidak" do
      assert length(Authorization.permission_keys()) == 41

      for permission <- ["training.view", "training.manage"] do
        assert permission in Authorization.permission_keys()
        assert Authorization.can?(hr_user(), permission)
        assert Authorization.can?(user_with_role_fixture("system_admin"), permission)
        refute Authorization.can?(user_with_role_fixture("atasan"), permission)
        refute Authorization.can?(user_with_role_fixture("karyawan"), permission)
      end
    end

    test "migrasi menyisipkan 2 permission ke role HR lama, custom tidak berubah, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()

      {:ok, custom} =
        Setting.create_role(admin, %{
          "name" => "Lihat Saja Training",
          "slug" => "lihat_saja_training"
        })

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      migration = Hris.Repo.Migrations.CreateTraining

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261221200000_create_training.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_221_200_000,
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

      refute "training.view" in perms.("hr")
      refute "training.manage" in perms.("system_admin")

      run_migration.(:up)

      assert "training.view" in perms.("hr")
      assert "training.manage" in perms.("hr")
      assert "training.view" in perms.("system_admin")
      assert "training.manage" in perms.("system_admin")
      assert perms.("lihat_saja_training") == ["attendance.view"]
      assert perms.("atasan") == ["k3.report"]
      assert perms.("karyawan") == ["k3.report"]

      # Up kedua kali idempoten untuk sisipan permission.
      run_migration.(:down)
      run_migration.(:up)
      assert "training.view" in perms.("hr")
    end
  end

  describe "katalog (§3)" do
    test "validasi: kategori tetap, eksternal wajib lembaga, internal tanpa nama lembaga" do
      hr = hr_user()

      assert {:error, changeset} =
               Training.create_catalog(hr, %{
                 "title" => "K3 Dasar",
                 "category" => "kategori_karangan",
                 "provider_kind" => "internal"
               })

      assert %{category: _} = errors_on(changeset)

      assert {:error, changeset} =
               Training.create_catalog(hr, %{
                 "title" => "K3 Eksternal",
                 "category" => "keselamatan_k3",
                 "provider_kind" => "eksternal"
               })

      assert %{provider_name: _} = errors_on(changeset)

      assert {:ok, catalog} =
               Training.create_catalog(hr, %{
                 "title" => "K3 Internal",
                 "category" => "keselamatan_k3",
                 "provider_kind" => "internal",
                 "provider_name" => "Nama yang harus dibuang",
                 "has_certificate" => true,
                 "certificate_validity_months" => 12
               })

      assert catalog.provider_name == nil
      assert Catalog.provider_label(catalog) == "Internal"

      assert {:error, changeset} =
               Training.create_catalog(hr, %{
                 "title" => "Masa berlaku nol",
                 "category" => "kualitas",
                 "provider_kind" => "internal",
                 "has_certificate" => true,
                 "certificate_validity_months" => 0
               })

      assert %{certificate_validity_months: _} = errors_on(changeset)
    end

    test "tanpa seed katalog, judul duplikat aktif terdeteksi, hapus hanya katalog tanpa sesi" do
      hr = hr_user()
      assert Training.list_catalogs() == []

      catalog = catalog_fixture(hr, %{"title" => "K3 Dasar"})
      assert Training.duplicate_active_title?("k3 dasar")
      refute Training.duplicate_active_title?("K3 Dasar", catalog.id)
      refute Training.duplicate_active_title?("K3 Lanjutan")

      session = session_fixture(hr, %{catalog: catalog})
      assert {:error, :catalog_has_sessions} = Training.delete_catalog(hr, catalog)

      empty = catalog_fixture(hr, %{"title" => "Katalog Kosong"})
      assert {:ok, _} = Training.delete_catalog(hr, empty)
      assert Training.get_catalog(empty.id) == nil
      assert session.catalog_id == catalog.id
    end

    test "mutasi katalog/sesi hanya training.manage; view saja ditolak" do
      viewer = user_with_permissions_fixture(["training.view"])
      manager = user_with_permissions_fixture(["training.manage"])
      hr = hr_user()
      catalog = catalog_fixture(hr)

      assert {:error, :unauthorized} =
               Training.create_catalog(viewer, %{
                 "title" => "Tidak Boleh",
                 "category" => "lainnya",
                 "provider_kind" => "internal"
               })

      assert {:error, :unauthorized} = Training.update_catalog(viewer, catalog, %{"title" => "X"})
      assert {:error, :unauthorized} = Training.delete_catalog(viewer, catalog)

      tomorrow = Date.add(Attendance.jakarta_today(), 1)

      assert {:error, :unauthorized} =
               Training.create_session(viewer, %{
                 "catalog_id" => catalog.id,
                 "starts_at" => jakarta_datetime(tomorrow, ~T[09:00:00]),
                 "ends_at" => jakarta_datetime(tomorrow, ~T[15:00:00]),
                 "location" => "Ruang",
                 "capacity" => 5
               })

      # manage mengimplikasikan baca modulnya.
      assert Training.can_view?(manager)

      assert {:ok, _} =
               Training.create_catalog(manager, %{
                 "title" => "Dari Manager",
                 "category" => "lainnya",
                 "provider_kind" => "internal"
               })
    end
  end

  describe "sesi (§4)" do
    test "validasi jadwal/kapasitas/biaya, katalog nonaktif ditolak, pemateri ganda boleh" do
      hr = hr_user()
      catalog = catalog_fixture(hr)
      tomorrow = Date.add(Attendance.jakarta_today(), 1)
      trainer = employee_fixture()

      base = %{
        "catalog_id" => catalog.id,
        "starts_at" => jakarta_datetime(tomorrow, ~T[09:00:00]),
        "ends_at" => jakarta_datetime(tomorrow, ~T[15:00:00]),
        "location" => "Ruang pelatihan",
        "capacity" => 10
      }

      assert {:error, changeset} =
               Training.create_session(hr, %{base | "ends_at" => base["starts_at"]})

      assert %{ends_at: _} = errors_on(changeset)
      assert {:error, changeset} = Training.create_session(hr, %{base | "capacity" => 0})
      assert %{capacity: _} = errors_on(changeset)

      assert {:error, changeset} =
               Training.create_session(hr, Map.put(base, "total_cost", -1))

      assert %{total_cost: _} = errors_on(changeset)

      assert {:ok, session} =
               Training.create_session(
                 hr,
                 Map.merge(base, %{
                   "trainer_employee_id" => trainer.id,
                   "trainer_name" => "Pemateri Eksternal",
                   "cost_per_participant" => 150_000,
                   "total_cost" => 1_500_000
                 })
               )

      assert session.status == "terjadwal"
      assert session.trainer_employee_id == trainer.id
      assert session.trainer_name == "Pemateri Eksternal"

      {:ok, inactive} = Training.update_catalog(hr, catalog, %{"active" => false})
      assert {:error, :catalog_inactive} = Training.create_session(hr, base)
      assert inactive.active == false
      # Sesi lama katalog nonaktif tetap terbaca.
      assert Training.get_session(session.id).catalog_id == catalog.id
    end

    test "transisi status, lewat jadwal belum ditutup, sesi selesai tidak bisa diubah" do
      hr = hr_user()
      yesterday = Date.add(Attendance.jakarta_today(), -1)

      session =
        session_fixture(hr, %{
          starts_at: jakarta_datetime(yesterday, ~T[09:00:00]),
          ends_at: jakarta_datetime(yesterday, ~T[15:00:00])
        })

      assert Session.overdue?(session, Attendance.utc_now())
      assert Session.display_status(session, Attendance.utc_now()) == "terjadwal"

      assert {:ok, running} = Training.start_session(hr, session)
      assert running.status == "berjalan"
      assert {:error, :invalid_transition} = Training.start_session(hr, running)

      assert {:ok, done} = Training.complete_session(hr, running)
      assert done.status == "selesai"
      assert {:error, :session_closed} = Training.update_session(hr, done, %{"capacity" => 5})
      assert {:error, :invalid_transition} = Training.cancel_session(hr, done, "terlambat")
    end

    test "kapasitas turun di bawah terdaftar ditolak; naik mempromosikan daftar tunggu" do
      %{hr: hr, tetap: tetap, kontrak: kontrak} = org()
      session = session_fixture(hr, %{capacity: 1})

      assert {:ok, %{status: "terdaftar"}} =
               Training.register_participant(hr, session, tetap.employee.id)

      assert {:ok, %{status: "daftar_tunggu"}} =
               Training.register_participant(hr, session, kontrak.employee.id)

      assert {:error, :capacity_below_registered} =
               Training.update_session(hr, session, %{"capacity" => 0})

      # Kapasitas 1 = jumlah terdaftar, sah; turun ke bawah terdaftar
      # diuji lewat sesi kapasitas 2 berisi 2 peserta.
      session2 = session_fixture(hr, %{capacity: 2})
      participant_fixture(hr, session2, tetap.employee)
      participant_fixture(hr, session2, kontrak.employee)

      assert {:error, :capacity_below_registered} =
               Training.update_session(hr, session2, %{"capacity" => 1})

      assert {:ok, updated} = Training.update_session(hr, session, %{"capacity" => 2})
      assert updated.capacity == 2

      promoted =
        Repo.get_by!(Participant, session_id: session.id, employee_id: kontrak.employee.id)

      assert promoted.status == "terdaftar"
      assert "training_promoted" in event_types_for(kontrak.user.id)
    end

    test "sesi dibatalkan wajib alasan, peserta menjadi dibatalkan_sesi dan berkabar" do
      %{hr: hr, tetap: tetap, kontrak: kontrak, supervisor: supervisor} = org()
      session = session_fixture(hr, %{capacity: 1})
      participant_fixture(hr, session, tetap.employee)
      participant_fixture(hr, session, kontrak.employee)

      assert {:error, :reason_required} = Training.cancel_session(hr, session, "  ")

      assert {:ok, cancelled} =
               Training.cancel_session(hr, session, "Pemateri berhalangan hadir")

      assert cancelled.status == "dibatalkan"
      assert cancelled.cancelled_reason == "Pemateri berhalangan hadir"
      assert cancelled.cancelled_by_id == hr.id
      assert cancelled.cancelled_at

      participants = Training.list_participants(session.id)
      assert Enum.all?(participants, &(&1.status == "dibatalkan_sesi"))
      assert Enum.all?(participants, &(&1.cancelled_reason == "Pemateri berhalangan hadir"))

      assert "training_session_cancelled" in event_types_for(tetap.user.id)
      assert "training_session_cancelled" in event_types_for(kontrak.user.id)
      # Atasan peserta terdaftar ikut dikabari, alasan tidak masuk kabar.
      supervisor_notifications = notifications_for(supervisor.user.id)

      assert Enum.any?(supervisor_notifications, fn n ->
               n.event_type == "training_session_cancelled" and
                 not String.contains?(n.body, "Pemateri berhalangan")
             end)

      assert {:error, :invalid_transition} = Training.cancel_session(hr, cancelled, "lagi")

      assert {:error, :session_closed} =
               Training.register_participant(hr, cancelled, tetap.employee.id)
    end
  end

  describe "peserta & daftar tunggu (§5)" do
    test "daftar tunggal/massal/departemen hasil per karyawan, duplikat/nonaktif/pemateri ditolak" do
      %{
        hr: hr,
        department: department,
        tetap: tetap,
        kontrak: kontrak,
        harian: harian,
        nonaktif: nonaktif
      } =
        org()

      trainer = employee_fixture(%{name: "Pemateri Internal"})
      session = session_fixture(hr, %{capacity: 10, trainer_employee_id: trainer.id})

      assert {:error, :trainer_cannot_be_participant} =
               Training.register_participant(hr, session, trainer.id)

      assert {:error, :employee_inactive} =
               Training.register_participant(hr, session, nonaktif.employee.id)

      assert {:ok, participant} = Training.register_participant(hr, session, tetap.employee.id)
      assert participant.status == "terdaftar"
      assert participant.registered_by_id == hr.id

      assert {:error, :already_registered} =
               Training.register_participant(hr, session, tetap.employee.id)

      results =
        Training.register_participants(hr, session, [
          kontrak.employee.id,
          nonaktif.employee.id,
          tetap.employee.id
        ])

      assert [
               %{result: {:ok, %{status: "terdaftar"}}},
               %{result: {:error, :employee_inactive}},
               %{result: {:error, :already_registered}}
             ] = results

      # Massal per departemen: sisa karyawan aktif departemen itu
      # (hari berbeda supaya tidak bentrok sesi pertama).
      session2 =
        session_fixture(hr, %{
          capacity: 10,
          starts_at: jakarta_datetime(Date.add(Attendance.jakarta_today(), 2), ~T[09:00:00]),
          ends_at: jakarta_datetime(Date.add(Attendance.jakarta_today(), 2), ~T[15:00:00])
        })

      assert {:ok, dept_results} = Training.register_department(hr, session2, department.id)
      registered_names = Enum.map(dept_results, & &1.employee_name)
      assert "Tetap Uji" in registered_names
      assert "Harian Uji" in registered_names
      refute "Nonaktif Uji" in registered_names
      assert Enum.all?(dept_results, &match?({:ok, _}, &1.result))
      assert harian.employee.department_id == department.id
    end

    test "kapasitas penuh daftar tunggu berurutan, batal beralasan mempromosikan, daftar ulang boleh" do
      %{hr: hr, tetap: tetap, kontrak: kontrak, harian: harian} = org()
      session = session_fixture(hr, %{capacity: 1})

      {:ok, first} = Training.register_participant(hr, session, tetap.employee.id)
      {:ok, second} = Training.register_participant(hr, session, kontrak.employee.id)
      {:ok, third} = Training.register_participant(hr, session, harian.employee.id)

      assert first.status == "terdaftar"
      assert second.status == "daftar_tunggu"
      assert third.status == "daftar_tunggu"
      assert Training.waitlist_rank(second) == 1
      assert Training.waitlist_rank(third) == 2
      assert "training_waitlisted" in event_types_for(kontrak.user.id)

      assert {:error, :reason_required} = Training.cancel_participant(hr, first, "")

      assert {:ok, cancelled} = Training.cancel_participant(hr, first, "Bentrok produksi")
      assert cancelled.status == "batal"
      assert cancelled.cancelled_reason == "Bentrok produksi"

      assert Repo.get!(Participant, second.id).status == "terdaftar"
      assert Training.waitlist_rank(Repo.get!(Participant, third.id)) == 1
      assert "training_promoted" in event_types_for(kontrak.user.id)
      assert "training_registration_cancelled" in event_types_for(tetap.user.id)

      # Yang sudah batal boleh didaftarkan lagi (baris baru, masuk tunggu).
      assert {:ok, again} = Training.register_participant(hr, session, tetap.employee.id)
      assert again.status == "daftar_tunggu"
      assert again.id != first.id
      assert Repo.get!(Participant, first.id).status == "batal"
    end

    test "peserta nonaktif di daftar tunggu dilewati promosi dan tetap di antrean" do
      %{hr: hr, tetap: tetap, kontrak: kontrak, harian: harian} = org()
      session = session_fixture(hr, %{capacity: 1})

      {:ok, first} = Training.register_participant(hr, session, tetap.employee.id)
      {:ok, second} = Training.register_participant(hr, session, kontrak.employee.id)
      {:ok, third} = Training.register_participant(hr, session, harian.employee.id)

      {:ok, _} = Employees.update_employee(kontrak.employee, %{active: false})
      {:ok, _} = Training.cancel_participant(hr, first, "Berhalangan")

      assert Repo.get!(Participant, second.id).status == "daftar_tunggu"
      assert Repo.get!(Participant, third.id).status == "terdaftar"
    end

    test "konkurensi kursi terakhir: tepat satu terdaftar, satu daftar tunggu" do
      # Transaksi nyata di luar sandbox: dua proses berebut kursi
      # terakhir, kunci baris sesi yang menentukan.
      Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
        existing_role_ids = Repo.all(from r in Hris.Accounts.Role, select: r.id)
        hr = hr_user()

        catalog =
          catalog_fixture(hr, %{"title" => "Konkurensi #{System.unique_integer([:positive])}"})

        session = session_fixture(hr, %{catalog: catalog, capacity: 1})
        employee_a = employee_fixture(%{name: "Pemburu Kursi A"})
        employee_b = employee_fixture(%{name: "Pemburu Kursi B"})
        parent = self()

        try do
          for employee <- [employee_a, employee_b] do
            spawn(fn ->
              # Koneksi sendiri di luar sandbox bersama, supaya kunci
              # baris sesi benar-benar diperebutkan dua transaksi.
              result =
                Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
                  Training.register_participant(hr, session, employee.id)
                end)

              send(parent, {:registered, employee.id, result})
            end)
          end

          results =
            for _ <- 1..2 do
              receive do
                {:registered, employee_id, result} -> {employee_id, result}
              after
                10_000 -> raise "pendaftaran bersamaan tidak selesai"
              end
            end

          statuses =
            results
            |> Enum.map(fn {_id, {:ok, participant}} -> participant.status end)
            |> Enum.sort()

          assert statuses == ["daftar_tunggu", "terdaftar"]

          assert Training.participant_counts(session.id).seat == 1
          assert Training.participant_counts(session.id).waitlist == 1
        after
          Repo.delete_all(from p in Participant, where: p.session_id == ^session.id)
          Repo.delete_all(from s in Session, where: s.id == ^session.id)
          Repo.delete_all(from c in Catalog, where: c.id == ^catalog.id)

          Repo.delete_all(
            from e in Employees.Employee, where: e.id in [^employee_a.id, ^employee_b.id]
          )

          Repo.delete_all(from u in Hris.Accounts.User, where: u.id == ^hr.id)

          # Role bawaan yang ter-seed di luar sandbox ikut dibersihkan
          # supaya database test kembali kosong.
          new_role_ids =
            Repo.all(
              from r in Hris.Accounts.Role,
                where: r.id not in ^existing_role_ids,
                select: r.id
            )

          Repo.delete_all(
            from rp in Hris.Accounts.RolePermission, where: rp.role_id in ^new_role_ids
          )

          Repo.delete_all(from r in Hris.Accounts.Role, where: r.id in ^new_role_ids)
        end
      end)
    end
  end

  describe "peringatan bentrok (§5.4)" do
    test "shift pagi bentrok diperingatkan, konfirmasi tercatat, shift tidak berubah" do
      %{hr: hr, tetap: tetap} = org()
      today = Attendance.jakarta_today()

      shift =
        shift_fixture(%{name: "Pagi Uji", start_time: ~T[07:00:00], end_time: ~T[15:00:00]})

      assignment =
        assignment_fixture(%{
          employee: tetap.employee,
          shift: shift,
          effective_from: Date.add(today, -30)
        })

      session = session_fixture(hr, %{capacity: 5})

      assert {:error, {:conflicts, conflicts}} =
               Training.register_participant(hr, session, tetap.employee.id)

      assert Enum.any?(conflicts, &(&1.kind == :shift))
      assert Training.list_participants(session.id) == []

      assert {:ok, participant} =
               Training.register_participant(hr, session, tetap.employee.id,
                 confirm_conflicts: true
               )

      assert participant.conflict_note =~ "Bentrok shift Pagi Uji"

      # Penugasan shift tidak diubah peringatan/konfirmasi.
      assert Hris.Scheduling.get_assignment!(assignment.id).shift_id == shift.id
    end

    test "shift malam lintas tengah malam dari malam sebelumnya terdeteksi" do
      %{hr: hr, tetap: tetap} = org()
      today = Attendance.jakarta_today()
      tomorrow = Date.add(today, 1)

      shift =
        shift_fixture(%{name: "Malam Uji", start_time: ~T[23:00:00], end_time: ~T[07:00:00]})

      assignment_fixture(%{
        employee: tetap.employee,
        shift: shift,
        effective_from: Date.add(today, -30)
      })

      # Sesi besok 01.00-03.00: shift malam yang dimulai malam ini
      # 23.00 masih berjalan.
      session =
        session_fixture(hr, %{
          capacity: 5,
          starts_at: jakarta_datetime(tomorrow, ~T[01:00:00]),
          ends_at: jakarta_datetime(tomorrow, ~T[03:00:00])
        })

      conflicts = Training.conflicts_for(tetap.employee.id, session)
      assert Enum.any?(conflicts, &(&1.kind == :shift and &1.message =~ "Malam Uji"))

      # Sesi besok 09.00 sesudah shift malam selesai: tidak bentrok shift.
      day_session = session_fixture(hr, %{capacity: 5})
      conflicts = Training.conflicts_for(tetap.employee.id, day_session)
      refute Enum.any?(conflicts, &(&1.kind == :shift))
    end

    test "non-shift jam TBD berpenanda, bukan dianggap bebas" do
      %{hr: hr, tetap: tetap} = org()
      today = Attendance.jakarta_today()

      shift =
        shift_fixture(%{
          name: "Non-Shift Uji",
          kind: "non_shift",
          start_time: nil,
          end_time: nil
        })

      assignment_fixture(%{
        employee: tetap.employee,
        shift: shift,
        effective_from: Date.add(today, -30)
      })

      session = session_fixture(hr, %{capacity: 5})
      conflicts = Training.conflicts_for(tetap.employee.id, session)

      assert Enum.any?(conflicts, &(&1.kind == :non_shift_tbd))
      refute Enum.any?(conflicts, &(&1.kind == :shift))
    end

    test "bentrok sesi lain dan cuti disetujui diperingatkan" do
      %{hr: hr, tetap: tetap} = org()
      tomorrow = Date.add(Attendance.jakarta_today(), 1)

      first = session_fixture(hr, %{capacity: 5})
      participant_fixture(hr, first, tetap.employee)

      second =
        session_fixture(hr, %{
          capacity: 5,
          starts_at: jakarta_datetime(tomorrow, ~T[10:00:00]),
          ends_at: jakarta_datetime(tomorrow, ~T[12:00:00])
        })

      conflicts = Training.conflicts_for(tetap.employee.id, second)
      assert Enum.any?(conflicts, &(&1.kind == :session))

      {:ok, _leave} =
        %Hris.Leave.Request{}
        |> Hris.Leave.Request.changeset(%{
          employee_id: tetap.employee.id,
          leave_type: "tahunan",
          start_date: tomorrow,
          end_date: tomorrow,
          days: 1,
          reason: "Keperluan keluarga",
          status: "disetujui"
        })
        |> Repo.insert()

      conflicts = Training.conflicts_for(tetap.employee.id, second)
      assert Enum.any?(conflicts, &(&1.kind == :leave and &1.message =~ "Cuti tahunan"))
    end
  end

  describe "kehadiran, nilai, penyelesaian (§6)" do
    test "selesai mensyaratkan hadir, nilai 0-100 hanya hadir, belum dicatat beda tidak hadir" do
      %{hr: hr, tetap: tetap, kontrak: kontrak} = org()
      session = session_fixture(hr, %{capacity: 5})
      participant = participant_fixture(hr, session, tetap.employee)
      other = participant_fixture(hr, session, kontrak.employee)

      # Sesi belum mulai: kehadiran belum bisa dicatat.
      assert {:error, :session_not_started} =
               Training.record_attendance(hr, participant, "hadir")

      {:ok, _} = Training.start_session(hr, session)

      assert {:error, :completion_requires_attendance} =
               Training.record_completion(hr, participant, "selesai")

      assert {:error, :score_requires_attendance} =
               Training.record_score(hr, participant, 80)

      assert {:ok, participant} =
               Training.record_attendance(hr, participant, "hadir", score: 85)

      assert participant.status == "hadir"
      assert participant.score == 85

      assert {:error, :invalid_score} = Training.record_score(hr, participant, 101)
      assert {:error, :invalid_score} = Training.record_score(hr, participant, -1)
      assert {:ok, participant} = Training.record_score(hr, participant, 90)
      assert participant.score == 90
      assert {:ok, participant} = Training.record_score(hr, participant, nil)
      assert participant.score == nil

      assert {:ok, participant} = Training.record_completion(hr, participant, "selesai")
      assert participant.status == "selesai"

      # Peserta lain belum dicatat: dibedakan dari tidak hadir.
      assert Repo.get!(Participant, other.id).attendance == nil
      counts = Training.participant_counts(session.id)
      assert counts.belum_dicatat == 1
      assert counts.hadir == 1
      assert counts.selesai == 1

      # Tidak hadir: nilai dibuang, penyelesaian ditolak.
      {:ok, other} = Training.record_attendance(hr, other, "tidak_hadir")
      assert other.status == "tidak_hadir"

      assert {:error, :completion_requires_attendance} =
               Training.record_completion(hr, other, "tidak_selesai")
    end

    test "kehadiran massal centang hadir sisanya tidak hadir, hasil per peserta" do
      %{hr: hr, tetap: tetap, kontrak: kontrak, harian: harian} = org()
      session = session_fixture(hr, %{capacity: 5})
      p1 = participant_fixture(hr, session, tetap.employee)
      p2 = participant_fixture(hr, session, kontrak.employee)
      p3 = participant_fixture(hr, session, harian.employee)
      {:ok, _} = Training.start_session(hr, session)

      results = Training.record_attendance_bulk(hr, session, [p1.id, p3.id])
      assert Enum.all?(results, &match?({:ok, _}, &1.result))
      assert Repo.get!(Participant, p1.id).attendance == "hadir"
      assert Repo.get!(Participant, p2.id).attendance == "tidak_hadir"
      assert Repo.get!(Participant, p3.id).attendance == "hadir"
    end

    test "koreksi sesudah sesi selesai wajib beralasan dan masuk riwayat" do
      %{hr: hr, tetap: tetap} = org()
      session = session_fixture(hr, %{capacity: 5})
      participant = participant_fixture(hr, session, tetap.employee)
      {:ok, _} = Training.start_session(hr, session)
      {:ok, participant} = Training.record_attendance(hr, participant, "hadir")
      {:ok, _} = Training.complete_session(hr, session)

      assert {:error, :reason_required} =
               Training.record_attendance(hr, participant, "tidak_hadir")

      assert {:ok, corrected} =
               Training.record_attendance(hr, participant, "tidak_hadir",
                 reason: "Salah centang daftar hadir"
               )

      assert corrected.attendance == "tidak_hadir"

      history = Training.get_participant(participant.id).history
      correction = Enum.find(history, &(&1.action == "kehadiran" and &1.reason))
      assert correction.reason == "Salah centang daftar hadir"
      assert correction.detail =~ "Hadir → Tidak hadir"
      assert correction.actor_id == hr.id
    end

    test "ubah hadir ke tidak hadir pada peserta selesai ditolak sampai penyelesaian dibatalkan" do
      %{hr: hr, tetap: tetap} = org()
      session = session_fixture(hr, %{capacity: 5})
      participant = completed_participant_fixture(hr, session, tetap.employee)

      assert {:error, :completion_exists} =
               Training.record_attendance(hr, participant, "tidak_hadir", reason: "koreksi")

      assert {:ok, participant} =
               Training.record_completion(hr, participant, nil, reason: "Penyelesaian keliru")

      assert participant.completion == nil
      assert participant.status == "hadir"

      assert {:ok, participant} =
               Training.record_attendance(hr, participant, "tidak_hadir", reason: "koreksi")

      assert participant.status == "tidak_hadir"
    end

    test "daftar tunggu tidak bisa dicatat hadir sebelum dipromosikan" do
      %{hr: hr, tetap: tetap, kontrak: kontrak} = org()
      session = session_fixture(hr, %{capacity: 1})
      participant_fixture(hr, session, tetap.employee)
      waiting = participant_fixture(hr, session, kontrak.employee)
      {:ok, _} = Training.start_session(hr, session)

      assert {:error, :participant_not_registered} =
               Training.record_attendance(hr, waiting, "hadir")
    end
  end

  describe "sertifikat masuk dokumen karyawan (§6.3)" do
    test "unggah peserta selesai: dokumen sertifikat, expires_on masa berlaku, tautan, audit, akses atasan" do
      %{hr: hr, tetap: tetap, supervisor: supervisor, kontrak: kontrak} = org()
      tomorrow = Date.add(Attendance.jakarta_today(), 1)

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 Bersertifikat",
          "has_certificate" => true,
          "certificate_validity_months" => 12,
          "provider_kind" => "eksternal",
          "provider_name" => "Lembaga K3 Uji"
        })

      session = session_fixture(hr, %{catalog: catalog, capacity: 5})
      participant = completed_participant_fixture(hr, session, tetap.employee)

      assert Training.certificate_unarchived?(participant, catalog)
      assert Training.unarchived_certificates() |> Enum.map(& &1.id) == [participant.id]

      defaults = Training.certificate_defaults(participant)
      assert defaults.title =~ "Sertifikat K3 Bersertifikat"
      assert defaults.expires_on == Training.add_months(tomorrow, 12)
      assert defaults.note =~ "Lembaga K3 Uji"

      assert {:ok, updated} = Training.upload_certificate(hr, participant, %{}, pdf_file())
      document = Training.current_certificate_document(updated)

      assert document.kind == "sertifikat"
      assert document.employee_id == tetap.employee.id
      assert document.expires_on == Training.add_months(tomorrow, 12)
      assert document.is_current
      assert updated.certificate_document_id == document.id
      refute Training.certificate_unarchived?(updated, catalog)
      assert Training.unarchived_certificates() == []

      # Audit upload dokumen mencatat aktor HR.
      assert Repo.exists?(
               from log in AccessLog,
                 where:
                   log.employee_document_id == ^document.id and log.action == "upload" and
                     log.actor_id == ^hr.id
             )

      # Akses FR-11: pemilik + atasan langsung boleh, karyawan lain tidak.
      assert Documents.can_view?(tetap.user, document)
      assert Documents.can_view?(supervisor.user, document)
      refute Documents.can_view?(kontrak.user, document)

      assert "training_certificate_archived" in event_types_for(tetap.user.id)
    end

    test "unggah ulang mengganti versi seri sama; magic bytes menolak berkas menyamar" do
      %{hr: hr, tetap: tetap} = org()

      catalog =
        catalog_fixture(hr, %{"has_certificate" => true, "certificate_validity_months" => 6})

      session = session_fixture(hr, %{catalog: catalog, capacity: 5})
      participant = completed_participant_fixture(hr, session, tetap.employee)

      disguised = %{
        binary: "bukan pdf sama sekali",
        content_type: "application/pdf",
        filename: "sertifikat.pdf"
      }

      assert {:error, :document_content_mismatch} =
               Training.upload_certificate(hr, participant, %{}, disguised)

      assert Repo.aggregate(EmployeeDocument, :count) == 0
      assert Repo.get!(Participant, participant.id).certificate_document_id == nil

      assert {:ok, updated} = Training.upload_certificate(hr, participant, %{}, pdf_file())
      first = Training.current_certificate_document(updated)

      assert {:ok, updated} =
               Training.upload_certificate(hr, updated, %{}, pdf_file("sertifikat-baru.pdf"))

      second = Training.current_certificate_document(updated)
      assert second.series_id == first.series_id
      assert second.version == 2
      assert second.is_current
      assert updated.certificate_document_id == second.id
      refute Repo.get!(EmployeeDocument, first.id).is_current
    end

    test "sertifikat hanya peserta selesai katalog bersertifikat; storage produksi belum S3 diblokir" do
      %{hr: hr, tetap: tetap, kontrak: kontrak} = org()

      plain_catalog = catalog_fixture(hr, %{"has_certificate" => false})
      plain_session = session_fixture(hr, %{catalog: plain_catalog, capacity: 5})
      plain_participant = completed_participant_fixture(hr, plain_session, tetap.employee)

      assert {:error, :catalog_without_certificate} =
               Training.upload_certificate(hr, plain_participant, %{}, pdf_file())

      cert_catalog = catalog_fixture(hr, %{"has_certificate" => true})
      cert_session = session_fixture(hr, %{catalog: cert_catalog, capacity: 5})
      unfinished = participant_fixture(hr, cert_session, kontrak.employee)

      assert {:error, :participant_not_completed} =
               Training.upload_certificate(hr, unfinished, %{}, pdf_file())

      completed = completed_participant_fixture(hr, cert_session, tetap.employee)

      previous_env = Application.get_env(:hris, :env)
      Application.put_env(:hris, :env, :prod)
      on_exit(fn -> Application.put_env(:hris, :env, previous_env) end)

      assert {:error, :storage_not_configured} =
               Training.upload_certificate(hr, completed, %{}, pdf_file())

      assert Repo.aggregate(EmployeeDocument, :count) == 0
      assert Repo.get!(Participant, completed.id).certificate_document_id == nil
    end

    test "training.manage tanpa documents.manage tetap bisa mengarsipkan sertifikat" do
      %{tetap: tetap} = org()
      hr = hr_user()
      manager = user_with_permissions_fixture(["training.manage"])
      refute Authorization.can?(manager, "documents.manage")

      catalog = catalog_fixture(hr, %{"has_certificate" => true})
      session = session_fixture(hr, %{catalog: catalog, capacity: 5})
      participant = completed_participant_fixture(hr, session, tetap.employee)

      assert {:ok, updated} = Training.upload_certificate(manager, participant, %{}, pdf_file())
      assert Training.current_certificate_document(updated).uploaded_by_id == manager.id
    end
  end

  describe "pelatihan wajib & kepatuhan (OI-31 §7)" do
    test "cakupan departemen/jabatan/semua, patuh karena sertifikat berlaku, belum terarsip belum patuh" do
      %{
        hr: hr,
        department: department,
        position: position,
        tetap: tetap,
        kontrak: kontrak,
        harian: harian
      } =
        org()

      other_department = department_fixture()

      outsider =
        employee_with_account(%{name: "Luar Cakupan", department_id: other_department.id})

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 Wajib",
          "has_certificate" => true,
          "certificate_validity_months" => 12,
          "is_mandatory" => true,
          "mandatory_department_ids" => [department.id]
        })

      [entry] = Training.compliance()
      assert entry.catalog.id == catalog.id
      # Cakupan departemen: atasan + tetap + kontrak + harian + tanpa akun.
      assert entry.scope_count == 5
      assert entry.non_compliant_count == 5
      refute Enum.any?(entry.rows, &(&1.employee.id == outsider.employee.id))

      session = session_fixture(hr, %{catalog: catalog, capacity: 10})
      participant = completed_participant_fixture(hr, session, tetap.employee)

      # Selesai tapi sertifikat belum terarsip = belum patuh.
      [entry] = Training.compliance()
      row = Enum.find(entry.rows, &(&1.employee.id == tetap.employee.id))
      assert row.status == :belum_patuh

      {:ok, _} = Training.upload_certificate(hr, participant, %{}, pdf_file())

      [entry] = Training.compliance()
      row = Enum.find(entry.rows, &(&1.employee.id == tetap.employee.id))
      assert row.status == :patuh
      assert entry.compliant_count == 1
      assert entry.non_compliant_count == 4

      # Cakupan jabatan: hanya pemegang jabatan itu.
      {:ok, _} =
        Training.update_catalog(hr, catalog, %{
          "mandatory_department_ids" => [],
          "mandatory_position_ids" => [position.id]
        })

      [entry] = Training.compliance()
      scoped_ids = Enum.map(entry.rows, & &1.employee.id)
      assert tetap.employee.id in scoped_ids
      refute kontrak.employee.id in scoped_ids
      refute harian.employee.id in scoped_ids

      # Cakupan kosong = semua karyawan aktif.
      {:ok, _} =
        Training.update_catalog(hr, catalog, %{
          "mandatory_department_ids" => [],
          "mandatory_position_ids" => []
        })

      [entry] = Training.compliance()
      assert Enum.any?(entry.rows, &(&1.employee.id == outsider.employee.id))
      assert Training.scope_label(Training.get_catalog!(catalog.id)) == "Semua karyawan aktif"
    end

    test "sertifikat kedaluwarsa menjadi belum patuh; segera kedaluwarsa tetap patuh berpenanda" do
      %{hr: hr, tetap: tetap, kontrak: kontrak} = org()
      today = Attendance.jakarta_today()

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 Wajib Kedaluwarsa",
          "has_certificate" => true,
          "certificate_validity_months" => 12,
          "is_mandatory" => true
        })

      session = session_fixture(hr, %{catalog: catalog, capacity: 10})

      expired_participant = completed_participant_fixture(hr, session, tetap.employee)

      {:ok, _} =
        Training.upload_certificate(
          hr,
          expired_participant,
          %{"expires_on" => Date.to_iso8601(Date.add(today, -1))},
          pdf_file()
        )

      expiring_participant = completed_participant_fixture(hr, session, kontrak.employee)

      {:ok, _} =
        Training.upload_certificate(
          hr,
          expiring_participant,
          %{"expires_on" => Date.to_iso8601(Date.add(today, 10))},
          pdf_file()
        )

      [entry] = Training.compliance(today)
      expired_row = Enum.find(entry.rows, &(&1.employee.id == tetap.employee.id))
      expiring_row = Enum.find(entry.rows, &(&1.employee.id == kontrak.employee.id))

      assert expired_row.status == :belum_patuh
      assert expiring_row.status == :segera_kedaluwarsa
      assert entry.expiring_soon_count == 1
    end

    test "katalog tanpa sertifikat: masa berlaku kepatuhan menentukan patuh" do
      %{hr: hr, tetap: tetap} = org()
      today = Attendance.jakarta_today()

      catalog =
        catalog_fixture(hr, %{
          "title" => "Induksi Wajib",
          "has_certificate" => false,
          "certificate_validity_months" => 1,
          "is_mandatory" => true
        })

      # Sesi selesai 2 bulan lalu: penyelesaian di luar masa berlaku 1 bulan.
      past = Date.add(today, -60)

      session =
        session_fixture(hr, %{
          catalog: catalog,
          capacity: 5,
          starts_at: jakarta_datetime(past, ~T[09:00:00]),
          ends_at: jakarta_datetime(past, ~T[15:00:00])
        })

      completed_participant_fixture(hr, session, tetap.employee)

      [entry] = Training.compliance(today)
      row = Enum.find(entry.rows, &(&1.employee.id == tetap.employee.id))
      assert row.status == :belum_patuh
      assert row.last_completion == past

      # Tanpa masa berlaku: sekali selesai patuh selamanya.
      {:ok, _} = Training.update_catalog(hr, catalog, %{"certificate_validity_months" => nil})
      [entry] = Training.compliance(today)
      row = Enum.find(entry.rows, &(&1.employee.id == tetap.employee.id))
      assert row.status == :patuh
    end

    test "ringkasan mingguan dedupe per katalog+minggu, tanpa nama di kabar, atasan menerima ringkasan" do
      %{hr: hr, supervisor: supervisor, tetap: tetap} = org()
      today = Attendance.jakarta_today()

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 Wajib Ringkasan",
          "has_certificate" => true,
          "is_mandatory" => true
        })

      result = Training.send_compliance_summaries(today)
      assert result.created >= 2

      hr_notifications =
        Enum.filter(notifications_for(hr.id), &(&1.event_type == "training_compliance_summary"))

      assert length(hr_notifications) == 1
      assert hd(hr_notifications).category == "pelatihan"
      refute hd(hr_notifications).body =~ tetap.employee.name
      assert hd(hr_notifications).body =~ "K3 Wajib Ringkasan"

      supervisor_notifications =
        Enum.filter(
          notifications_for(supervisor.user.id),
          &(&1.event_type == "training_compliance_summary")
        )

      assert length(supervisor_notifications) == 1
      refute hd(supervisor_notifications).body =~ tetap.employee.name

      # Jalan kedua minggu yang sama: dedupe, tidak ada kabar baru.
      result2 = Training.send_compliance_summaries(today)
      assert result2.created == 0
      assert catalog.is_mandatory
    end
  end

  describe "notifikasi kategori pelatihan (§10, UAT-28)" do
    test "terdaftar/tunggu/naik/batal/selesai/sertifikat ke penerima benar, pelaku dilewati, email tanpa nilai/biaya/alasan" do
      %{hr: hr, supervisor: supervisor, tetap: tetap, kontrak: kontrak, tanpa_akun: tanpa_akun} =
        org()

      catalog = catalog_fixture(hr, %{"has_certificate" => true})
      session = session_fixture(hr, %{catalog: catalog, capacity: 1, total_cost: 999_000})

      {:ok, participant} = Training.register_participant(hr, session, tetap.employee.id)
      {:ok, _waiting} = Training.register_participant(hr, session, kontrak.employee.id)
      {:ok, _no_account} = Training.register_participant(hr, session, tanpa_akun.employee.id)

      assert "training_registered" in event_types_for(tetap.user.id)
      assert "training_registered" in event_types_for(supervisor.user.id)
      assert "training_waitlisted" in event_types_for(kontrak.user.id)
      # Pelaku (HR) tidak menerima kabar tindakannya.
      assert notifications_for(hr.id) == []

      {:ok, _} = Training.start_session(hr, session)
      {:ok, participant} = Training.record_attendance(hr, participant, "hadir", score: 77)
      {:ok, participant} = Training.record_completion(hr, participant, "selesai")
      {:ok, _} = Training.upload_certificate(hr, participant, %{}, pdf_file())

      assert "training_completion_recorded" in event_types_for(tetap.user.id)
      assert "training_certificate_archived" in event_types_for(tetap.user.id)

      # Isi kabar/email tidak memuat nilai, biaya, atau alasan.
      for notification <-
            notifications_for(tetap.user.id) ++ notifications_for(supervisor.user.id) do
        assert notification.category == "pelatihan"
        refute notification.body =~ "77"
        refute notification.body =~ "999"
      end

      # Delivery email terjadwal untuk kabar peserta.
      assert Repo.exists?(
               from d in Delivery,
                 join: n in Notification,
                 on: n.id == d.notification_id,
                 where: n.recipient_user_id == ^tetap.user.id and d.channel == "email"
             )
    end

    test "jadwal sesi diubah mengabari peserta; perubahan sebelum ada peserta tidak berkabar" do
      %{hr: hr, tetap: tetap} = org()
      tomorrow = Date.add(Attendance.jakarta_today(), 1)
      session = session_fixture(hr, %{capacity: 5})

      {:ok, session} = Training.update_session(hr, session, %{"location" => "Ruang Baru"})
      assert notifications_for(tetap.user.id) == []

      participant_fixture(hr, session, tetap.employee)
      before = length(notifications_for(tetap.user.id))

      {:ok, _} =
        Training.update_session(hr, session, %{
          "starts_at" => jakarta_datetime(Date.add(tomorrow, 1), ~T[09:00:00]),
          "ends_at" => jakarta_datetime(Date.add(tomorrow, 1), ~T[15:00:00])
        })

      notifications = notifications_for(tetap.user.id)
      assert length(notifications) == before + 1
      assert List.last(notifications).event_type == "training_session_changed"
    end

    test "preferensi email kategori pelatihan dihormati" do
      %{hr: hr, tetap: tetap} = org()
      assert "pelatihan" in Notifications.categories()

      {:ok, _} = Notifications.set_email_preference(tetap.user.id, "pelatihan", false)
      refute Notifications.email_enabled?(tetap.user.id, "pelatihan")

      session = session_fixture(hr, %{capacity: 5})
      participant_fixture(hr, session, tetap.employee)

      delivery =
        Repo.one!(
          from d in Delivery,
            join: n in Notification,
            on: n.id == d.notification_id,
            where: n.recipient_user_id == ^tetap.user.id
        )

      assert delivery.status == "dilewati_preferensi"
      # In-app tetap masuk.
      assert "training_registered" in event_types_for(tetap.user.id)
    end

    test "pengingat H-3/H-1 hanya peserta terdaftar, dedupe, sesi batal tidak diingatkan" do
      %{hr: hr, tetap: tetap, kontrak: kontrak, harian: harian} = org()
      today = Attendance.jakarta_today()

      session =
        session_fixture(hr, %{
          capacity: 1,
          starts_at: jakarta_datetime(Date.add(today, 3), ~T[09:00:00]),
          ends_at: jakarta_datetime(Date.add(today, 3), ~T[15:00:00])
        })

      participant_fixture(hr, session, tetap.employee)
      participant_fixture(hr, session, kontrak.employee)

      result = Training.send_session_reminders(today)
      assert result.created == 1
      assert "training_session_reminder" in event_types_for(tetap.user.id)
      refute "training_session_reminder" in event_types_for(kontrak.user.id)

      # Dedupe: jalan lagi hari sama tidak menggandakan.
      assert Training.send_session_reminders(today).created == 0

      # H-1 mengingatkan lagi (bucket berbeda).
      assert Training.send_session_reminders(Date.add(today, 2)).created == 1

      reminders =
        Enum.filter(
          notifications_for(tetap.user.id),
          &(&1.event_type == "training_session_reminder")
        )

      assert length(reminders) == 2

      # Sesi batal tidak diingatkan.
      cancelled_session =
        session_fixture(hr, %{
          capacity: 5,
          starts_at: jakarta_datetime(Date.add(today, 1), ~T[09:00:00]),
          ends_at: jakarta_datetime(Date.add(today, 1), ~T[15:00:00])
        })

      participant_fixture(hr, cancelled_session, harian.employee)
      {:ok, _} = Training.cancel_session(hr, cancelled_session, "Batal uji")
      Training.send_session_reminders(today)
      refute "training_session_reminder" in event_types_for(harian.user.id)
    end
  end

  describe "laporan & privasi (§9.3, §11.2)" do
    test "export pelatihan butuh reports.export + training.view, dataset sesi/peserta/kepatuhan, audit tercatat" do
      %{hr: hr, tetap: tetap} = org()

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 Laporan",
          "has_certificate" => true,
          "certificate_validity_months" => 12,
          "is_mandatory" => true
        })

      session =
        session_fixture(hr, %{
          catalog: catalog,
          capacity: 5,
          cost_per_participant: 100_000,
          total_cost: 500_000
        })

      participant = completed_participant_fixture(hr, session, tetap.employee)
      {:ok, participant} = Training.record_score(hr, participant, 88)
      {:ok, _} = Training.upload_certificate(hr, participant, %{}, pdf_file())

      assert Reports.permissions_for("pelatihan") == ["reports.export", "training.view"]

      assert {:ok, file} = Reports.build_file("pelatihan", %{"format" => "xlsx"}, hr)
      keys = Enum.map(file.datasets, & &1.key)
      assert keys == ["pelatihan_sesi", "pelatihan_peserta", "pelatihan_kepatuhan"]

      peserta = Enum.find(file.datasets, &(&1.key == "pelatihan_peserta"))
      assert [row] = peserta.rows
      assert tetap.employee.name in row
      assert 88 in row

      sesi = Enum.find(file.datasets, &(&1.key == "pelatihan_sesi"))
      assert [session_row] = sesi.rows
      assert 500_000 in session_row

      kepatuhan = Enum.find(file.datasets, &(&1.key == "pelatihan_kepatuhan"))

      assert Enum.any?(kepatuhan.rows, fn row -> tetap.employee.name in row and "Patuh" in row end)

      # PDF hanya sesi + ringkasan kepatuhan.
      assert {:ok, pdf} = Reports.build_file("pelatihan", %{"format" => "pdf"}, hr)

      assert Enum.map(pdf.datasets, & &1.key) == [
               "pelatihan_sesi",
               "pelatihan_kepatuhan_ringkasan"
             ]

      assert pdf.binary =~ "%PDF"

      # CSV memilih dataset.
      assert {:ok, csv} =
               Reports.build_file("pelatihan", %{"format" => "csv", "dataset" => "peserta"}, hr)

      assert csv.binary =~ tetap.employee.name
      assert {:error, _message} = Reports.build_file("pelatihan", %{"format" => "csv"}, hr)

      # Audit unduhan per dataset.
      logs = Reports.log_export!(hr, file)
      assert Enum.map(logs, & &1.report) == keys
    end

    test "akses peserta: karyawan hanya dirinya, atasan hanya bawahan langsung, HR semua" do
      %{hr: hr, supervisor: supervisor, tetap: tetap, kontrak: kontrak} = org()
      session = session_fixture(hr, %{capacity: 5})
      participant = participant_fixture(hr, session, tetap.employee)

      assert Training.can_view_participant?(hr, participant)
      assert Training.can_view_participant?(tetap.user, participant)
      assert Training.can_view_participant?(supervisor.user, participant)
      refute Training.can_view_participant?(kontrak.user, participant)

      # Daftar difilter di query.
      assert Training.my_participants(tetap.employee.id) |> Enum.map(& &1.id) == [participant.id]
      assert Training.my_participants(kontrak.employee.id) == []

      assert Training.subordinate_participants(supervisor.employee.id)
             |> Enum.map(& &1.id) == [participant.id]

      assert Training.subordinate_participants(tetap.employee.id) == []
    end

    test "panel dashboard: sesi mendatang, lewat jadwal, sertifikat belum terarsip, kepatuhan" do
      %{hr: hr, tetap: tetap} = org()
      today = Attendance.jakarta_today()

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 Panel",
          "has_certificate" => true,
          "is_mandatory" => true
        })

      upcoming = session_fixture(hr, %{catalog: catalog, capacity: 5})
      participant = completed_participant_fixture(hr, upcoming, tetap.employee)

      overdue =
        session_fixture(hr, %{
          catalog: catalog,
          capacity: 5,
          starts_at: jakarta_datetime(Date.add(today, -1), ~T[09:00:00]),
          ends_at: jakarta_datetime(Date.add(today, -1), ~T[15:00:00])
        })

      panel = Training.dashboard_panel(today)
      assert Enum.any?(panel.upcoming, &(&1.id == upcoming.id))
      assert panel.upcoming_counts[upcoming.id].seat == 1
      assert panel.overdue_count >= 1
      assert Enum.any?(panel.overdue, &(&1.id == overdue.id))
      assert panel.unarchived_count == 1
      assert Enum.any?(panel.unarchived, &(&1.id == participant.id))

      assert Enum.any?(
               panel.mandatory,
               &(&1.catalog.id == catalog.id and &1.non_compliant_count > 0)
             )
    end
  end

  describe "UAT-27 ujung ke ujung" do
    test "katalog -> sesi -> daftar massal -> hadir/nilai/selesai -> sertifikat -> kepatuhan patuh" do
      %{hr: hr, department: department, tetap: tetap} = org()

      catalog =
        catalog_fixture(hr, %{
          "title" => "K3 UAT-27",
          "category" => "keselamatan_k3",
          "provider_kind" => "eksternal",
          "provider_name" => "Lembaga UAT",
          "has_certificate" => true,
          "certificate_validity_months" => 24,
          "is_mandatory" => true,
          "mandatory_department_ids" => [department.id]
        })

      session = session_fixture(hr, %{catalog: catalog, capacity: 10})
      assert {:ok, results} = Training.register_department(hr, session, department.id)
      assert Enum.all?(results, &match?({:ok, _}, &1.result))

      {:ok, _} = Training.start_session(hr, session)

      participant =
        Repo.get_by!(Participant, session_id: session.id, employee_id: tetap.employee.id)

      {:ok, participant} = Training.record_attendance(hr, participant, "hadir", score: 92)
      {:ok, participant} = Training.record_completion(hr, participant, "selesai")
      {:ok, _} = Training.complete_session(hr, session)
      {:ok, participant} = Training.upload_certificate(hr, participant, %{}, pdf_file())

      document = Training.current_certificate_document(participant)
      assert document.kind == "sertifikat"
      assert Documents.can_view?(tetap.user, document)

      [entry] = Training.compliance()
      row = Enum.find(entry.rows, &(&1.employee.id == tetap.employee.id))
      assert row.status == :patuh

      assert "training_registered" in event_types_for(tetap.user.id)
      assert "training_certificate_archived" in event_types_for(tetap.user.id)
    end
  end
end
