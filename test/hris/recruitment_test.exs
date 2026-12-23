defmodule Hris.RecruitmentTest do
  @moduledoc """
  Sprint 14 FR-12 rekrutmen: lowongan, lamaran publik/manual,
  duplikat, pipeline, interview, tes, offer nominal, konversi
  UAT-23, retensi, notifikasi, laporan, migrasi permission.
  UAT-24 (privasi) dipetakan di sini + LiveView/controller test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.DocumentsFixtures
  import Hris.EmployeesFixtures
  import Hris.RecruitmentFixtures

  alias Hris.Attendance.Storage
  alias Hris.{Authorization, Documents, Recruitment, Repo, Roles, Setting}
  alias Hris.Notifications.Notification
  alias Hris.Recruitment.{Applicant, ApplicantEmailDelivery, Application}

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  describe "permission baru (Sprint 14)" do
    test "26 permission, HR + System Admin bawaan dapat recruitment.view/manage, lain tidak" do
      assert length(Authorization.permission_keys()) == 33
      assert "recruitment.view" in Authorization.permission_keys()
      assert "recruitment.manage" in Authorization.permission_keys()

      hr = hr_user()
      assert Authorization.can?(hr, "recruitment.view")
      assert Authorization.can?(hr, "recruitment.manage")

      admin = user_with_role_fixture("system_admin")
      assert Authorization.can?(admin, "recruitment.view")
      assert Authorization.can?(admin, "recruitment.manage")

      refute Authorization.can?(user_with_role_fixture("atasan"), "recruitment.view")
      refute Authorization.can?(user_with_role_fixture("karyawan"), "recruitment.manage")
    end

    test "migrasi menyisipkan permission ke role HR lama, custom tidak berubah, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()

      {:ok, custom} =
        Setting.create_role(admin, %{"name" => "Lihat Saja Rek", "slug" => "lihat_saja_rek"})

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      migration = Hris.Repo.Migrations.CreateRecruitment

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261221180000_create_recruitment.exs",
          File.cwd!()
        )
      end

      run_migration = fn direction, operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_221_180_000,
          migration,
          direction,
          operation,
          operation,
          log: false
        )
      end

      run_migration.(:forward, :down)

      perms = fn slug ->
        slug |> Roles.get_role_by_slug!() |> Map.fetch!(:permissions) |> Enum.map(& &1.permission)
      end

      refute "recruitment.view" in perms.("hr")

      run_migration.(:forward, :up)

      assert "recruitment.view" in perms.("hr")
      assert "recruitment.manage" in perms.("hr")
      assert "recruitment.view" in perms.("system_admin")
      assert "recruitment.manage" in perms.("system_admin")
      assert perms.("lihat_saja_rek") == ["attendance.view"]
      refute "recruitment.view" in perms.("atasan")
      refute "recruitment.view" in perms.("karyawan")
    end
  end

  describe "lowongan CRUD + status" do
    test "draf tidak tampil publik, dibuka tampil, ditutup/selesai berhenti, selesai tidak bisa dibuka" do
      hr = hr_user()
      opening = opening_fixture(hr)

      assert opening.status == "draf"
      assert Recruitment.list_public_openings() == []
      assert Recruitment.get_public_opening(opening.id) == nil

      {:ok, opened} = Recruitment.transition_opening(hr, opening, "dibuka")
      assert [%{id: id}] = Recruitment.list_public_openings()
      assert id == opening.id
      assert Recruitment.get_public_opening(opening.id).title == opening.title

      {:ok, closed} = Recruitment.transition_opening(hr, opened, "ditutup")
      assert Recruitment.list_public_openings() == []

      assert {:error, :opening_closed} =
               Recruitment.apply_public(opening.id, applicant_attrs(), cv_file())

      {:ok, reopened} = Recruitment.transition_opening(hr, closed, "dibuka")
      {:ok, finished} = Recruitment.transition_opening(hr, reopened, "selesai")

      assert {:error, :invalid_opening_transition} =
               Recruitment.transition_opening(hr, finished, "dibuka")

      assert {:error, :opening_finished} =
               Recruitment.update_opening(hr, finished, %{"title" => "Baru"})
    end

    test "lewat tanggal tutup berhenti publik walau status dibuka" do
      hr = hr_user()
      today = Hris.Attendance.jakarta_today()

      opening =
        opened_opening_fixture(hr, %{
          "opens_on" => Date.add(today, -10),
          "closes_on" => Date.add(today, -1)
        })

      assert Recruitment.past_close_date?(opening, today)
      refute Recruitment.public_open?(opening, today)
      assert Recruitment.list_public_openings(today) == []
      assert Recruitment.get_public_opening(opening.id, today) == nil
    end

    test "hanya manage yang CRUD; hapus draf tanpa lamaran saja" do
      hr = hr_user()
      viewer = user_with_permissions_fixture(["recruitment.view"])
      opening = opening_fixture(hr)

      assert {:error, :unauthorized} =
               Recruitment.create_opening(viewer, %{"title" => "X", "headcount" => 1})

      assert {:error, :unauthorized} =
               Recruitment.transition_opening(viewer, opening, "dibuka")

      assert {:ok, _deleted} = Recruitment.delete_opening(hr, opening)

      opened = opened_opening_fixture(hr)
      _application = application_fixture(opened)
      assert {:error, :opening_not_draft} = Recruitment.delete_opening(hr, opened)
    end

    test "validasi judul/headcount/tanggal" do
      hr = hr_user()

      assert {:error, %Ecto.Changeset{}} =
               Recruitment.create_opening(hr, %{"title" => "", "headcount" => 0})

      assert {:error, %Ecto.Changeset{}} =
               Recruitment.create_opening(hr, %{
                 "title" => "Operator",
                 "headcount" => 1,
                 "opens_on" => "2026-12-20",
                 "closes_on" => "2026-12-19"
               })
    end
  end

  describe "lamaran publik" do
    test "berhasil: sumber halaman_publik, consent tercatat, CV tersimpan, notifikasi HR, email pelamar tertunda prasyarat" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)

      assert {:ok, application} =
               Recruitment.apply_public(
                 opening.id,
                 applicant_attrs(%{"email" => "  Sari@Contoh.ID "}),
                 cv_file()
               )

      assert application.stage == "lamar"
      assert application.source == "halaman_publik"
      assert application.consent_source == "publik"
      assert application.consent_at
      assert application.consent_text_version == Recruitment.consent_text_version()
      assert application.applicant.email == "sari@contoh.id"
      assert application.cv_storage_key =~ "recruitment/cv/#{application.applicant_id}/"
      assert {:ok, _binary, "application/pdf"} = Storage.fetch(application.cv_storage_key)

      assert [%Notification{category: "rekrutmen"}] = notifications_for(hr.id)

      assert [%ApplicantEmailDelivery{status: "menunggu"}] =
               Repo.all(ApplicantEmailDelivery)

      assert_enqueued(
        worker: Hris.Recruitment.Workers.ApplicantEmail,
        queue: :notifications
      )
    end

    test "tanpa consent dan CV tidak valid ditolak, tidak ada data tersimpan" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)

      assert {:error, :consent_required} =
               Recruitment.apply_public(
                 opening.id,
                 applicant_attrs(%{"consent" => ""}),
                 cv_file()
               )

      fake = %{binary: "bukan pdf", content_type: "application/pdf", filename: "cv.pdf"}

      assert {:error, :document_content_mismatch} =
               Recruitment.apply_public(opening.id, applicant_attrs(), fake)

      assert {:error, :document_file_required} =
               Recruitment.apply_public(opening.id, applicant_attrs(), nil)

      too_large = %{
        binary: "%PDF-" <> :binary.copy("a", Hris.Documents.max_bytes()),
        content_type: "application/pdf",
        filename: "cv.pdf"
      }

      assert {:error, :document_too_large} =
               Recruitment.apply_public(opening.id, applicant_attrs(), too_large)

      assert Repo.aggregate(Application, :count) == 0
      assert Repo.aggregate(Applicant, :count) == 0
    end

    test "duplikat aktif ditolak; setelah ditolak bisa melamar lagi; identitas dipakai ulang" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      attrs = applicant_attrs(%{"name" => "Budi Pelamar"})

      {:ok, application} = Recruitment.apply_public(opening.id, attrs, cv_file())

      assert {:error, :duplicate_application} =
               Recruitment.apply_public(opening.id, attrs, cv_file())

      {:ok, rejected} =
        Recruitment.reject_application(hr, application, "pengalaman_kurang", "kurang")

      assert rejected.stage == "ditolak"

      {:ok, again} =
        Recruitment.apply_public(
          opening.id,
          %{attrs | "name" => "Budi Pelamar Baru", "phone" => "081200001111"},
          cv_file()
        )

      assert again.applicant_id == application.applicant_id
      assert again.applicant.name == "Budi Pelamar Baru"
      assert again.applicant.phone == "081200001111"
      assert Repo.aggregate(Application, :count) == 2
      assert length(Recruitment.other_applications(again)) == 1
    end

    test "partial unique index menolak duplikat aktif di level database" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)

      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%Application{
          job_opening_id: opening.id,
          applicant_id: application.applicant_id,
          stage: "lamar",
          source: "walk_in"
        })
      end
    end
  end

  describe "lamaran manual HR" do
    test "sumber non-publik + pernyataan consent + CV opsional" do
      hr = hr_user()
      opening = opening_fixture(hr)

      assert {:ok, application} =
               Recruitment.apply_manual(
                 hr,
                 opening,
                 applicant_attrs(%{"source" => "walk_in"}),
                 nil
               )

      assert application.source == "walk_in"
      assert application.consent_source == "manual_hr"
      assert application.consent_by_id == hr.id
      assert is_nil(application.cv_storage_key)
      # Pelaku manual tidak dinotifikasi lamaran buatannya sendiri.
      assert notifications_for(hr.id) == []
    end

    test "sumber halaman_publik dan tanpa consent ditolak; viewer tidak bisa" do
      hr = hr_user()
      viewer = user_with_permissions_fixture(["recruitment.view"])
      opening = opened_opening_fixture(hr)

      assert {:error, :invalid_source} =
               Recruitment.apply_manual(
                 hr,
                 opening,
                 applicant_attrs(%{"source" => "halaman_publik"}),
                 nil
               )

      assert {:error, :consent_required} =
               Recruitment.apply_manual(
                 hr,
                 opening,
                 applicant_attrs(%{"source" => "walk_in", "consent" => ""}),
                 nil
               )

      assert {:error, :unauthorized} =
               Recruitment.apply_manual(
                 viewer,
                 opening,
                 applicant_attrs(%{"source" => "walk_in"}),
                 nil
               )
    end
  end

  describe "pipeline" do
    test "maju satu tahap, melompat ditolak, mundur beralasan, diterima hanya lewat offer" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)

      assert {:error, :invalid_stage_transition} =
               Recruitment.move_stage(hr, application, "interview")

      assert {:error, :accepted_via_offer} =
               Recruitment.move_stage(hr, application, "diterima")

      {:ok, screening} = Recruitment.move_stage(hr, application, "screening")
      assert {:error, :note_required} = Recruitment.move_stage(hr, screening, "lamar")

      {:ok, back} = Recruitment.move_stage(hr, screening, "lamar", "berkas belum lengkap")
      assert back.stage == "lamar"

      history = Recruitment.get_application(application.id, hr).stage_history
      assert length(history) == 3
    end

    test "tolak berkategori + hidupkan kembali ke tahap terakhir" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "interview"))

      assert {:error, :rejection_category_required} =
               Recruitment.reject_application(hr, application, "asal")

      assert {:error, :note_required} =
               Recruitment.reject_application(hr, application, "lainnya", "")

      {:ok, rejected} =
        Recruitment.reject_application(hr, application, "tidak_hadir", "tidak datang")

      assert rejected.rejection_category == "tidak_hadir"
      assert {:error, :already_rejected} = Recruitment.reject_application(hr, rejected, "spam")

      {:ok, revived} = Recruitment.revive_application(hr, rejected, "ternyata hadir")
      assert revived.stage == "interview"
      assert is_nil(revived.rejection_category)
    end

    test "lowongan selesai: semua aksi tahap ditolak" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)
      {:ok, _finished} = Recruitment.transition_opening(hr, opening, "selesai")

      assert {:error, :opening_finished} =
               Recruitment.move_stage(hr, application, "screening")

      assert {:error, :opening_finished} =
               Recruitment.reject_application(hr, application, "spam")
    end

    test "viewer baca-saja: tidak bisa pindah tahap/tolak/offer" do
      hr = hr_user()
      viewer = user_with_permissions_fixture(["recruitment.view"])
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)

      assert {:error, :unauthorized} =
               Recruitment.move_stage(viewer, application, "screening")

      assert {:error, :unauthorized} =
               Recruitment.reject_application(viewer, application, "spam")

      assert Recruitment.can_view_cv?(viewer, application)
    end
  end

  describe "interview + tes" do
    test "jadwal, catatan sendiri saja, interviewer tanpa izin hanya tugasnya" do
      hr = hr_user()
      interviewer = user_with_role_fixture("atasan")
      other = user_with_role_fixture("karyawan")
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "interview"))

      {:ok, interview} =
        Recruitment.schedule_interview(hr, application, %{
          "interviewer_id" => interviewer.id,
          "scheduled_at" => "2026-12-23T10:00",
          "place" => "Ruang HR"
        })

      assert [%{id: id}] = Recruitment.list_my_interviews(interviewer)
      assert id == interview.id
      assert Recruitment.list_my_interviews(other) == []
      assert Recruitment.can_view_cv?(interviewer, application)
      refute Recruitment.can_view_cv?(other, application)

      assert [%Notification{category: "rekrutmen"}] = notifications_for(interviewer.id)

      assert {:error, :unauthorized} =
               Recruitment.submit_interview_note(other, interview, %{
                 "recommendation" => "lanjut",
                 "note" => "bagus"
               })

      {:ok, noted} =
        Recruitment.submit_interview_note(interviewer, interview, %{
          "recommendation" => "lanjut",
          "note" => "Komunikasi baik."
        })

      assert noted.status == "selesai"
      assert noted.submitted_at

      assert {:error, :note_already_submitted} =
               Recruitment.submit_interview_note(hr, noted, %{
                 "recommendation" => "ragu",
                 "note" => "ubah"
               })
    end

    test "menjadwalkan diri sendiri tidak menotifikasi pelaku" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)

      {:ok, _interview} =
        Recruitment.schedule_interview(hr, application, %{
          "interviewer_id" => hr.id,
          "scheduled_at" => "2026-12-23T10:00",
          "place" => "Ruang HR"
        })

      refute Enum.any?(
               notifications_for(hr.id),
               &(&1.event_type == "recruitment_interview_scheduled")
             )
    end

    test "skor tes hanya tahap Tes, 0-100" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)

      assert {:error, :not_in_test_stage} =
               Recruitment.record_test(hr, application, %{"kind" => "tertulis", "score" => 80})

      application = advance_to(hr, application, "tes")

      assert {:error, %Ecto.Changeset{}} =
               Recruitment.record_test(hr, application, %{"kind" => "tertulis", "score" => 101})

      assert {:ok, test} =
               Recruitment.record_test(hr, application, %{
                 "kind" => "tertulis",
                 "score" => 85,
                 "result_note" => "baik"
               })

      assert test.score == 85
    end
  end

  describe "offer" do
    test "nominal hanya manage: query view tidak membawa nominal; offer baru menggantikan" do
      hr = hr_user()
      viewer = user_with_permissions_fixture(["recruitment.view"])
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(hr, application, %{
          "employment_status" => "tetap",
          "start_on" => "2027-01-05",
          "valid_until" => "2026-12-31",
          "offered_salary" => 5_500_000
        })

      assert offer.offered_salary == 5_500_000

      for_viewer = Recruitment.get_application(application.id, viewer)
      assert [%{offered_salary: nil}] = for_viewer.offers

      for_hr = Recruitment.get_application(application.id, hr)
      assert [%{offered_salary: 5_500_000}] = for_hr.offers

      {:ok, second} =
        Recruitment.create_offer(hr, application, %{
          "employment_status" => "tetap",
          "offered_salary" => 6_000_000
        })

      offers = Recruitment.get_application(application.id, hr).offers
      assert Enum.find(offers, &(&1.id == offer.id)).status == "digantikan"
      assert Enum.find(offers, &(&1.id == second.id)).status == "diajukan"
    end

    test "offer diterima memindah ke Diterima; ditolak tetap Offer; kedaluwarsa worker" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(hr, application, %{
          "employment_status" => "kontrak",
          "valid_until" => "2026-12-20"
        })

      assert Recruitment.expire_offers(~D[2026-12-21]) == 1
      expired = Recruitment.get_application(application.id, hr).offers |> hd()
      assert expired.status == "kedaluwarsa"

      {:ok, offer2} =
        Recruitment.create_offer(hr, application, %{"employment_status" => "kontrak"})

      {:ok, still} = Recruitment.decide_offer(hr, offer2, "ditolak")
      assert still.stage == "offer"

      {:ok, offer3} =
        Recruitment.create_offer(hr, still, %{"employment_status" => "kontrak"})

      {:ok, accepted} = Recruitment.decide_offer(hr, offer3, "diterima")
      assert accepted.stage == "diterima"
      _ = offer
    end
  end

  describe "konversi UAT-23" do
    test "ujung ke ujung: lamar -> pipeline -> offer -> karyawan + dokumen CV, sekali saja" do
      hr = hr_user()
      department = department_fixture()
      position = position_fixture()

      opening =
        opened_opening_fixture(hr, %{
          "department_id" => department.id,
          "position_id" => position.id
        })

      application =
        application_fixture(opening, %{"name" => "Sari Calon"})
        |> then(&advance_to(hr, &1, "interview"))

      interviewer = user_with_role_fixture("atasan")

      {:ok, interview} =
        Recruitment.schedule_interview(hr, application, %{
          "interviewer_id" => interviewer.id,
          "scheduled_at" => "2026-12-23T10:00",
          "place" => "Ruang HR"
        })

      {:ok, _noted} =
        Recruitment.submit_interview_note(interviewer, interview, %{
          "recommendation" => "lanjut",
          "note" => "Siap kerja shift."
        })

      application = advance_to(hr, application, "tes")

      {:ok, _test} =
        Recruitment.record_test(hr, application, %{"kind" => "tertulis", "score" => 90})

      application = advance_to(hr, application, "offer")

      {:ok, offer} =
        Recruitment.create_offer(hr, application, %{
          "department_id" => department.id,
          "position_id" => position.id,
          "employment_status" => "tetap",
          "start_on" => "2027-01-05",
          "offered_salary" => 5_500_000
        })

      {:ok, accepted} = Recruitment.decide_offer(hr, offer, "diterima")

      assert {:ok, %{employee: employee, application: converted}} =
               Recruitment.convert_to_employee(hr, accepted, %{
                 "employee_code" => "EMP-REK-1"
               })

      assert employee.name == "Sari Calon"
      assert employee.status == "tetap"
      assert employee.hire_date == ~D[2027-01-05]
      # Probation Tetap +3 bulan kalender.
      assert employee.probation_until == ~D[2027-04-05]
      assert employee.department_id == department.id
      assert converted.converted_employee_id == employee.id
      assert converted.converted_at

      documents = Documents.list_for_employee(employee.id)
      assert [%{kind: "lainnya", title: "CV lamaran"} = document] = documents
      assert document.storage_key != application.cv_storage_key
      assert {:ok, _binary, "application/pdf"} = Storage.fetch(document.storage_key)
      # CV pelamar asli tetap ada (salinan terpisah).
      assert {:ok, _binary, _ct} = Storage.fetch(application.cv_storage_key)

      assert {:error, :already_converted} =
               Recruitment.convert_to_employee(hr, converted, %{
                 "employee_code" => "EMP-REK-2"
               })

      history = Recruitment.get_application(application.id, hr).stage_history
      assert Enum.any?(history, &(&1.note && &1.note =~ "Dikonversi jadi karyawan EMP-REK-1"))
    end

    test "kontrak: contract_until +1 tahun kalender, tanpa probation" do
      hr = hr_user()
      opening = opened_opening_fixture(hr, %{"employment_status" => "kontrak"})
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(hr, application, %{
          "employment_status" => "kontrak",
          "start_on" => "2027-01-31"
        })

      {:ok, accepted} = Recruitment.decide_offer(hr, offer, "diterima")

      {:ok, %{employee: employee}} =
        Recruitment.convert_to_employee(hr, accepted, %{"employee_code" => "EMP-REK-K"})

      assert employee.contract_until == ~D[2028-01-31]
      assert is_nil(employee.probation_until)
    end

    test "kode karyawan duplikat: transaksi batal, tidak ada karyawan/dokumen baru" do
      hr = hr_user()
      _existing = employee_fixture(%{employee_code: "EMP-SAMA"})
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(hr, application, %{"employment_status" => "tetap"})

      {:ok, accepted} = Recruitment.decide_offer(hr, offer, "diterima")

      assert {:error, %Ecto.Changeset{}} =
               Recruitment.convert_to_employee(hr, accepted, %{
                 "employee_code" => "EMP-SAMA"
               })

      reloaded = Recruitment.get_application(application.id, hr)
      assert is_nil(reloaded.converted_employee_id)
      assert Repo.aggregate(Hris.Documents.EmployeeDocument, :count) == 0
    end
  end

  describe "retensi tombstone" do
    test "hapus pelamar: identitas/CV/catatan hilang, riwayat anonim, email bisa melamar lagi" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      attrs = applicant_attrs(%{"name" => "Hapus Saya"})
      {:ok, application} = Recruitment.apply_public(opening.id, attrs, cv_file())
      cv_key = application.cv_storage_key

      applicant = Recruitment.get_applicant(application.applicant_id)

      assert {:error, :delete_reason_required} =
               Recruitment.delete_applicant(hr, applicant, "")

      assert {:ok, deleted} =
               Recruitment.delete_applicant(hr, applicant, "permintaan pelamar")

      assert deleted.name == "[Pelamar dihapus]"
      refute deleted.email == attrs["email"]
      assert deleted.email =~ "@dihapus.invalid"
      assert is_nil(deleted.phone)
      assert deleted.deleted_at
      assert {:error, _} = Storage.fetch(cv_key)

      reloaded = Recruitment.get_application(application.id, hr)
      assert is_nil(reloaded.cv_storage_key)
      assert reloaded.stage == "lamar"
      assert reloaded.stage_history != []

      assert [%{action: "hapus_pelamar"}] = Recruitment.list_access_logs()

      # Email yang sama melamar lagi sebagai pelamar baru.
      assert {:ok, fresh} = Recruitment.apply_public(opening.id, attrs, cv_file())
      assert fresh.applicant_id != application.applicant_id
    end

    test "pelamar terkonversi tidak bisa dihapus dari rekrutmen" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening) |> then(&advance_to(hr, &1, "offer"))

      {:ok, offer} =
        Recruitment.create_offer(hr, application, %{"employment_status" => "tetap"})

      {:ok, accepted} = Recruitment.decide_offer(hr, offer, "diterima")

      {:ok, _converted} =
        Recruitment.convert_to_employee(hr, accepted, %{"employee_code" => "EMP-REK-H"})

      applicant = Recruitment.get_applicant(application.applicant_id)

      assert {:error, :applicant_converted} =
               Recruitment.delete_applicant(hr, applicant, "coba")
    end
  end

  describe "notifikasi + email pelamar" do
    test "email tanpa isi sensitif; kategori rekrutmen bisa dimatikan per user" do
      hr = hr_user()
      viewer = user_with_permissions_fixture(["recruitment.view"])
      opening = opened_opening_fixture(hr)
      application = application_fixture(opening)

      # Viewer menerima notifikasi lamaran baru kategori rekrutmen.
      assert [%Notification{category: "rekrutmen", body: body}] =
               notifications_for(viewer.id)

      refute body =~ application.applicant.email
      refute body =~ application.applicant.phone

      assert "rekrutmen" in Hris.Notifications.categories()

      assert {:ok, _pref} =
               Hris.Notifications.set_email_preference(viewer.id, "rekrutmen", false)
    end

    test "worker email pelamar: mailer belum aktif -> tertunda_prasyarat; basi >7 hari dilewati" do
      previous = Elixir.Application.get_env(:hris, Hris.Mailer)
      Elixir.Application.put_env(:hris, Hris.Mailer, adapter: Swoosh.Adapters.Logger)
      on_exit(fn -> Elixir.Application.put_env(:hris, Hris.Mailer, previous) end)

      hr = hr_user()
      opening = opened_opening_fixture(hr)
      _application = application_fixture(opening)

      [delivery] = Repo.all(ApplicantEmailDelivery)

      assert :ok =
               perform_job(Hris.Recruitment.Workers.ApplicantEmail, %{
                 "applicant_delivery_id" => delivery.id
               })

      assert Repo.get!(ApplicantEmailDelivery, delivery.id).status == "tertunda_prasyarat"

      stale =
        delivery
        |> Ecto.Changeset.change(%{
          status: "menunggu",
          inserted_at: DateTime.add(Hris.Attendance.utc_now(), -8 * 86_400, :second)
        })
        |> Repo.update!()

      assert :ok =
               perform_job(Hris.Recruitment.Workers.ApplicantEmail, %{
                 "applicant_delivery_id" => stale.id
               })

      assert Repo.get!(ApplicantEmailDelivery, delivery.id).status == "dilewati_basi"
    end
  end

  describe "panel dashboard + laporan" do
    test "panel menghitung lowongan dibuka dan lamaran basi" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)
      _application = application_fixture(opening)

      panel = Recruitment.dashboard_panel()
      assert panel.open_openings == 1
      assert panel.stale_lamar == 0
      assert panel.overdue_interviews == 0
      assert panel.expired_offers == 0
    end

    test "laporan rekrutmen tanpa kontak/nominal/catatan" do
      hr = hr_user()
      opening = opened_opening_fixture(hr)

      application =
        application_fixture(opening, %{"name" => "Laporan Uji"})
        |> then(&advance_to(hr, &1, "offer"))

      {:ok, _offer} =
        Recruitment.create_offer(hr, application, %{
          "employment_status" => "tetap",
          "offered_salary" => 9_999_999
        })

      assert {:ok, built} =
               Hris.Reports.build_file("rekrutmen", %{"format" => "csv"}, hr)

      assert built.report == "rekrutmen"
      assert Hris.Reports.permissions_for("rekrutmen") == ["reports.export", "recruitment.view"]

      flat = inspect(built.datasets) <> built.binary
      assert flat =~ "Laporan Uji"
      refute flat =~ application.applicant.email
      refute flat =~ application.applicant.phone
      refute flat =~ "9999999"
      refute flat =~ "9.999.999"
    end
  end
end
