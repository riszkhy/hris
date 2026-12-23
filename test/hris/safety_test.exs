defmodule Hris.SafetyTest do
  @moduledoc """
  Sprint 21 FR-19 K3 insiden: lapor HP + foto maks 5 validasi
  FR-11, pelapor anonim terhadap atasan tercatat sistem, alur
  baru->triase->investigasi akar masalah->CAPA penanggung jawab+
  tenggat+bukti verifikasi bukan pelaksana->verifikasi->tutup,
  tolak/duplikat beralasan, privasi medis sempit, usulan pelatihan
  ulang, statistik hari tanpa kecelakaan berlabel + tren + rasio
  near-miss, eskalasi netral, permission k3.report/view/manage
  38->41, notifikasi kategori k3 + pengingat, export tanpa
  medis/pelapor + audit. UAT-37/UAT-38 dipetakan di sini +
  LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.EmployeesFixtures
  import Hris.SafetyFixtures

  alias Hris.{Attendance, Authorization, Notifications, Repo, Reports, Roles, Safety}
  alias Hris.Notifications.Notification
  alias Hris.Safety.{Attachment, CorrectiveAction, Report}

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  describe "permission baru (Sprint 21)" do
    test "41 permission, k3.report semua role bawaan, k3.view/manage HR + System Admin" do
      assert length(Authorization.permission_keys()) == 41

      for permission <- ["k3.report", "k3.view", "k3.manage"] do
        assert permission in Authorization.permission_keys()
      end

      Roles.seed_builtin!()

      for slug <- ["system_admin", "hr", "atasan", "karyawan"] do
        assert "k3.report" in Authorization.default_permissions(slug) or
                 slug in ["system_admin", "hr"]
      end

      hr = user_with_role_fixture("hr")
      assert Authorization.can?(hr, "k3.report")
      assert Authorization.can?(hr, "k3.view")
      assert Authorization.can?(hr, "k3.manage")

      karyawan = user_with_role_fixture("karyawan")
      assert Authorization.can?(karyawan, "k3.report")
      refute Authorization.can?(karyawan, "k3.view")
      refute Authorization.can?(karyawan, "k3.manage")

      atasan = user_with_role_fixture("atasan")
      assert Authorization.can?(atasan, "k3.report")
      refute Authorization.can?(atasan, "k3.view")

      assert "k3" in Notifications.categories()
    end

    test "role custom k3.view saja tidak dapat manage/report bawaan" do
      viewer = Hris.DocumentsFixtures.user_with_permissions_fixture(["k3.view"])
      assert Safety.can_view?(viewer)
      refute Safety.can_manage?(viewer)
      refute Safety.can_report?(viewer)
    end
  end

  describe "lapor dari HP" do
    test "karyawan lapor near-miss + foto, HR dikabari netral, atasan tidak lihat pelapor" do
      hr = hr_user()
      department = department_fixture()
      supervisor = employee_with_account(%{department_id: department.id}, "atasan")

      reporter =
        employee_with_account(%{
          department_id: department.id,
          supervisor_id: supervisor.employee.id
        })

      {:ok, report} =
        Safety.create_report(
          reporter.user,
          %{
            "kind" => "near_miss",
            "occurred_at" => Attendance.utc_now(),
            "area" => "Line produksi 2",
            "description" => "Baut guard lepas nyaris mengenai operator."
          },
          [png_file()]
        )

      assert report.status == "baru"
      assert report.reporter_user_id == reporter.user.id
      assert report.department_id == department.id
      assert length(report.attachments) == 1

      # Kabar ke k3.manage, tanpa nama pelapor/uraian.
      assert "k3_report_created" in event_types_for(hr.id)

      for notification <- notifications_for(hr.id) do
        refute notification.body =~ reporter.employee.name
        refute notification.body =~ "Baut guard"
        assert notification.category == "k3"
      end

      # Matriks privasi: atasan ringkasan departemen tanpa pelapor,
      # pelapor ringkasan sendiri, karyawan lain tidak ada akses.
      supervisor_access = Safety.access(supervisor.user, report)
      assert supervisor_access.level == :supervisor_department
      refute supervisor_access.reporter_identity
      refute supervisor_access.victims
      refute supervisor_access.photos
      refute supervisor_access.description

      reporter_access = Safety.access(reporter.user, report)
      assert reporter_access.level == :reporter
      assert reporter_access.description
      refute reporter_access.victims
      refute reporter_access.photos

      other = employee_with_account()
      assert Safety.access(other.user, report).level == :none

      assert Safety.access(hr, report).full
      assert [%Report{id: id}] = Safety.list_my_reports(reporter.user)
      assert id == report.id
      assert [%Report{}] = Safety.list_department_reports(supervisor.user)
    end

    test "tanpa k3.report ditolak, waktu masa depan ditolak, laporan terlambat diterima" do
      viewer = Hris.DocumentsFixtures.user_with_permissions_fixture(["k3.view"])
      reporter = employee_with_account()

      assert {:error, :unauthorized} =
               Safety.create_report(viewer, %{
                 "kind" => "near_miss",
                 "area" => "Area A",
                 "description" => "Uji."
               })

      assert {:error, :occurred_in_future} =
               Safety.create_report(reporter.user, %{
                 "kind" => "near_miss",
                 "occurred_at" => DateTime.add(Attendance.utc_now(), 3_600, :second),
                 "area" => "Area A",
                 "description" => "Uji."
               })

      {:ok, late} =
        Safety.create_report(reporter.user, %{
          "kind" => "kondisi_tidak_aman",
          "occurred_at" => DateTime.add(Attendance.utc_now(), -3 * 86_400, :second),
          "area" => "Gudang",
          "description" => "Tumpukan miring."
        })

      assert Safety.late_hours(late) >= 72
    end

    test "foto maks 5 + validasi magic bytes FR-11" do
      reporter = employee_with_account()
      attrs = %{"kind" => "near_miss", "area" => "Area B", "description" => "Uji foto."}

      assert {:error, :too_many_photos} =
               Safety.create_report(reporter.user, attrs, List.duplicate(png_file(), 6))

      assert {:error, :document_content_mismatch} =
               Safety.create_report(reporter.user, attrs, [
                 %{binary: "bukan png", content_type: "image/png", filename: "foto.png"}
               ])

      assert {:error, :document_invalid_type} =
               Safety.create_report(reporter.user, attrs, [
                 %{binary: "isi", content_type: "text/plain", filename: "foto.txt"}
               ])

      assert Repo.aggregate(Report, :count) == 0
      assert Repo.aggregate(Attachment, :count) == 0
    end

    test "anti duplikat lunak area+jenis 2 jam, tetap boleh simpan" do
      reporter = employee_with_account()

      report =
        report_fixture(reporter.user, %{"area" => "Area Duplikat", "kind" => "near_miss"})

      duplicates =
        Safety.possible_duplicates(%{"area" => "area duplikat", "kind" => "near_miss"})

      assert [%{id: id}] = duplicates
      assert id == report.id
      assert Safety.possible_duplicates(%{"area" => "Area Lain", "kind" => "near_miss"}) == []

      assert {:ok, _second} =
               Safety.create_report(reporter.user, %{
                 "kind" => "near_miss",
                 "area" => "Area Duplikat",
                 "description" => "Kejadian kedua berbeda."
               })
    end

    test "rate limit 10 laporan/jam/akun dengan pesan jelas" do
      reporter = employee_with_account()
      Application.put_env(:hris, Hris.RateLimiter, enabled: true)
      Hris.RateLimiter.reset_all()

      on_exit(fn ->
        Application.put_env(:hris, Hris.RateLimiter, enabled: false)
        Hris.RateLimiter.reset_all()
      end)

      for i <- 1..10 do
        assert {:ok, _} =
                 Safety.create_report(reporter.user, %{
                   "kind" => "near_miss",
                   "area" => "Area #{i}",
                   "description" => "Uji rate limit."
                 })
      end

      assert {:error, :rate_limited} =
               Safety.create_report(reporter.user, %{
                 "kind" => "near_miss",
                 "area" => "Area 11",
                 "description" => "Uji rate limit."
               })
    end

    test "HR melaporkan atas nama kejadian, nama pelapor lapangan tercatat" do
      hr = hr_user()

      {:ok, report} =
        Safety.create_report(hr, %{
          "kind" => "kondisi_tidak_aman",
          "area" => "Area C",
          "description" => "Kabel terkelupas.",
          "field_reporter_name" => "Budi Lapangan"
        })

      assert report.field_reporter_name == "Budi Lapangan"
      assert report.reporter_user_id == hr.id
    end
  end

  describe "UAT-37 lapor -> tutup" do
    test "near-miss potensial berat: eskalasi netral, investigasi mesin, CAPA verifikasi pihak lain, tutup" do
      hr = hr_user()
      viewer = Hris.DocumentsFixtures.user_with_permissions_fixture(["k3.view"])
      reporter = employee_with_account()
      assignee = employee_with_account()

      report =
        report_fixture(reporter.user, %{"kind" => "near_miss", "area" => "Mesin press"}, [
          png_file()
        ])

      {:ok, report} =
        Safety.triage(hr, report, %{
          "severity" => "potensial_berat",
          "investigator_user_id" => hr.id
        })

      assert report.status == "triase"
      assert report.investigation_due_on == Date.add(Attendance.jakarta_today(), 7)

      # Eskalasi ke k3.view + k3.manage, isi netral.
      assert "k3_escalation" in event_types_for(viewer.id)
      assert "k3_report_triaged" in event_types_for(reporter.user.id)

      for notification <- notifications_for(viewer.id) do
        refute notification.body =~ reporter.employee.name
        refute notification.email_body =~ reporter.employee.name
      end

      # Potensial berat wajib investigasi, jalur cepat ditolak.
      assert {:error, :investigation_required} =
               Safety.fast_track(hr, report, "langsung saja")

      {:ok, report} = Safety.start_investigation(hr, report)
      assert report.status == "investigasi"

      {:ok, report} =
        Safety.save_investigation(
          hr,
          report,
          %{
            "chronology" => "Guard terlepas saat operasi.",
            "root_causes" => ["mesin_alat", "metode_prosedur"],
            "primary_root_cause" => "mesin_alat",
            "conclusion" => "Guard aus, inspeksi kurang."
          },
          complete: true
        )

      assert report.status == "tindakan_korektif"
      assert report.investigation.primary_root_cause == "mesin_alat"

      capa = capa_fixture(hr, report, assignee.employee)
      assert "k3_capa_assigned" in event_types_for(assignee.user.id)
      assert [%CorrectiveAction{id: capa_id}] = Safety.list_my_capas(assignee.user)
      assert capa_id == capa.id

      # Tutup sebelum verifikasi ditolak.
      assert {:error, :invalid_status} = Safety.close_report(hr, Safety.get_report(report.id))

      {:ok, report} =
        Safety.complete_capa(assignee.user, capa, "Guard diganti baru.", [png_file("bukti.png")])

      assert report.status == "verifikasi"
      capa = hd(report.corrective_actions)
      assert capa.status == "selesai_menunggu_verifikasi"

      # Verifikator = pelaksana ditolak.
      assert {:error, :verifier_is_executor} =
               Safety.verify_capa(assignee.user, capa, "terima")

      {:ok, report} = Safety.verify_capa(hr, capa, "terima")
      assert hd(report.corrective_actions).status == "terverifikasi"

      {:ok, report} = Safety.close_report(hr, report)
      assert report.status == "ditutup"
      assert report.closed_at
      assert "k3_report_closed" in event_types_for(reporter.user.id)

      # Statistik bertambah, export tanpa pelapor.
      stats = Safety.statistics()
      assert stats.by_kind["near_miss"] == 1
      assert stats.near_miss_ratio.near_miss == 1

      {:ok, file} =
        Reports.build_file("k3", %{"format" => "csv", "dataset" => "daftar"}, hr)

      refute file.binary =~ reporter.employee.name
      refute file.binary =~ "Guard terlepas"
      assert file.binary =~ "Mesin press"
    end

    test "verifikasi ditolak beralasan membuka CAPA lagi + kabar penanggung jawab" do
      hr = hr_user()
      reporter = employee_with_account()
      assignee = employee_with_account()
      report = capa_stage_fixture(hr, reporter.user)
      capa = capa_fixture(hr, report, assignee.employee)

      {:ok, report} = Safety.complete_capa(assignee.user, capa, "Sudah.", [])
      capa = hd(report.corrective_actions)

      assert {:error, :reason_required} = Safety.verify_capa(hr, capa, "tolak", "")

      {:ok, report} = Safety.verify_capa(hr, capa, "tolak", "Bukti belum jelas.")
      capa = hd(report.corrective_actions)
      assert capa.status == "terbuka"
      assert report.status == "tindakan_korektif"
      assert "k3_capa_verification_rejected" in event_types_for(assignee.user.id)
    end

    test "tutup tanpa CAPA ditolak; pernyataan tidak perlu tindakan beralasan bisa tutup" do
      hr = hr_user()
      reporter = employee_with_account()
      report = capa_stage_fixture(hr, reporter.user)

      assert {:error, :reason_required} = Safety.set_no_action(hr, report, "")
      {:ok, report} = Safety.set_no_action(hr, report, "Kondisi sudah normal, risiko hilang.")
      assert report.status == "verifikasi"

      {:ok, report} = Safety.close_report(hr, report)
      assert report.status == "ditutup"

      # Buka kembali beralasan.
      assert {:error, :reason_required} = Safety.reopen_report(hr, report, "")
      {:ok, report} = Safety.reopen_report(hr, report, "Temuan baru.")
      assert report.status == "tindakan_korektif"
      assert is_nil(report.closed_at)
    end

    test "CAPA dibatalkan beralasan, laporan tidak bisa tutup tanpa pengganti/pernyataan" do
      hr = hr_user()
      reporter = employee_with_account()
      assignee = employee_with_account()
      report = capa_stage_fixture(hr, reporter.user)
      capa = capa_fixture(hr, report, assignee.employee)

      assert {:error, :reason_required} = Safety.cancel_capa(hr, capa, "")
      {:ok, report} = Safety.cancel_capa(hr, capa, "Mesin diganti total.")
      assert report.status == "verifikasi"
      assert {:error, :capa_required} = Safety.close_report(hr, report)
    end
  end

  describe "UAT-38 insiden cedera + privasi" do
    test "rincian korban/foto hanya manage+investigator, penanda eksternal, hari tanpa kecelakaan reset" do
      hr = hr_user()
      investigator = employee_with_account()
      viewer = Hris.DocumentsFixtures.user_with_permissions_fixture(["k3.view"])
      department = department_fixture()
      supervisor = employee_with_account(%{department_id: department.id}, "atasan")

      victim =
        employee_with_account(%{
          department_id: department.id,
          supervisor_id: supervisor.employee.id
        })

      reporter = employee_with_account(%{department_id: department.id})

      # Hari tanpa kecelakaan sebelum insiden: belum ada tercatat.
      assert Safety.days_without_injury().days == nil

      report =
        report_fixture(
          reporter.user,
          %{
            "kind" => "insiden_cedera",
            "area" => "Area press",
            "description" => "Tangan terjepit.",
            "has_victim" => true,
            "department_id" => department.id
          },
          [png_file()]
        )

      {:ok, report} =
        Safety.triage(hr, report, %{
          "severity" => "sedang",
          "investigator_user_id" => investigator.user.id,
          "external_report_status" => "perlu_belum"
        })

      assert report.external_report_status == "perlu_belum"
      assert report.external_flagged_at
      assert Safety.days_without_injury().days == 0
      assert Safety.days_without_injury().label == "berdasarkan laporan tercatat"

      {:ok, report} =
        Safety.add_victim(hr, report, %{
          "employee_id" => victim.employee.id,
          "body_part" => "tangan_lengan",
          "first_action" => "rujuk_rs",
          "lost_workdays" => 3
        })

      {:ok, report} =
        Safety.add_person(hr, report, %{
          "employee_id" => reporter.employee.id,
          "role" => "saksi"
        })

      attachment = hd(report.attachments)

      # Investigator full, k3.view ringkasan, atasan ringkasan dept,
      # pelapor lain tidak ada akses foto/rincian.
      assert Safety.access(investigator.user, report).full
      assert Safety.can_view_attachment?(investigator.user, attachment)
      assert Safety.can_view_attachment?(hr, attachment)
      refute Safety.can_view_attachment?(viewer, attachment)
      refute Safety.can_view_attachment?(supervisor.user, attachment)
      refute Safety.can_view_attachment?(reporter.user, attachment)

      viewer_access = Safety.access(viewer, report)
      assert viewer_access.level == :view
      refute viewer_access.victims
      refute viewer_access.reporter_identity
      refute viewer_access.witnesses
      refute viewer_access.description

      supervisor_access = Safety.access(supervisor.user, report)
      assert supervisor_access.summary
      refute supervisor_access.victims

      # Audit akses foto.
      assert {:ok, _log} = Safety.record_attachment_access(hr, attachment, "lihat")

      # Export tanpa korban/pelapor/saksi/bagian tubuh/uraian.
      {:ok, file} = Reports.build_file("k3", %{"format" => "xlsx"}, hr)
      assert file.binary =~ "PK"

      {:ok, csv} = Reports.build_file("k3", %{"format" => "csv", "dataset" => "daftar"}, hr)
      refute csv.binary =~ victim.employee.name
      refute csv.binary =~ reporter.employee.name
      refute csv.binary =~ "Tangan/lengan"
      refute csv.binary =~ "Tangan terjepit"
      assert csv.binary =~ "Area press"

      # Audit unduhan sebelum kirim (controller memanggil log_export!).
      logs = Reports.log_export!(hr, csv)
      assert [%{report: "k3"}] = logs

      # Permission ganda export.
      assert Reports.permissions_for("k3") == ["reports.export", "k3.view"]
    end

    test "duplikat digabung penanda tidak dihapus, tolak beralasan wajib" do
      hr = hr_user()
      reporter = employee_with_account()
      main = report_fixture(reporter.user, %{"area" => "Area Sama"})
      duplicate = report_fixture(reporter.user, %{"area" => "Area Sama"})

      assert {:error, :reason_required} =
               Safety.reject_report(hr, duplicate, %{"duplicate_of_id" => main.id})

      {:ok, rejected} =
        Safety.reject_report(hr, duplicate, %{
          "reason" => "Duplikat laporan utama.",
          "duplicate_of_id" => main.id
        })

      assert rejected.status == "ditolak"
      assert rejected.duplicate_of_id == main.id
      assert Safety.get_report(duplicate.id).status == "ditolak"
      assert "k3_report_rejected" in event_types_for(reporter.user.id)
    end

    test "klasifikasi ulang triase beralasan tercatat, keparahan tidak cocok ditolak" do
      hr = hr_user()
      reporter = employee_with_account()
      report = report_fixture(reporter.user, %{"kind" => "near_miss"})

      assert {:error, :invalid_severity} =
               Safety.triage(hr, report, %{"severity" => "berat"})

      assert {:error, :classification_reason_required} =
               Safety.triage(hr, report, %{
                 "kind" => "insiden_cedera",
                 "severity" => "ringan"
               })

      {:ok, report} =
        Safety.triage(hr, report, %{
          "kind" => "insiden_cedera",
          "severity" => "ringan",
          "classification_change_reason" => "Ternyata ada cedera ringan."
        })

      assert report.kind == "insiden_cedera"
      assert report.classification_changed_from == "near_miss"

      # Ringan boleh jalur cepat.
      {:ok, report} = Safety.fast_track(hr, report, "P3K selesai, guard diperbaiki.")
      assert report.status == "tindakan_korektif"
    end

    test "usulan pelatihan ulang tertandai sesudah karyawan terdaftar sesi K3" do
      hr = hr_user()
      reporter = employee_with_account()
      target = employee_with_account()
      report = capa_stage_fixture(hr, reporter.user)

      catalog = Hris.TrainingFixtures.catalog_fixture(hr)

      other_catalog =
        Hris.TrainingFixtures.catalog_fixture(hr, %{"category" => "teknis_produksi"})

      assert {:error, :catalog_not_k3} =
               Safety.create_training_recommendation(hr, report, %{
                 "catalog_id" => other_catalog.id,
                 "employee_id" => target.employee.id
               })

      {:ok, report} =
        Safety.create_training_recommendation(hr, report, %{
          "catalog_id" => catalog.id,
          "employee_id" => target.employee.id,
          "note" => "Pelatihan ulang K3 mesin press."
        })

      assert [%{status: "diusulkan"}] = report.training_recommendations
      assert Safety.refresh_training_recommendations(report.id) == 0

      session = Hris.TrainingFixtures.session_fixture(hr, %{catalog: catalog})
      _participant = Hris.TrainingFixtures.participant_fixture(hr, session, target.employee)

      assert Safety.refresh_training_recommendations(report.id) == 1
      report = Safety.get_report(report.id)
      assert [%{status: "sudah_ditindaklanjuti"}] = report.training_recommendations
    end

    test "CAPA lewat tenggat muncul panel + pengingat dedupe" do
      hr = hr_user()
      reporter = employee_with_account()
      assignee = employee_with_account()
      report = capa_stage_fixture(hr, reporter.user)

      capa =
        capa_fixture(hr, report, assignee.employee, %{
          "due_on" => Date.add(Attendance.jakarta_today(), -1)
        })

      panel = Safety.dashboard_panel()
      assert panel.overdue_capa == 1

      result = Safety.send_reminders()
      assert result.capa.created >= 1
      assert "k3_reminder" in event_types_for(assignee.user.id)

      # Jalan lagi tidak menggandakan (dedupe bucket).
      before = length(notifications_for(assignee.user.id))
      Safety.send_reminders()
      assert length(notifications_for(assignee.user.id)) == before
      assert capa.status == "terbuka"
    end
  end

  describe "statistik & pengingat" do
    test "tren 12 bulan, rasio near-miss, akar masalah, hari kerja hilang" do
      hr = hr_user()
      reporter = employee_with_account()

      _near_miss = report_fixture(reporter.user, %{"kind" => "near_miss"})
      _near_miss2 = report_fixture(reporter.user, %{"kind" => "near_miss"})

      injury =
        triaged_fixture(hr, reporter.user, %{"kind" => "insiden_cedera", "has_victim" => true})

      victim = employee_with_account()

      {:ok, _report} =
        Safety.add_victim(hr, injury, %{
          "employee_id" => victim.employee.id,
          "lost_workdays" => 5
        })

      stats = Safety.statistics()
      assert length(stats.trend_12_months) == 12
      assert List.last(stats.trend_12_months).total == 3
      assert stats.near_miss_ratio == %{near_miss: 2, incidents: 1, ratio: 2.0}
      assert stats.total_lost_workdays == 5
      assert stats.by_kind["near_miss"] == 2
    end

    test "pengingat triase >24 jam + eksternal menua, dedupe" do
      hr = hr_user()
      reporter = employee_with_account()
      report = report_fixture(reporter.user)

      # Mundurkan inserted_at 2 hari (data uji).
      Repo.update_all(
        from(r in Report, where: r.id == ^report.id),
        set: [inserted_at: DateTime.add(Attendance.utc_now(), -2 * 86_400, :second)]
      )

      result = Safety.send_reminders()
      assert result.triage_overdue.created >= 1
      assert "k3_reminder" in event_types_for(hr.id)

      before = length(notifications_for(hr.id))
      Safety.send_reminders()
      assert length(notifications_for(hr.id)) == before
    end

    test "definisi keparahan bawaan contoh, HR bisa menyunting" do
      hr = hr_user()
      definitions = Safety.list_severity_definitions()
      assert length(definitions) == 6
      assert Enum.all?(definitions, &(&1.definition =~ "Contoh"))

      assert {:ok, _} =
               Safety.update_severity_definition(hr, "berat", "Definisi perusahaan: rawat inap.")

      assert Enum.find(Safety.list_severity_definitions(), &(&1.severity == "berat")).definition =~
               "Definisi perusahaan"

      karyawan = user_with_role_fixture("karyawan")

      assert {:error, :unauthorized} =
               Safety.update_severity_definition(karyawan, "berat", "Ubah.")
    end

    test "transisi ilegal ditolak server-side" do
      hr = hr_user()
      reporter = employee_with_account()
      report = report_fixture(reporter.user)

      assert {:error, :invalid_status} = Safety.start_investigation(hr, report)
      assert {:error, :invalid_status} = Safety.close_report(hr, report)

      assert {:error, :invalid_status} =
               Safety.add_capa(hr, report, %{
                 "description" => "CAPA prematur",
                 "assignee_label" => "Maintenance",
                 "due_on" => Attendance.jakarta_today()
               })

      karyawan = reporter.user

      assert {:error, :unauthorized} =
               Safety.triage(karyawan, report, %{"severity" => "potensial_ringan"})
    end
  end
end
