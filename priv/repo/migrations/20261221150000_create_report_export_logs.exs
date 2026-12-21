defmodule Hris.Repo.Migrations.CreateReportExportLogs do
  @moduledoc """
  Sprint 11 (FR-09 export/laporan):

  - Tabel `report_export_logs`: audit setiap unduhan laporan
    (pelaku, laporan/dataset, format, filter ringkas, jumlah baris,
    nama berkas, waktu). Baris ditulis sebelum berkas dikirim.
  - Sisipkan permission baru `reports.export` dan
    `reports.export_payroll` ke role `hr` dan `system_admin` yang
    sudah ada di database live. Ini wajib lewat migrasi karena
    `Hris.Roles.seed_builtin!/0` sengaja tidak menyentuh role yang
    sudah ada (supaya izin yang dicabut System Admin tidak kembali);
    tanpa sisipan ini HR live tidak bisa export sesudah deploy.
    Role custom/atasan/karyawan tidak disentuh (OI-16: export hanya
    HR + System Admin).
  """
  use Ecto.Migration

  def up do
    create table(:report_export_logs) do
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :report, :string, null: false
      add :format, :string, null: false
      add :filters, :map, null: false, default: "{}"
      add :row_count, :integer, null: false
      add :file_name, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:report_export_logs, [:actor_id])
    create index(:report_export_logs, [:inserted_at])

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('reports.export'), ('reports.export_payroll')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('reports.export', 'reports.export_payroll')
    """)

    drop table(:report_export_logs)
  end
end
