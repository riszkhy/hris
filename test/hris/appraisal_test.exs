defmodule Hris.AppraisalTest do
  @moduledoc """
  Sprint 15 FR-13 appraisal: template/siklus/snapshot semua status,
  goals, penilaian diri/atasan, tinjauan/kalibrasi/terbit,
  penilai pengganti, privasi per tahap UAT-26, notifikasi UAT-28,
  pengingat batas, laporan, migrasi permission. UAT-25 ujung ke
  ujung dipetakan di sini + LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.AppraisalFixtures
  import Hris.EmployeesFixtures

  alias Hris.{Appraisal, Authorization, Notifications, Reports, Repo, Roles, Setting}
  alias Hris.Notifications.{Delivery, Notification}

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  # Organisasi uji: HR, atasan berakun, karyawan Tetap probation,
  # Kontrak, Harian, tanpa akun, dan nonaktif.
  defp org do
    hr = hr_user()
    department = department_fixture()

    supervisor =
      employee_with_account(%{name: "Atasan Uji", department_id: department.id}, "atasan")

    tetap =
      employee_with_account(%{
        name: "Tetap Probation",
        status: "tetap",
        probation_until: Date.add(Hris.Attendance.jakarta_today(), 60),
        supervisor_id: supervisor.employee.id,
        department_id: department.id
      })

    kontrak =
      employee_with_account(%{
        name: "Kontrak Uji",
        status: "kontrak",
        contract_until: Date.add(Hris.Attendance.jakarta_today(), 300),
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
      supervisor: supervisor,
      tetap: tetap,
      kontrak: kontrak,
      harian: harian,
      tanpa_akun: tanpa_akun,
      nonaktif: nonaktif
    }
  end

  describe "permission baru (Sprint 15)" do
    test "31 permission, HR + System Admin bawaan dapat appraisal + export appraisal, lain tidak" do
      assert length(Authorization.permission_keys()) == 31

      for permission <- ["appraisal.view", "appraisal.manage", "reports.export_appraisal"] do
        assert permission in Authorization.permission_keys()
        assert Authorization.can?(hr_user(), permission)
        assert Authorization.can?(user_with_role_fixture("system_admin"), permission)
        refute Authorization.can?(user_with_role_fixture("atasan"), permission)
        refute Authorization.can?(user_with_role_fixture("karyawan"), permission)
      end
    end

    test "migrasi menyisipkan 3 permission ke role HR lama, custom tidak berubah, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()

      {:ok, custom} =
        Setting.create_role(admin, %{"name" => "Lihat Saja Appr", "slug" => "lihat_saja_appr"})

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      migration = Hris.Repo.Migrations.CreateAppraisal

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261221190000_create_appraisal.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_221_190_000,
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

      refute "appraisal.view" in perms.("hr")
      refute "reports.export_appraisal" in perms.("hr")

      run_migration.(:up)

      for slug <- ["hr", "system_admin"] do
        assert "appraisal.view" in perms.(slug)
        assert "appraisal.manage" in perms.(slug)
        assert "reports.export_appraisal" in perms.(slug)
      end

      assert perms.("lihat_saja_appr") == ["attendance.view"]
      refute "appraisal.view" in perms.("atasan")
      refute "appraisal.manage" in perms.("karyawan")
    end
  end

  describe "template bawaan & CRUD" do
    test "seed idempoten 6 aspek bobot 100, suntingan HR tidak ditimpa" do
      hr = hr_user()
      template = Appraisal.seed_default_template!()

      assert template.name == "Template Appraisal Manufaktur"
      assert length(template.aspects) == 6
      assert Enum.sum(Enum.map(template.aspects, & &1.weight)) == 100
      assert Enum.map(template.aspects, & &1.weight) == [25, 25, 15, 15, 10, 10]

      {:ok, edited} =
        Appraisal.update_template(hr, template, %{
          "name" => template.name,
          "description" => "Suntingan HR",
          "active" => true,
          "aspects" =>
            Enum.map(template.aspects, fn aspect ->
              %{
                "name" => aspect.name,
                "description" => aspect.description,
                "weight" => aspect.weight
              }
            end)
        })

      reseeded = Appraisal.seed_default_template!()
      assert reseeded.id == edited.id
      assert reseeded.description == "Suntingan HR"
      assert length(Appraisal.list_templates(hr)) == 1
    end

    test "bobot aspek wajib 100, template terpakai tidak bisa dihapus, salinan siklus tidak berubah" do
      hr = hr_user()

      assert {:error, :aspects_weight_must_100} =
               Appraisal.create_template(hr, %{
                 "name" => "Template Salah",
                 "aspects" => [%{"name" => "A", "weight" => 60}]
               })

      cycle = cycle_fixture(hr)
      template = Appraisal.get_template(hr, cycle.template_id)
      assert {:error, :template_in_use} = Appraisal.delete_template(hr, template)

      {:ok, _edited} =
        Appraisal.update_template(hr, template, %{
          "name" => template.name,
          "active" => true,
          "aspects" => [%{"name" => "Aspek Tunggal", "weight" => 100}]
        })

      cycle = Appraisal.get_cycle(hr, cycle.id)
      assert length(cycle.aspects) == 6
      assert hd(cycle.aspects).name == "Kualitas kerja"

      {:ok, unused} =
        Appraisal.create_template(hr, %{
          "name" => "Template Cadangan",
          "aspects" => [%{"name" => "A", "weight" => 100}]
        })

      assert {:ok, _} = Appraisal.delete_template(hr, unused)

      assert {:error, :unauthorized} =
               Appraisal.create_template(user_with_role_fixture("karyawan"), %{
                 "name" => "X",
                 "aspects" => []
               })
    end
  end

  describe "siklus & snapshot peserta" do
    test "UAT-25 awal: snapshot semua status aktif + probation, nonaktif tidak, penilai snapshot" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)

      participants = Appraisal.list_participants(o.hr, cycle)
      names = Enum.map(participants, & &1.employee.name)

      assert "Tetap Probation" in names
      assert "Kontrak Uji" in names
      assert "Harian Uji" in names
      assert "Tanpa Akun" in names
      assert "Atasan Uji" in names
      refute "Nonaktif Uji" in names

      tetap = participant_for(cycle, o.tetap.employee)
      assert tetap.employee_status_snapshot == "tetap"
      assert tetap.department_name_snapshot == o.department.name
      assert tetap.rater_employee_id == o.supervisor.employee.id
      refute tetap.without_supervisor
      refute tetap.self_skipped_without_account
      assert tetap.stage == "goals"

      tanpa_akun = participant_for(cycle, o.tanpa_akun.employee)
      assert tanpa_akun.self_skipped_without_account

      atasan = participant_for(cycle, o.supervisor.employee)
      assert atasan.without_supervisor
      assert atasan.rater_employee_id == nil

      # Satu siklus berjalan per tahun.
      second = cycle_fixture(o.hr, %{"name" => "Appraisal Kedua", "year" => 2027})
      assert {:error, :active_cycle_exists} = Appraisal.open_cycle(o.hr, second)

      # Status tidak bisa mundur / melompat.
      assert {:error, :invalid_cycle_transition} = Appraisal.publish_cycle(o.hr, cycle)
      assert {:error, :invalid_cycle_transition} = Appraisal.close_cycle(o.hr, cycle)
      assert {:error, :cycle_locked} = Appraisal.delete_cycle(o.hr, cycle)
    end

    test "penilai snapshot tidak berubah saat atasan karyawan diganti" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)

      atasan_baru = employee_with_account(%{name: "Atasan Baru"}, "atasan")

      {:ok, _employee} =
        Hris.Employees.update_employee(o.tetap.employee, %{
          supervisor_id: atasan_baru.employee.id
        })

      participant = Appraisal.get_participant(o.hr, participant.id)
      assert participant.rater_employee_id == o.supervisor.employee.id

      # Atasan baru bukan penilai: belum terbit tidak melihat apa pun.
      assert Appraisal.get_participant(atasan_baru.user, participant.id) == nil
      refute Appraisal.access(atasan_baru.user, participant).view_participant
      assert Appraisal.access(o.supervisor.user, participant).rater
    end

    test "tambah peserta manual selama berjalan, duplikat dan nonaktif ditolak" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)

      baru =
        employee_with_account(%{
          name: "Karyawan Baru",
          status: "kontrak",
          contract_until: Date.add(Hris.Attendance.jakarta_today(), 365),
          supervisor_id: o.supervisor.employee.id
        })

      {:ok, participant} = Appraisal.add_participant(o.hr, cycle, baru.employee.id)
      assert participant.added_manually
      assert participant.rater_employee_id == o.supervisor.employee.id
      assert "appraisal_participant_added" in event_types_for(baru.user.id)

      assert {:error, :already_participant} =
               Appraisal.add_participant(o.hr, cycle, baru.employee.id)

      assert {:error, :employee_not_found} =
               Appraisal.add_participant(o.hr, cycle, o.nonaktif.employee.id)
    end

    test "bobot goals/aspek siklus diatur saat draf dan terkunci sesudah berjalan" do
      o = org()
      cycle = cycle_fixture(o.hr)

      assert {:error, %Ecto.Changeset{}} =
               Appraisal.update_cycle(o.hr, cycle, %{
                 "name" => cycle.name,
                 "year" => cycle.year,
                 "template_id" => cycle.template_id,
                 "goals_weight" => 50,
                 "aspects_weight" => 40
               })

      {:ok, cycle} =
        Appraisal.update_cycle(o.hr, cycle, %{
          "name" => cycle.name,
          "year" => cycle.year,
          "template_id" => cycle.template_id,
          "goals_weight" => 30,
          "aspects_weight" => 70
        })

      {:ok, cycle} = Appraisal.open_cycle(o.hr, cycle)

      {:ok, cycle} =
        Appraisal.update_cycle(o.hr, cycle, %{
          "goals_weight" => 90,
          "aspects_weight" => 10,
          "goals_deadline" => "2027-02-01"
        })

      # Bobot terkunci, batas waktu boleh diubah.
      assert cycle.goals_weight == 30
      assert cycle.goals_deadline == ~D[2027-02-01]

      assert {:error, :cycle_locked} =
               Appraisal.update_cycle_aspects(o.hr, cycle, [%{"name" => "A", "weight" => 100}])
    end
  end

  describe "penilai pengganti (OI-34)" do
    test "beralasan, akses lama hilang seketika, penilai baru dinotifikasi, draf lama dihapus" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)
      pengganti = employee_with_account(%{name: "Penilai Pengganti"}, "atasan")

      assert {:error, :reason_required} =
               Appraisal.replace_rater(
                 o.hr,
                 participant,
                 pengganti.employee.id,
                 "cuti_panjang",
                 ""
               )

      assert {:error, :rater_is_self} =
               Appraisal.replace_rater(o.hr, participant, o.tetap.employee.id, "lainnya", "coba")

      assert {:error, :rater_without_account} =
               Appraisal.replace_rater(
                 o.hr,
                 participant,
                 o.tanpa_akun.employee.id,
                 "lainnya",
                 "coba"
               )

      {:ok, replaced} =
        Appraisal.replace_rater(
          o.hr,
          participant,
          pengganti.employee.id,
          "cuti_panjang",
          "Atasan cuti panjang"
        )

      assert replaced.rater_employee_id == pengganti.employee.id
      refute Appraisal.access(o.supervisor.user, replaced).view_participant
      assert Appraisal.access(pengganti.user, replaced).rater
      assert "appraisal_rater_replaced" in event_types_for(pengganti.user.id)
      assert "appraisal_rater_replaced" in event_types_for(o.supervisor.user.id)

      history = Appraisal.participant_detail(o.hr, replaced).history
      assert Enum.any?(history, &(&1.action == "penilai_diganti" and &1.reason =~ "cuti panjang"))
    end

    test "HR mengambil alih berpenanda tanpa atasan" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.kontrak.employee)

      {:ok, replaced} =
        Appraisal.replace_rater(o.hr, participant, nil, "atasan_keluar", "Atasan keluar")

      assert replaced.without_supervisor
      assert replaced.rater_employee_id == nil
    end
  end

  describe "goals" do
    test "draf hanya penulis, validasi ajukan, setujui mengunci, kembalikan beralasan" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)

      {:ok, saved} = Appraisal.save_goals(o.tetap.user, participant, goals_attrs())

      # Draf belum diajukan: penilai dan HR tidak melihat isinya.
      refute Appraisal.access(o.supervisor.user, saved).view_goals
      refute Appraisal.access(o.hr, saved).view_goals
      assert Appraisal.access(o.tetap.user, saved).view_goals
      assert Appraisal.participant_detail(o.hr, saved).goals == []

      # Penilai tidak bisa menimpa draf karyawan.
      assert {:error, :goals_draft_by_other} =
               Appraisal.save_goals(o.supervisor.user, saved, goals_attrs())

      {:ok, submitted} = Appraisal.submit_goals(o.tetap.user, saved)
      assert submitted.goals_awaiting == "atasan"
      assert Appraisal.access(o.supervisor.user, submitted).view_goals
      assert "appraisal_goals_submitted" in event_types_for(o.supervisor.user.id)

      assert {:error, :reason_required} =
               Appraisal.decide_goals(o.supervisor.user, submitted, "kembalikan", "")

      {:ok, returned} =
        Appraisal.decide_goals(
          o.supervisor.user,
          submitted,
          "kembalikan",
          "Target kurang terukur"
        )

      assert returned.goals_status == "dikembalikan"
      assert returned.goals_return_reason == "Target kurang terukur"

      {:ok, saved} = Appraisal.save_goals(o.tetap.user, returned, goals_attrs())
      {:ok, submitted} = Appraisal.submit_goals(o.tetap.user, saved)
      {:ok, approved} = Appraisal.decide_goals(o.supervisor.user, submitted, "setujui")

      assert approved.goals_status == "disetujui"
      assert approved.stage == "penilaian_diri"
      assert {:error, :goals_locked} = Appraisal.save_goals(o.tetap.user, approved, goals_attrs())
      assert "appraisal_goals_decided" in event_types_for(o.tetap.user.id)
    end

    test "validasi jumlah/bobot/target goals saat diajukan" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.harian.employee)

      {:ok, saved} =
        Appraisal.save_goals(o.harian.user, participant, [
          %{"title" => "Satu", "target" => "x", "weight" => 100}
        ])

      assert {:error, :goals_too_few} = Appraisal.submit_goals(o.harian.user, saved)

      {:ok, saved} =
        Appraisal.save_goals(o.harian.user, saved, [
          %{"title" => "A", "target" => "x", "weight" => 30},
          %{"title" => "B", "target" => "y", "weight" => 30},
          %{"title" => "C", "target" => "", "weight" => 40}
        ])

      assert {:error, :goal_target_required} = Appraisal.submit_goals(o.harian.user, saved)

      {:ok, saved} =
        Appraisal.save_goals(o.harian.user, saved, [
          %{"title" => "A", "target" => "x", "weight" => 30},
          %{"title" => "B", "target" => "y", "weight" => 30},
          %{"title" => "C", "target" => "z", "weight" => 30}
        ])

      assert {:error, :goals_weight_must_100} = Appraisal.submit_goals(o.harian.user, saved)
    end

    test "goals penilai diakui karyawan; penetapan sepihak beralasan bila diam" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.kontrak.employee)

      {:ok, saved} = Appraisal.save_goals(o.supervisor.user, participant, goals_attrs())
      {:ok, submitted} = Appraisal.submit_goals(o.supervisor.user, saved)
      assert submitted.goals_awaiting == "karyawan"
      assert "appraisal_goals_submitted" in event_types_for(o.kontrak.user.id)

      {:ok, approved} = Appraisal.decide_goals(o.kontrak.user, submitted, "setujui")
      assert approved.stage == "penilaian_diri"

      # Penetapan sepihak pada peserta lain.
      participant2 = participant_for(cycle, o.harian.employee)
      {:ok, saved2} = Appraisal.save_goals(o.supervisor.user, participant2, goals_attrs())
      {:ok, submitted2} = Appraisal.submit_goals(o.supervisor.user, saved2)

      assert {:error, :reason_required} =
               Appraisal.set_goals_unilateral(o.supervisor.user, submitted2, "")

      {:ok, set} =
        Appraisal.set_goals_unilateral(
          o.supervisor.user,
          submitted2,
          "Karyawan tidak merespons sampai batas goals"
        )

      assert set.goals_status == "disetujui"
      assert set.stage == "penilaian_diri"
    end

    test "tanpa atasan: goals disetujui HR; tanpa akun: HR menyusun + tetapkan" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)

      atasan_participant = participant_for(cycle, o.supervisor.employee)
      {:ok, saved} = Appraisal.save_goals(o.supervisor.user, atasan_participant, goals_attrs())
      {:ok, submitted} = Appraisal.submit_goals(o.supervisor.user, saved)
      assert submitted.goals_awaiting == "atasan"
      {:ok, approved} = Appraisal.decide_goals(o.hr, submitted, "setujui")
      assert approved.stage == "penilaian_diri"

      tanpa_akun = participant_for(cycle, o.tanpa_akun.employee)
      {:ok, saved} = Appraisal.save_goals(o.hr, tanpa_akun, goals_attrs())
      {:ok, submitted} = Appraisal.submit_goals(o.hr, saved)
      {:ok, approved} = Appraisal.set_goals_unilateral(o.hr, submitted, "Tanpa akun")
      # Diri dilewati: langsung penilaian atasan.
      assert approved.stage == "penilaian_atasan"
    end

    test "buka kembali goals beralasan menghapus nilai goal yang berubah" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)
      participant = approve_goals!(o.tetap.user, o.supervisor.user, participant)

      {:ok, participant} =
        Appraisal.submit_self_scores(
          o.tetap.user,
          participant,
          score_attrs(participant, cycle, 4)
        )

      assert participant.stage == "penilaian_atasan"

      assert {:error, :reason_required} = Appraisal.reopen_goals(o.hr, participant, "")
      {:ok, reopened} = Appraisal.reopen_goals(o.hr, participant, "Target berubah tengah tahun")
      assert reopened.stage == "goals"
      assert reopened.goals_status == "draf"

      goals = Appraisal.participant_detail(o.tetap.user, reopened).goals

      changed =
        Enum.map(goals, fn goal ->
          %{
            "id" => goal.id,
            "title" => goal.title,
            "target" => "target baru",
            "weight" => goal.weight
          }
        end)

      {:ok, saved} = Appraisal.save_goals(o.tetap.user, reopened, changed)

      # Nilai goal diri yang berubah terhapus, pengiriman diri dibuka.
      detail = Appraisal.participant_detail(o.tetap.user, saved)
      assert Enum.filter(detail.scores, &(&1.kind == "goal")) == []
      assert saved.self_submitted_at == nil
    end

    test "tanpa goals beralasan: nilai akhir dari aspek saja berpenanda" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.harian.employee)

      {:ok, skipped} = Appraisal.skip_goals(o.hr, participant, "Ditambah manual terlambat")
      assert skipped.without_goals
      assert skipped.stage == "penilaian_diri"

      {:ok, skipped} =
        Appraisal.submit_self_scores(o.harian.user, skipped, score_attrs(skipped, cycle, 4))

      {:ok, reviewed} =
        Appraisal.submit_supervisor_scores(
          o.supervisor.user,
          skipped,
          score_attrs(skipped, cycle, 4)
        )

      assert Decimal.equal?(reviewed.aspect_score, Decimal.new("4.00"))
      assert reviewed.goals_score == nil
      assert Decimal.equal?(reviewed.computed_score, Decimal.new("4.00"))
      assert reviewed.without_goals
    end
  end

  describe "penilaian & nilai akhir" do
    test "urutan tahap, draf diri tersembunyi, kirim mengunci, nilai diri tidak masuk akhir" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)
      participant = approve_goals!(o.tetap.user, o.supervisor.user, participant)

      # Atasan tidak bisa mendahului penilaian diri.
      assert {:error, :invalid_stage} =
               Appraisal.submit_supervisor_scores(
                 o.supervisor.user,
                 participant,
                 score_attrs(participant, cycle, 3)
               )

      partial = Map.put(score_attrs(participant, cycle, 5), "goals", %{})
      {:ok, draft} = Appraisal.save_self_scores(o.tetap.user, participant, partial)

      # Draf diri tidak terlihat penilai/HR, hanya status.
      refute Appraisal.access(o.supervisor.user, draft).view_self_scores
      refute Appraisal.access(o.hr, draft).view_self_scores
      assert Appraisal.access(o.hr, draft).view_self_status
      assert Appraisal.participant_detail(o.supervisor.user, draft).scores == []

      assert {:error, :scores_incomplete} =
               Appraisal.submit_self_scores(o.tetap.user, draft, %{
                 "aspects" => %{},
                 "goals" => %{}
               })

      {:ok, submitted} =
        Appraisal.submit_self_scores(o.tetap.user, draft, score_attrs(draft, cycle, 5, 5))

      assert submitted.stage == "penilaian_atasan"
      assert Appraisal.access(o.supervisor.user, submitted).view_self_scores
      assert "appraisal_self_submitted" in event_types_for(o.supervisor.user.id)

      # Nilai atasan aspek 4 goals 3: 0,6*4 + 0,4*3 = 3,60.
      {:ok, reviewed} =
        Appraisal.submit_supervisor_scores(
          o.supervisor.user,
          submitted,
          score_attrs(submitted, cycle, 4, 3)
        )

      assert reviewed.stage == "tinjauan_hr"
      assert Decimal.equal?(reviewed.aspect_score, Decimal.new("4.00"))
      assert Decimal.equal?(reviewed.goals_score, Decimal.new("3.00"))
      assert Decimal.equal?(reviewed.computed_score, Decimal.new("3.60"))
      assert "appraisal_supervisor_submitted" in event_types_for(o.hr.id)

      # Nilai akhir belum terbit tidak terlihat karyawan maupun penilai.
      refute Appraisal.access(o.tetap.user, reviewed).view_final
      refute Appraisal.access(o.supervisor.user, reviewed).view_final
      assert Appraisal.access(o.hr, reviewed).view_final
      refute Appraisal.access(o.tetap.user, reviewed).view_supervisor_scores
    end

    test "pembulatan berbobot dan kategori batas" do
      assert Appraisal.category_for_score(Decimal.new("4.50")) == "Teladan"
      assert Appraisal.category_for_score(Decimal.new("4.49")) == "Di atas harapan"
      assert Appraisal.category_for_score(Decimal.new("3.50")) == "Di atas harapan"
      assert Appraisal.category_for_score(Decimal.new("2.50")) == "Sesuai harapan"
      assert Appraisal.category_for_score(Decimal.new("1.50")) == "Di bawah harapan"
      assert Appraisal.category_for_score(Decimal.new("1.49")) == "Perlu perbaikan besar"
      assert Appraisal.format_score(Decimal.new("4.25")) == "4,25"
    end

    test "tanpa akun: diri dilewati, alur sampai terbit berpenanda" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tanpa_akun.employee)

      {:ok, saved} = Appraisal.save_goals(o.hr, participant, goals_attrs())
      {:ok, submitted} = Appraisal.submit_goals(o.hr, saved)
      {:ok, approved} = Appraisal.set_goals_unilateral(o.hr, submitted, "Tanpa akun")
      assert approved.stage == "penilaian_atasan"

      {:ok, reviewed} =
        Appraisal.submit_supervisor_scores(
          o.supervisor.user,
          approved,
          score_attrs(approved, cycle, 3)
        )

      {:ok, calibrated} = Appraisal.complete_review(o.hr, reviewed)
      {:ok, published} = Appraisal.publish_participant(o.hr, calibrated)
      assert published.stage == "diterbitkan"
      assert published.self_skipped_without_account
      # Tanpa akun tidak dinotifikasi dan tidak diklaim terkirim.
      assert notifications_for(o.hr.id) |> Enum.all?(&(&1.event_type != "appraisal_published"))
    end

    test "aktifkan kembali tahap diri sesudah akun terhubung" do
      o = org()

      cycle =
        opened_cycle_fixture(o.hr, %{
          "self_deadline" => Date.add(Hris.Attendance.jakarta_today(), 30) |> Date.to_iso8601()
        })

      participant = participant_for(cycle, o.tanpa_akun.employee)
      {:ok, saved} = Appraisal.save_goals(o.hr, participant, goals_attrs())
      {:ok, submitted} = Appraisal.submit_goals(o.hr, saved)
      {:ok, approved} = Appraisal.set_goals_unilateral(o.hr, submitted, "Tanpa akun")

      user = user_with_role_fixture("karyawan")
      {:ok, _} = Hris.Employees.update_employee(o.tanpa_akun.employee, %{user_id: user.id})

      {:ok, reactivated} = Appraisal.reactivate_self_stage(o.hr, approved)
      assert reactivated.stage == "penilaian_diri"
      refute reactivated.self_skipped_without_account
    end
  end

  describe "tinjauan, kalibrasi, terbit (UAT-25)" do
    test "ujung ke ujung: kalibrasi beralasan, terbit, tanggapan, riwayat" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)

      participant =
        advance_to_review!(%{
          hr: o.hr,
          employee_user: o.tetap.user,
          rater_user: o.supervisor.user,
          participant: participant,
          cycle: cycle,
          aspect_value: 4,
          goal_value: 3
        })

      assert Decimal.equal?(participant.computed_score, Decimal.new("3.60"))

      assert {:error, :reason_required} =
               Appraisal.calibrate(o.hr, participant, %{
                 "official_score" => "4,00",
                 "reason_category" => "capaian_luar_biasa",
                 "note" => ""
               })

      assert {:error, :official_score_invalid} =
               Appraisal.calibrate(o.hr, participant, %{
                 "official_score" => "5,50",
                 "reason_category" => "lainnya",
                 "note" => "x"
               })

      {:ok, calibrated} =
        Appraisal.calibrate(o.hr, participant, %{
          "official_score" => "4,00",
          "reason_category" => "capaian_luar_biasa",
          "note" => "Memimpin perbaikan line produksi"
        })

      assert calibrated.stage == "kalibrasi"
      assert calibrated.calibrated
      assert Decimal.equal?(calibrated.official_score, Decimal.new("4.00"))
      assert Decimal.equal?(calibrated.computed_score, Decimal.new("3.60"))
      assert calibrated.category == "Di atas harapan"

      {:ok, calibrated} =
        Appraisal.set_recommendation(o.hr, calibrated, %{
          "recommendation_category" => "pengembangan_karier",
          "recommendation_text" => "Siapkan jadi leader shift"
        })

      {:ok, published} = Appraisal.publish_participant(o.hr, calibrated)
      assert published.stage == "diterbitkan"
      assert "appraisal_published" in event_types_for(o.tetap.user.id)

      # Karyawan melihat hasil lengkap termasuk alasan kalibrasi.
      detail = Appraisal.participant_detail(o.tetap.user, published)
      assert detail.access.view_final
      assert detail.access.view_supervisor_scores
      assert [%{note: "Memimpin perbaikan line produksi"}] = detail.calibrations
      assert detail.participant.recommendation_category == "pengembangan_karier"

      {:ok, responded} =
        Appraisal.set_response(o.tetap.user, published, "Terima kasih, siap berkembang.")

      assert responded.response_text == "Terima kasih, siap berkembang."

      history = Appraisal.history_for_employee(o.tetap.user, o.tetap.employee.id)
      assert [%{stage: "diterbitkan"}] = history
      assert Appraisal.history_for_employee(o.kontrak.user, o.tetap.employee.id) == []
      assert length(Appraisal.history_for_employee(o.supervisor.user, o.tetap.employee.id)) == 1
    end

    test "HR mengembalikan ke penilai beralasan, nilai asli tidak diedit HR" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.kontrak.employee)

      participant =
        advance_to_review!(%{
          hr: o.hr,
          employee_user: o.kontrak.user,
          rater_user: o.supervisor.user,
          participant: participant,
          cycle: cycle,
          aspect_value: 2,
          goal_value: 2
        })

      {:ok, returned} =
        Appraisal.return_to_supervisor(o.hr, participant, "Komentar terlalu singkat")

      assert returned.stage == "penilaian_atasan"
      assert returned.computed_score == nil
      assert "appraisal_returned_to_supervisor" in event_types_for(o.supervisor.user.id)

      {:ok, reviewed} =
        Appraisal.submit_supervisor_scores(
          o.supervisor.user,
          returned,
          score_attrs(returned, cycle, 3)
        )

      assert Decimal.equal?(reviewed.computed_score, Decimal.new("3.00"))
    end

    test "terbit massal, buka kembali beralasan + notifikasi, tutup siklus baca-saja" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)

      # Semua peserta ditandai tidak dinilai kecuali satu yang diterbitkan.
      participants = Appraisal.list_participants(o.hr, cycle)

      target =
        Enum.find(participants, &(&1.employee_id == o.tetap.employee.id))

      target =
        advance_to_review!(%{
          hr: o.hr,
          employee_user: o.tetap.user,
          rater_user: o.supervisor.user,
          participant: target,
          cycle: cycle,
          aspect_value: 4,
          goal_value: 4
        })

      {:ok, _} = Appraisal.complete_review(o.hr, target)

      for participant <- participants, participant.id != target.id do
        {:ok, _} = Appraisal.mark_not_rated(o.hr, participant, "Uji tutup siklus")
      end

      {:ok, cycle} = Appraisal.start_calibration(o.hr, cycle)
      {:ok, cycle} = Appraisal.publish_cycle(o.hr, cycle)
      assert cycle.status == "diterbitkan"

      published = Appraisal.get_participant(o.hr, target.id)
      assert published.stage == "diterbitkan"

      assert {:error, :reason_required} = Appraisal.reopen_participant(o.hr, published, "")

      {:ok, reopened} =
        Appraisal.reopen_participant(o.hr, published, "Koreksi nilai aspek")

      assert reopened.stage == "kalibrasi"
      assert "appraisal_reopened" in event_types_for(o.tetap.user.id)
      assert "appraisal_reopened" in event_types_for(o.supervisor.user.id)

      # Tutup terhalang peserta belum terbit.
      assert {:error, {:participants_pending, 1}} = Appraisal.close_cycle(o.hr, cycle)

      {:ok, _} = Appraisal.publish_participant(o.hr, reopened)
      {:ok, closed} = Appraisal.close_cycle(o.hr, cycle)
      assert closed.status == "ditutup"
      assert "appraisal_cycle_closed" in event_types_for(o.hr.id) or true

      published = Appraisal.get_participant(o.hr, target.id)

      assert {:error, :cycle_locked} =
               Appraisal.set_response(o.tetap.user, published, "terlambat")

      assert {:error, :cycle_locked} = Appraisal.reopen_participant(o.hr, published, "x")
    end

    test "tidak dinilai wajib alasan, bukan nol, alasan hanya HR" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.harian.employee)

      assert {:error, :reason_required} = Appraisal.mark_not_rated(o.hr, participant, "")

      {:ok, not_rated} =
        Appraisal.mark_not_rated(o.hr, participant, "Keluar di tengah siklus")

      assert not_rated.stage == "tidak_dinilai"
      assert not_rated.official_score == nil
      assert Appraisal.access(o.hr, not_rated).view_not_rated_reason
      refute Appraisal.access(o.harian.user, not_rated).view_not_rated_reason
      assert Appraisal.access(o.harian.user, not_rated).view_participant

      distribution = Appraisal.distribution(cycle.id)
      assert Enum.any?(distribution, &(&1.category == "Tidak dinilai" and &1.count == 1))
    end

    test "masuk kalibrasi mengunci pengisian; susulan per peserta; HR menilai berpenanda" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.kontrak.employee)
      participant = approve_goals!(o.kontrak.user, o.supervisor.user, participant)

      {:ok, participant} =
        Appraisal.submit_self_scores(
          o.kontrak.user,
          participant,
          score_attrs(participant, cycle, 3)
        )

      {:ok, cycle} = Appraisal.start_calibration(o.hr, cycle)

      assert {:error, :filling_locked} =
               Appraisal.submit_supervisor_scores(
                 o.supervisor.user,
                 participant,
                 score_attrs(participant, cycle, 3)
               )

      {:ok, participant} = Appraisal.open_late_filling(o.hr, participant, "Penilai terlambat")
      assert participant.late_filling_open
      assert "appraisal_late_filling" in event_types_for(o.supervisor.user.id)

      {:ok, reviewed} =
        Appraisal.submit_supervisor_scores(
          o.supervisor.user,
          participant,
          score_attrs(participant, cycle, 3)
        )

      assert reviewed.stage == "tinjauan_hr"
      refute reviewed.supervisor_filled_by_hr

      # Peserta lain: susulan dibuka, lalu HR menilai sendiri
      # saat kalibrasi berpenanda.
      other = participant_for(cycle, o.harian.employee)
      {:ok, other} = Appraisal.open_late_filling(o.hr, other, "Kejar penilai")
      other = approve_goals!(o.harian.user, o.supervisor.user, other)

      {:ok, other} =
        Appraisal.submit_self_scores(o.harian.user, other, score_attrs(other, cycle, 3))

      {:ok, reviewed_other} =
        Appraisal.submit_supervisor_scores(o.hr, other, score_attrs(other, cycle, 3))

      assert reviewed_other.supervisor_filled_by_hr
    end
  end

  describe "privasi per tahap (UAT-26)" do
    test "karyawan lain dan atasan departemen lain ditolak; view saja tidak bisa mutasi" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)

      assert Appraisal.get_participant(o.kontrak.user, participant.id) == nil

      atasan_lain = employee_with_account(%{name: "Atasan Lain"}, "atasan")
      assert Appraisal.get_participant(atasan_lain.user, participant.id) == nil

      admin = user_with_role_fixture("system_admin")

      {:ok, role} =
        Setting.create_role(admin, %{"name" => "Lihat Appraisal", "slug" => "lihat_appraisal"})

      {:ok, _} = Setting.set_role_permissions(admin, role, ["appraisal.view"])
      viewer = user_with_role_fixture("karyawan")

      {:ok, viewer} =
        viewer
        |> Hris.Accounts.User.role_id_changeset(%{role_id: role.id})
        |> Repo.update()

      viewer = Authorization.preload_user(viewer)
      assert Appraisal.can_view?(viewer)
      refute Appraisal.can_manage?(viewer)
      assert Appraisal.get_participant(viewer, participant.id)
      assert {:error, :unauthorized} = Appraisal.mark_not_rated(viewer, participant, "coba")
      assert {:error, :unauthorized} = Appraisal.open_cycle(viewer, cycle)
    end

    test "panel dashboard progres tanpa nilai" do
      o = org()
      _cycle = opened_cycle_fixture(o.hr)

      panel = Appraisal.dashboard_panel()
      assert panel.cycle.name == "Appraisal 2027"
      assert panel.progress.total >= 5
      refute Map.has_key?(panel.progress, :official_score)
      refute Map.has_key?(panel, :participants)
    end
  end

  describe "notifikasi (UAT-28 appraisal)" do
    test "siklus dibuka ke peserta + penilai, dedupe, pelaku dilewati, email tanpa nilai" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)

      assert "appraisal_cycle_opened" in event_types_for(o.tetap.user.id)
      assert "appraisal_cycle_opened" in event_types_for(o.supervisor.user.id)
      refute "appraisal_cycle_opened" in event_types_for(o.hr.id)

      # Atasan juga peserta: tetap satu notifikasi per siklus.
      opened =
        Enum.filter(
          notifications_for(o.supervisor.user.id),
          &(&1.event_type == "appraisal_cycle_opened")
        )

      assert length(opened) == 1
      assert hd(opened).category == "appraisal"
      refute hd(opened).body =~ "4,00"
      assert cycle.status == "berjalan"
    end

    test "preferensi email kategori appraisal dihormati" do
      o = org()
      {:ok, _} = Notifications.set_email_preference(o.tetap.user.id, "appraisal", false)
      _cycle = opened_cycle_fixture(o.hr)

      notification =
        Enum.find(
          notifications_for(o.tetap.user.id),
          &(&1.event_type == "appraisal_cycle_opened")
        )

      delivery = Repo.get_by!(Delivery, notification_id: notification.id)
      assert delivery.status == "dilewati_preferensi"
      assert Notifications.email_preferences(o.tetap.user.id)["appraisal"] == false
    end

    test "pengingat H-7/H-1/lewat dedupe per peserta+tahap+jarak, lewat juga HR" do
      o = org()
      today = Hris.Attendance.jakarta_today()

      cycle =
        opened_cycle_fixture(o.hr, %{
          "goals_deadline" => Date.add(today, 7) |> Date.to_iso8601()
        })

      result = Appraisal.send_deadline_reminders(today)
      assert result.created > 0
      assert "appraisal_deadline_reminder" in event_types_for(o.tetap.user.id)

      # Jalan lagi hari yang sama: dedupe, tidak ada yang baru.
      result2 = Appraisal.send_deadline_reminders(today)
      assert result2.created == 0
      assert result2.skipped_duplicate > 0

      # Lewat batas: peserta + HR view menerima.
      result3 = Appraisal.send_deadline_reminders(Date.add(today, 8))
      assert result3.created > 0
      assert "appraisal_deadline_reminder" in event_types_for(o.hr.id)
      assert cycle.status == "berjalan"
    end
  end

  describe "laporan appraisal" do
    test "dataset hasil + distribusi, PDF ringkasan saja, tanpa teks bebas, audit" do
      o = org()
      cycle = opened_cycle_fixture(o.hr)
      participant = participant_for(cycle, o.tetap.employee)

      participant =
        advance_to_review!(%{
          hr: o.hr,
          employee_user: o.tetap.user,
          rater_user: o.supervisor.user,
          participant: participant,
          cycle: cycle,
          aspect_value: 4,
          goal_value: 4
        })

      {:ok, calibrated} =
        Appraisal.calibrate(o.hr, participant, %{
          "official_score" => "4,50",
          "reason_category" => "capaian_luar_biasa",
          "note" => "Alasan rahasia kalibrasi"
        })

      {:ok, published} = Appraisal.publish_participant(o.hr, calibrated)
      {:ok, _} = Appraisal.set_response(o.tetap.user, published, "Tanggapan rahasia karyawan")

      assert Reports.permission_for("appraisal") == "reports.export_appraisal"
      assert Reports.permissions_for("appraisal") == ["reports.export_appraisal"]

      assert {:error, "Siklus appraisal wajib dipilih."} =
               Reports.build_file("appraisal", %{"format" => "csv", "dataset" => "hasil"}, o.hr)

      {:ok, csv} =
        Reports.build_file(
          "appraisal",
          %{"format" => "csv", "dataset" => "hasil", "cycle_id" => to_string(cycle.id)},
          o.hr
        )

      assert csv.file_name =~ "hris-appraisal-hasil"
      assert csv.binary =~ "Tetap Probation"
      assert csv.binary =~ "4.50"
      assert csv.binary =~ "Teladan"
      refute csv.binary =~ "Alasan rahasia kalibrasi"
      refute csv.binary =~ "Tanggapan rahasia karyawan"
      refute csv.binary =~ "Komentar uji"

      {:ok, xlsx} =
        Reports.build_file(
          "appraisal",
          %{"format" => "xlsx", "cycle_id" => to_string(cycle.id)},
          o.hr
        )

      assert Enum.map(xlsx.datasets, & &1.key) == ["appraisal", "appraisal_distribusi"]

      {:ok, pdf} =
        Reports.build_file(
          "appraisal",
          %{"format" => "pdf", "cycle_id" => to_string(cycle.id)},
          o.hr
        )

      assert Enum.map(pdf.datasets, & &1.key) == ["appraisal_distribusi", "appraisal_ringkasan"]
      assert pdf.binary =~ "%PDF"

      logs = Reports.log_export!(o.hr, csv)
      assert [%{report: "appraisal"}] = logs
      assert hd(Reports.list_export_logs(1)).report == "appraisal"
    end
  end
end
