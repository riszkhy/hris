defmodule Hris.Repo.Migrations.CreateEmployeeDocuments do
  @moduledoc """
  Sprint 13 (FR-11 dokumen karyawan, disetujui Riszkhy 21 Des 2026;
  OI-18 upload HR saja + jenis/wajib default spec, OI-19 akses
  HR+pemilik dan atasan hanya kontrak/sertifikat, OI-21 tanpa hapus
  otomatis, OI-22 maks 10 MB):

  - Tabel `employee_documents`: satu baris = satu versi berkas.
    `series_id` mengelompokkan versi satu dokumen; partial unique
    index menjamin tepat satu versi berlaku (`is_current`, belum
    terhapus) per seri. Hapus = tombstone (`deleted_at/by/reason`),
    metadata dipertahankan.
  - Tabel `document_access_logs`: audit lihat/unduh/upload/ganti/
    hapus dengan snapshot karyawan + jenis, ditulis sebelum berkas
    dikirim (pola `report_export_logs` Sprint 11).
  - Sisipkan permission baru `documents.view` dan `documents.manage`
    ke role `hr` dan `system_admin` yang sudah ada di database live
    (`ON CONFLICT DO NOTHING`, pola Sprint 11), karena
    `Hris.Roles.seed_builtin!/0` sengaja tidak menyentuh role lama.
    Role custom/atasan/karyawan tidak disentuh.

  Rollback (`down`) menghapus kedua permission dari matriks dan
  men-drop kedua tabel; berkas di object storage (IS3) tidak
  disentuh migrasi — rollback kode tidak menghapus arsip.
  """
  use Ecto.Migration

  def up do
    create table(:employee_documents) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :series_id, :bigint, null: false
      add :version, :integer, null: false, default: 1
      add :is_current, :boolean, null: false, default: true
      add :kind, :string, null: false
      add :title, :string
      add :original_filename, :string, null: false
      add :storage_key, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :expires_on, :date
      add :note, :text
      add :uploaded_by_id, references(:users, on_delete: :nilify_all)
      add :deleted_at, :utc_datetime
      add :deleted_by_id, references(:users, on_delete: :nilify_all)
      add :delete_reason, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:employee_documents, [:storage_key])
    create unique_index(:employee_documents, [:series_id, :version])

    create unique_index(:employee_documents, [:series_id],
             where: "is_current AND deleted_at IS NULL",
             name: :employee_documents_one_current_per_series
           )

    create index(:employee_documents, [:employee_id, :kind, :is_current])

    create index(:employee_documents, [:expires_on],
             where: "is_current AND deleted_at IS NULL",
             name: :employee_documents_current_expires_on_index
           )

    create constraint(:employee_documents, :employee_documents_kind_must_be_valid,
             check: "kind IN ('ktp', 'kk', 'ijazah', 'kontrak', 'sertifikat', 'lainnya')"
           )

    create constraint(:employee_documents, :employee_documents_lainnya_needs_title,
             check: "kind <> 'lainnya' OR (title IS NOT NULL AND btrim(title) <> '')"
           )

    create constraint(:employee_documents, :employee_documents_delete_needs_reason,
             check:
               "deleted_at IS NULL OR (delete_reason IS NOT NULL AND btrim(delete_reason) <> '')"
           )

    create constraint(:employee_documents, :employee_documents_version_positive,
             check: "version >= 1"
           )

    create constraint(:employee_documents, :employee_documents_byte_size_positive,
             check: "byte_size > 0"
           )

    create table(:document_access_logs) do
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :employee_document_id, references(:employee_documents, on_delete: :nilify_all)
      add :employee_id, references(:employees, on_delete: :nilify_all)
      add :employee_name, :string
      add :employee_code, :string
      add :kind, :string
      add :action, :string, null: false
      add :reason, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:document_access_logs, [:inserted_at])
    create index(:document_access_logs, [:employee_document_id])
    create index(:document_access_logs, [:actor_id])

    create constraint(:document_access_logs, :document_access_logs_action_must_be_valid,
             check: "action IN ('lihat', 'unduh', 'upload', 'ganti', 'hapus')"
           )

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('documents.view'), ('documents.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('documents.view', 'documents.manage')
    """)

    drop table(:document_access_logs)
    drop table(:employee_documents)
  end
end
