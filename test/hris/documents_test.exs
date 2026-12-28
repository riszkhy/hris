defmodule Hris.DocumentsTest do
  @moduledoc """
  Sprint 13 FR-11 dokumen karyawan: upload HR saja, jenis/wajib
  OI-18, akses OI-19, versi, hapus beralasan OI-21, validasi
  10 MB + magic bytes OI-22, pengingat P4, migrasi permission.
  UAT-19/UAT-20 dipetakan di sini + controller/LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.DocumentsFixtures
  import Hris.EmployeesFixtures

  alias Hris.Attendance.Storage
  alias Hris.{Authorization, Documents, Employees, Repo, Roles, Setting}
  alias Hris.Documents.{AccessLog, EmployeeDocument}
  alias Hris.Notifications.Notification
  alias Hris.Notifications.Workers.Reminders

  defp hr_user, do: user_with_role_fixture("hr")

  # Ringkasan Sprint 22 (pajak/koreksi mingguan) dikecualikan: test di
  # berkas ini menghitung pengingat modulnya sendiri.
  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where:
          n.recipient_user_id == ^user_id and
            n.event_type not in ["tax_completeness_summary", "correction_queue_weekly_summary"],
        order_by: [asc: n.id]
    )
  end

  describe "permission baru (Sprint 13)" do
    test "24 permission, HR + System Admin bawaan dapat documents.view/manage, lain tidak" do
      assert length(Authorization.permission_keys()) == 43
      assert "documents.view" in Authorization.permission_keys()
      assert "documents.manage" in Authorization.permission_keys()

      hr = hr_user()
      assert Authorization.can?(hr, "documents.view")
      assert Authorization.can?(hr, "documents.manage")

      admin = user_with_role_fixture("system_admin")
      assert Authorization.can?(admin, "documents.view")
      assert Authorization.can?(admin, "documents.manage")

      refute Authorization.can?(user_with_role_fixture("atasan"), "documents.view")
      refute Authorization.can?(user_with_role_fixture("karyawan"), "documents.manage")
    end

    test "migrasi menyisipkan permission ke role HR lama, custom tidak berubah, rollback bersih" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()

      {:ok, custom} =
        Setting.create_role(admin, %{"name" => "Lihat Saja Dok", "slug" => "lihat_saja_dok"})

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      migration = Hris.Repo.Migrations.CreateEmployeeDocuments

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261221170000_create_employee_documents.exs",
          File.cwd!()
        )
      end

      run_migration = fn direction, operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_221_170_000,
          migration,
          direction,
          operation,
          operation,
          log: false
        )
      end

      # Sprint 16: training_participants ber-FK ke employee_documents,
      # jadi migrasi pelatihan di-rollback dulu (urutan migrasi nyata)
      # dan dinaikkan lagi sesudahnya.
      training_migration = Hris.Repo.Migrations.CreateTraining

      unless Code.ensure_loaded?(training_migration) do
        Code.require_file(
          "priv/repo/migrations/20261221200000_create_training.exs",
          File.cwd!()
        )
      end

      run_training_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_221_200_000,
          training_migration,
          :forward,
          operation,
          operation,
          log: false
        )
      end

      run_training_migration.(:down)

      # Simulasikan database live sebelum Sprint 13.
      run_migration.(:forward, :down)

      hr_before = Roles.get_role_by_slug!("hr")
      refute "documents.view" in Enum.map(hr_before.permissions, & &1.permission)

      run_migration.(:forward, :up)

      hr_after = Roles.get_role_by_slug!("hr")
      permissions = Enum.map(hr_after.permissions, & &1.permission)
      assert "documents.view" in permissions
      assert "documents.manage" in permissions

      admin_role = Roles.get_role_by_slug!("system_admin")
      assert "documents.view" in Enum.map(admin_role.permissions, & &1.permission)
      assert "documents.manage" in Enum.map(admin_role.permissions, & &1.permission)

      custom_after = Roles.get_role_by_slug!("lihat_saja_dok")
      assert Enum.map(custom_after.permissions, & &1.permission) == ["attendance.view"]

      assert Repo.aggregate(EmployeeDocument, :count) == 0
      assert Repo.aggregate(AccessLog, :count) == 0

      run_training_migration.(:up)
    end
  end

  describe "upload + validasi berkas (OI-18/OI-22)" do
    test "HR upload kontrak: tersimpan private, series=id, audit upload, byte terbaca storage" do
      hr = hr_user()
      employee = employee_fixture(%{name: "Pemilik Kontrak", status: "kontrak"})

      assert {:ok, document} =
               Documents.upload(
                 hr,
                 employee,
                 %{"kind" => "kontrak", "expires_on" => "2027-12-21", "note" => "PKWT 1 tahun"},
                 pdf_file("kontrak-kerja.pdf")
               )

      assert document.series_id == document.id
      assert document.version == 1
      assert document.is_current
      assert document.content_type == "application/pdf"
      assert document.byte_size == byte_size(pdf_binary())
      assert document.uploaded_by_id == hr.id
      assert document.storage_key =~ "employee-documents/#{employee.id}/#{document.id}/"
      refute document.storage_key =~ "kontrak-kerja"

      assert {:ok, binary, _content_type} = Storage.fetch(document.storage_key)
      assert binary == pdf_binary()

      assert [log] = Documents.list_access_logs()
      assert log.action == "upload"
      assert log.actor_id == hr.id
      assert log.employee_name == "Pemilik Kontrak"
      assert log.kind == "kontrak"
    end

    test "semua format sah diterima: jpg/png/webp/pdf" do
      hr = hr_user()
      employee = employee_fixture()

      for {binary, content_type, filename} <- [
            {jpeg_binary(), "image/jpeg", "ktp.jpg"},
            {jpeg_binary(), "image/jpeg", "ktp.jpeg"},
            {png_binary(), "image/png", "kk.png"},
            {webp_binary(), "image/webp", "ijazah.webp"},
            {pdf_binary(), "application/pdf", "sertifikat.pdf"}
          ] do
        assert {:ok, document} =
                 Documents.upload(hr, employee, %{"kind" => "ktp"}, %{
                   binary: binary,
                   content_type: content_type,
                   filename: filename
                 })

        assert document.content_type == content_type
      end

      assert Repo.aggregate(EmployeeDocument, :count) == 5
    end

    test "tolak format di luar daftar, ekstensi tidak cocok, magic bytes tidak cocok" do
      hr = hr_user()
      employee = employee_fixture()

      assert {:error, :document_invalid_type} =
               Documents.upload(hr, employee, %{"kind" => "ktp"}, %{
                 binary: "PK\x03\x04docx",
                 content_type:
                   "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                 filename: "ktp.docx"
               })

      assert {:error, :document_invalid_type} =
               Documents.upload(hr, employee, %{"kind" => "ktp"}, %{
                 binary: pdf_binary(),
                 content_type: "application/pdf",
                 filename: "ktp.jpg"
               })

      # Klaim PDF, isi bukan PDF: magic bytes menolak.
      assert {:error, :document_content_mismatch} =
               Documents.upload(hr, employee, %{"kind" => "ktp"}, %{
                 binary: "<html>bukan pdf</html>",
                 content_type: "application/pdf",
                 filename: "ktp.pdf"
               })

      assert {:error, :document_content_mismatch} =
               Documents.upload(hr, employee, %{"kind" => "ktp"}, %{
                 binary: png_binary(),
                 content_type: "image/jpeg",
                 filename: "ktp.jpg"
               })

      assert {:error, :document_file_required} =
               Documents.upload(hr, employee, %{"kind" => "ktp"}, nil)

      assert Repo.aggregate(EmployeeDocument, :count) == 0
    end

    test "tolak berkas > 10 MB" do
      hr = hr_user()
      employee = employee_fixture()
      big = "%PDF-" <> :binary.copy("a", Documents.max_bytes())

      assert {:error, :document_too_large} =
               Documents.upload(hr, employee, %{"kind" => "kontrak"}, %{
                 binary: big,
                 content_type: "application/pdf",
                 filename: "besar.pdf"
               })
    end

    test "lainnya wajib judul; jenis tidak dikenal ditolak changeset" do
      hr = hr_user()
      employee = employee_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Documents.upload(hr, employee, %{"kind" => "lainnya"}, pdf_file())

      assert %{title: [_message]} = errors_on(changeset)

      assert {:ok, _document} =
               Documents.upload(
                 hr,
                 employee,
                 %{"kind" => "lainnya", "title" => "Surat pengangkatan"},
                 pdf_file()
               )

      assert {:error, %Ecto.Changeset{}} =
               Documents.upload(hr, employee, %{"kind" => "npwp"}, pdf_file())
    end

    test "upload hanya documents.manage: karyawan/atasan/view-saja ditolak" do
      employee = employee_fixture()

      for actor <- [
            user_with_role_fixture("karyawan"),
            user_with_role_fixture("atasan"),
            user_with_permissions_fixture(["documents.view"])
          ] do
        assert {:error, :unauthorized} =
                 Documents.upload(actor, employee, %{"kind" => "ktp"}, pdf_file())
      end

      manager = user_with_permissions_fixture(["documents.manage"])

      assert {:ok, _document} =
               Documents.upload(manager, employee, %{"kind" => "ktp"}, pdf_file())
    end

    test "produksi storage belum S3: upload diblokir jelas, dev/test lokal jalan" do
      hr = hr_user()
      employee = employee_fixture()

      previous_env = Application.get_env(:hris, :env)
      Application.put_env(:hris, :env, :prod)
      on_exit(fn -> Application.put_env(:hris, :env, previous_env) end)

      assert Documents.storage_blocked?()

      assert {:error, :storage_not_configured} =
               Documents.upload(hr, employee, %{"kind" => "ktp"}, pdf_file())

      assert Repo.aggregate(EmployeeDocument, :count) == 0
    end
  end

  describe "kelengkapan wajib per status (OI-18)" do
    test "tetap/kontrak/harian sesuai tabel; kedaluwarsa tetap terhitung ada" do
      hr = hr_user()

      tetap = employee_fixture(%{status: "tetap"})
      assert Documents.completeness(tetap).missing == ["ktp", "kk", "ijazah"]

      kontrak = employee_fixture(%{status: "kontrak"})
      assert Documents.completeness(kontrak).required == ["ktp", "kk", "ijazah", "kontrak"]

      harian = employee_fixture(%{status: "harian"})
      assert Documents.completeness(harian).required == ["ktp", "kk"]

      document_fixture(hr, tetap, %{"kind" => "ktp", "expires_on" => "2020-01-01"})
      completeness = Documents.completeness(tetap)
      assert completeness.fulfilled == ["ktp"]
      assert completeness.missing == ["kk", "ijazah"]
    end

    test "incomplete_employees hanya karyawan aktif yang kurang" do
      hr = hr_user()
      lengkap = employee_fixture(%{name: "Lengkap", status: "harian"})
      document_fixture(hr, lengkap, %{"kind" => "ktp"})
      document_fixture(hr, lengkap, %{"kind" => "kk"})

      kurang = employee_fixture(%{name: "Kurang", status: "harian"})
      nonaktif = employee_fixture(%{name: "Nonaktif", status: "tetap", active: false})

      incomplete = Documents.incomplete_employees()
      assert [%{employee: employee, missing: ["ktp", "kk"]}] = incomplete
      assert employee.id == kurang.id
      refute Enum.any?(incomplete, &(&1.employee.id == nonaktif.id))
    end
  end

  describe "versi (UAT-20)" do
    test "ganti versi: v2 berlaku, v1 riwayat tetap terbaca, jenis tidak berubah, audit ganti" do
      hr = hr_user()
      employee = employee_fixture(%{status: "kontrak"})

      v1 =
        document_fixture(hr, employee, %{
          "kind" => "kontrak",
          "expires_on" => "2026-12-31"
        })

      assert {:ok, v2} =
               Documents.replace_version(
                 hr,
                 v1,
                 %{
                   "kind" => "sertifikat",
                   "title" => "Kontrak perpanjangan 2027",
                   "expires_on" => "2027-12-31"
                 },
                 pdf_file("kontrak-2027.pdf")
               )

      assert v2.series_id == v1.series_id
      assert v2.version == 2
      assert v2.is_current
      assert v2.kind == "kontrak"

      reloaded_v1 = Documents.get_document(v1.id)
      refute reloaded_v1.is_current
      assert is_nil(reloaded_v1.deleted_at)
      assert {:ok, _binary, _ct} = Storage.fetch(reloaded_v1.storage_key)

      assert [group] = employee.id |> Documents.list_for_employee() |> Documents.group_series()
      assert group.current.id == v2.id
      assert Enum.map(group.versions, & &1.version) == [2, 1]

      actions = Documents.list_access_logs() |> Enum.map(& &1.action)
      assert actions == ["ganti", "upload"]
    end

    test "partial unique menolak dua current satu seri di database" do
      hr = hr_user()
      employee = employee_fixture()
      v1 = document_fixture(hr, employee)

      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%EmployeeDocument{
          employee_id: employee.id,
          series_id: v1.series_id,
          version: 99,
          is_current: true,
          kind: "kontrak",
          original_filename: "bentrok.pdf",
          storage_key: "employee-documents/bentrok-#{System.unique_integer([:positive])}.pdf",
          content_type: "application/pdf",
          byte_size: 10
        })
      end
    end

    test "hapus versi current tidak menghidupkan versi lama; ganti lagi bisa" do
      hr = hr_user()
      employee = employee_fixture()
      v1 = document_fixture(hr, employee)
      {:ok, v2} = Documents.replace_version(hr, v1, %{}, pdf_file("v2.pdf"))

      assert {:ok, _deleted} = Documents.delete(hr, v2, "salah upload")
      refute Documents.get_document(v1.id).is_current

      assert [group] = employee.id |> Documents.list_for_employee() |> Documents.group_series()
      assert is_nil(group.current)
      assert group.latest.id == v1.id

      assert {:ok, v3} = Documents.replace_version(hr, v1, %{}, pdf_file("v3.pdf"))
      assert v3.version == 3
      assert v3.is_current
    end
  end

  describe "hapus beralasan (OI-21)" do
    test "tanpa alasan / tanpa manage ditolak; tombstone + objek terhapus + audit beralasan" do
      hr = hr_user()
      employee = employee_fixture()
      document = document_fixture(hr, employee)

      assert {:error, :delete_reason_required} = Documents.delete(hr, document, "  ")

      assert {:error, :unauthorized} =
               Documents.delete(user_with_role_fixture("karyawan"), document, "alasan")

      assert {:ok, deleted} = Documents.delete(hr, document, "salah upload, berkas karyawan lain")
      assert deleted.deleted_at
      assert deleted.deleted_by_id == hr.id
      assert deleted.delete_reason == "salah upload, berkas karyawan lain"
      assert {:error, _} = Storage.fetch(document.storage_key)
      assert Documents.list_for_employee(employee.id) == []

      assert [log | _] = Documents.list_access_logs()
      assert log.action == "hapus"
      assert log.reason == "salah upload, berkas karyawan lain"

      assert {:error, :already_deleted} = Documents.delete(hr, deleted, "lagi")
    end

    test "karyawan berdokumen tidak bisa dihapus permanen dari data karyawan" do
      hr = hr_user()
      employee = employee_fixture()
      document_fixture(hr, employee)

      assert {:error, :has_documents} = Employees.delete_employee(employee)

      tanpa_dokumen = employee_fixture()
      assert {:ok, _} = Employees.delete_employee(tanpa_dokumen)
    end
  end

  describe "matriks akses can_view?/2 (OI-19, UAT-19)" do
    setup do
      hr = hr_user()
      owner_user = user_with_role_fixture("karyawan")
      supervisor_user = user_with_role_fixture("atasan")
      grand_supervisor_user = user_with_role_fixture("atasan")
      other_user = user_with_role_fixture("karyawan")

      grand_supervisor =
        employee_fixture(%{name: "Atasan Atasan", user_id: grand_supervisor_user.id})

      supervisor =
        employee_fixture(%{
          name: "Atasan Langsung",
          user_id: supervisor_user.id,
          supervisor_id: grand_supervisor.id
        })

      employee =
        employee_fixture(%{
          name: "Pemilik Dokumen",
          user_id: owner_user.id,
          supervisor_id: supervisor.id
        })

      documents =
        Map.new(Documents.kinds(), fn kind ->
          attrs =
            if kind == "lainnya",
              do: %{"kind" => kind, "title" => "Lainnya uji"},
              else: %{"kind" => kind}

          {kind, document_fixture(hr, employee, attrs)}
        end)

      %{
        hr: hr,
        owner_user: owner_user,
        supervisor_user: supervisor_user,
        grand_supervisor_user: grand_supervisor_user,
        other_user: other_user,
        employee: employee,
        supervisor: supervisor,
        documents: documents
      }
    end

    test "HR view/manage + pemilik semua jenis; atasan hanya kontrak/sertifikat", ctx do
      viewer = user_with_permissions_fixture(["documents.view"])
      manager = user_with_permissions_fixture(["documents.manage"])

      for {_kind, document} <- ctx.documents do
        assert Documents.can_view?(ctx.hr, document)
        assert Documents.can_view?(viewer, document)
        assert Documents.can_view?(manager, document)
        assert Documents.can_view?(ctx.owner_user, document)
        refute Documents.can_view?(ctx.other_user, document)
        refute Documents.can_view?(ctx.grand_supervisor_user, document)
      end

      assert Documents.can_view?(ctx.supervisor_user, ctx.documents["kontrak"])
      assert Documents.can_view?(ctx.supervisor_user, ctx.documents["sertifikat"])

      for kind <- ["ktp", "kk", "ijazah", "lainnya"] do
        refute Documents.can_view?(ctx.supervisor_user, ctx.documents[kind]),
               "atasan tidak boleh melihat #{kind}"
      end
    end

    test "akun nonaktif dan dokumen terhapus tidak pernah lolos", ctx do
      {:ok, inactive_owner} =
        ctx.owner_user
        |> Ecto.Changeset.change(%{status: "nonaktif"})
        |> Repo.update()

      refute Documents.can_view?(inactive_owner, ctx.documents["ktp"])
      refute Documents.can_view?(nil, ctx.documents["ktp"])

      {:ok, deleted} = Documents.delete(ctx.hr, ctx.documents["ktp"], "uji hapus")
      refute Documents.can_view?(ctx.hr, deleted)
      refute Documents.can_view?(ctx.owner_user, deleted)
    end

    test "daftar atasan hanya dua jenis bawahan langsung", ctx do
      listed = Documents.list_for_supervisor(ctx.supervisor.id)
      assert Enum.sort(Enum.map(listed, & &1.kind)) == ["kontrak", "sertifikat"]
      assert Enum.all?(listed, &(&1.employee_id == ctx.employee.id))
    end
  end

  describe "pengingat kedaluwarsa P4 (worker Reminders)" do
    test "30 hari: documents.view + atasan kontrak + pemilik sekali, jalan lagi tidak ganda" do
      hr = hr_user()
      owner_user = user_with_role_fixture("karyawan")
      supervisor_user = user_with_role_fixture("atasan")
      supervisor = employee_fixture(%{name: "Atasan P4", user_id: supervisor_user.id})

      employee =
        employee_fixture(%{
          name: "Karyawan P4",
          status: "kontrak",
          user_id: owner_user.id,
          supervisor_id: supervisor.id
        })

      document =
        document_fixture(hr, employee, %{
          "kind" => "kontrak",
          "expires_on" => "2027-01-20"
        })

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert result["documents"]["created"] == 3

      assert [hr_notification] = notifications_for(hr.id)
      assert hr_notification.event_type == "document_expiring"
      assert hr_notification.path == "/hr/karyawan/#{employee.id}/dokumen"
      assert hr_notification.body =~ "Kontrak kerja"
      assert hr_notification.body =~ "30 hari lagi"
      assert hr_notification.dedupe_key == "document_expiring:#{document.id}:2027-01-20"

      assert [supervisor_notification] = notifications_for(supervisor_user.id)
      assert supervisor_notification.path == "/atasan/dokumen"

      assert [owner_notification] = notifications_for(owner_user.id)
      assert owner_notification.path == "/dokumen-saya"

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-22"})
      assert result["documents"]["created"] == 0
      assert length(notifications_for(hr.id)) == 1
    end

    test "KTP: atasan tidak dikabari; pemilik + HR saja" do
      hr = hr_user()
      owner_user = user_with_role_fixture("karyawan")
      supervisor_user = user_with_role_fixture("atasan")
      supervisor = employee_fixture(%{user_id: supervisor_user.id})

      employee =
        employee_fixture(%{user_id: owner_user.id, supervisor_id: supervisor.id})

      document_fixture(hr, employee, %{"kind" => "ktp", "expires_on" => "2027-01-10"})

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert result["documents"]["created"] == 2
      assert notifications_for(supervisor_user.id) == []
      assert length(notifications_for(owner_user.id)) == 1
    end

    test "31 hari belum, versi lama tidak, karyawan nonaktif tidak, dedupe per dokumen" do
      hr = hr_user()
      employee = employee_fixture(%{name: "Dua Sertifikat"})

      # Dua sertifikat sejenis kedaluwarsa sama: dua kabar, tidak saling menelan.
      document_fixture(hr, employee, %{
        "kind" => "sertifikat",
        "title" => "K3",
        "expires_on" => "2027-01-20"
      })

      document_fixture(hr, employee, %{
        "kind" => "sertifikat",
        "title" => "Forklift",
        "expires_on" => "2027-01-20"
      })

      # 31 hari lagi: belum masuk jendela.
      document_fixture(hr, employee, %{
        "kind" => "sertifikat",
        "title" => "Nanti",
        "expires_on" => "2027-01-21"
      })

      # Versi lama kedaluwarsa dekat, versi berlaku jauh: tidak diingatkan.
      lama =
        document_fixture(hr, employee, %{
          "kind" => "kontrak",
          "expires_on" => "2026-12-25"
        })

      {:ok, _baru} =
        Documents.replace_version(hr, lama, %{"expires_on" => "2027-12-25"}, pdf_file("baru.pdf"))

      # Karyawan nonaktif tidak diingatkan.
      nonaktif = employee_fixture(%{active: false})
      document_fixture(hr, nonaktif, %{"kind" => "kontrak", "expires_on" => "2026-12-25"})

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      # HR menerima 2 (dua sertifikat); pemilik tanpa akun terhitung dilewati.
      assert result["documents"]["created"] == 2
      assert result["documents"]["skipped_without_account"] == 2
      assert length(notifications_for(hr.id)) == 2
    end

    test "expiring/2 rentang hari ini..+30 termasuk hari ini" do
      hr = hr_user()
      employee = employee_fixture()

      hari_ini = document_fixture(hr, employee, %{"kind" => "ktp", "expires_on" => "2026-12-21"})
      _lewat = document_fixture(hr, employee, %{"kind" => "kk", "expires_on" => "2026-12-20"})

      assert [found] = Documents.expiring(~D[2026-12-21], 30)
      assert found.id == hari_ini.id
    end
  end

  describe "berkas yatim + audit gagal" do
    test "insert metadata gagal: berkas yatim di storage dibersihkan" do
      hr = hr_user()
      ghost_employee = %Hris.Employees.Employee{id: 999_999_999, name: "Hantu", status: "tetap"}

      count_files = fn ->
        dir =
          :hris
          |> Application.get_env(:selfie_storage, [])
          |> Keyword.get(:local_dir)

        Path.join(dir, "employee-documents/#{ghost_employee.id}/**/*")
        |> Path.wildcard()
        |> Enum.count(&File.regular?/1)
      end

      assert count_files.() == 0

      assert {:error, %Ecto.Changeset{}} =
               Documents.upload(hr, ghost_employee, %{"kind" => "ktp"}, pdf_file())

      assert count_files.() == 0
      assert Repo.aggregate(EmployeeDocument, :count) == 0
    end

    test "record_access gagal mengembalikan error (controller tidak mengirim berkas)" do
      hr = hr_user()
      employee = employee_fixture()
      document = document_fixture(hr, employee)

      ghost_actor = %Hris.Accounts.User{id: 999_999_999, status: "aktif"}
      assert {:error, %Ecto.Changeset{}} = Documents.record_access(ghost_actor, document, "lihat")
    end
  end

  describe "nama unduhan bersih" do
    test "path, quote, dan karakter kontrol dibuang" do
      assert Documents.clean_filename("../../etc/passwd.pdf") == "passwd.pdf"
      assert Documents.clean_filename(~s(ktp "asli".pdf)) == "ktp asli.pdf"
      assert Documents.clean_filename("a\r\nb.pdf") == "ab.pdf"
      assert Documents.clean_filename("") == "dokumen"
    end
  end
end
