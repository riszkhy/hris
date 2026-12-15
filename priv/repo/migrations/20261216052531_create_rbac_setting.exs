defmodule Hris.Repo.Migrations.CreateRbacSetting do
  @moduledoc """
  Sprint 10: RBAC + manajemen pengguna.

  - Tabel `roles`, `role_permissions`, `setting_audit_logs`.
  - `users.role` string diganti `users.role_id`; user lama `hr`
    menjadi `system_admin` (akun Riszkhy, satu-satunya HR saat
    migrasi ini jalan di live, jadi System Admin pertama sesuai
    keputusan 16 Des 2026), `atasan`/`karyawan` tetap setara.
  - `users.status` (user lama = aktif) dan
    `users.must_change_password`.
  - Seed role bawaan + izin bawaan HR = semua izin modul (setara
    akses HR sebelum Sprint 10, tanpa Setting karena Setting khusus
    System Admin dan tidak ada di matriks).
  """
  use Ecto.Migration

  def up do
    create table(:roles) do
      add :name, :string, null: false
      add :slug, :string, null: false
      add :builtin, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:roles, [:slug])

    create table(:role_permissions) do
      add :role_id, references(:roles, on_delete: :delete_all), null: false
      add :permission, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:role_permissions, [:role_id, :permission])
    create index(:role_permissions, [:role_id])

    create table(:setting_audit_logs) do
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false
      add :target, :string, null: false
      add :detail, :map, null: false, default: "{}"

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:setting_audit_logs, [:inserted_at])

    alter table(:users) do
      add :role_id, references(:roles, on_delete: :restrict)
      add :status, :string, null: false, default: "aktif"
      add :must_change_password, :boolean, null: false, default: false
    end

    create constraint(:users, :users_status_must_be_valid,
             check: "status IN ('menunggu_persetujuan', 'aktif', 'nonaktif', 'ditolak')"
           )

    execute("""
    INSERT INTO roles (name, slug, builtin, inserted_at, updated_at) VALUES
      ('System Admin', 'system_admin', true, now(), now()),
      ('HR', 'hr', true, now(), now()),
      ('Atasan', 'atasan', true, now(), now()),
      ('Karyawan', 'karyawan', true, now(), now())
    """)

    # Izin bawaan: system_admin + hr = semua izin modul.
    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES
          ('dashboard.view'),
          ('employees.view'),
          ('employees.create'),
          ('employees.update'),
          ('employees.delete'),
          ('employees.import'),
          ('departments.manage'),
          ('shifts.manage'),
          ('schedules.manage'),
          ('attendance.view'),
          ('attendance.correct'),
          ('overtime.view'),
          ('overtime.approve_hr'),
          ('leave.view'),
          ('leave.approve_hr'),
          ('daily21.view'),
          ('payroll.view'),
          ('payroll.manage'),
          ('payroll.publish'),
          ('salary_config.manage')
    ) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    """)

    # Pemetaan user lama: hr -> system_admin, selainnya slug sama.
    execute("""
    UPDATE users u
    SET role_id = r.id
    FROM roles r
    WHERE r.slug = CASE WHEN u.role = 'hr' THEN 'system_admin' ELSE u.role END
    """)

    execute("ALTER TABLE users ALTER COLUMN role_id SET NOT NULL")

    drop constraint(:users, :users_role_must_be_valid)

    alter table(:users) do
      remove :role
    end

    create index(:users, [:role_id])
    create index(:users, [:status])
  end

  def down do
    alter table(:users) do
      add :role, :string, default: "karyawan"
    end

    execute("""
    UPDATE users u
    SET role = CASE WHEN r.slug = 'system_admin' THEN 'hr'
                    WHEN r.slug IN ('hr', 'atasan', 'karyawan') THEN r.slug
                    ELSE 'karyawan' END
    FROM roles r
    WHERE r.id = u.role_id
    """)

    execute("UPDATE users SET role = 'karyawan' WHERE role IS NULL")

    alter table(:users) do
      modify :role, :string, null: false, default: "karyawan"
      remove :role_id
      remove :status
      remove :must_change_password
    end

    create constraint(:users, :users_role_must_be_valid,
             check: "role IN ('hr', 'atasan', 'karyawan')"
           )

    drop table(:setting_audit_logs)
    drop table(:role_permissions)
    drop table(:roles)
  end
end
