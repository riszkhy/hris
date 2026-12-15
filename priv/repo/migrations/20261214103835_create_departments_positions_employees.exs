defmodule Hris.Repo.Migrations.CreateDepartmentsPositionsEmployees do
  use Ecto.Migration

  def change do
    create table(:departments) do
      add :name, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:departments, [:name])

    create table(:positions) do
      add :name, :string, null: false
      add :department_id, references(:departments, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:positions, [:department_id])

    create table(:employees) do
      add :name, :string, null: false
      add :employee_code, :string, null: false
      # Status karyawan (BRD §4.5): tetap | kontrak | harian.
      # "tetap" mencakup jalur calon Tetap/PKWTT yang memakai probation.
      add :status, :string, null: false, default: "tetap"
      add :hire_date, :date, null: false
      # Probation 3 bulan hanya untuk calon Tetap/PKWTT; Kontrak/PKWT
      # tanpa probation (PP 35/2021 Pasal 12). Ditegakkan di changeset.
      add :probation_until, :date
      add :contract_until, :date
      add :active, :boolean, null: false, default: true
      add :department_id, references(:departments, on_delete: :nilify_all)
      add :position_id, references(:positions, on_delete: :nilify_all)
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:employees, [:employee_code])
    create unique_index(:employees, [:user_id])
    create index(:employees, [:department_id])
    create index(:employees, [:position_id])
    create index(:employees, [:supervisor_id])
    create index(:employees, [:status])

    create constraint(:employees, :employees_status_must_be_valid,
             check: "status IN ('tetap', 'kontrak', 'harian')"
           )

    create constraint(:employees, :employees_probation_only_for_tetap,
             check: "probation_until IS NULL OR status = 'tetap'"
           )

    create constraint(:employees, :employees_contract_only_for_kontrak,
             check: "contract_until IS NULL OR status = 'kontrak'"
           )

    create constraint(:employees, :employees_supervisor_not_self,
             check: "supervisor_id IS NULL OR supervisor_id <> id"
           )
  end
end
