defmodule Hris.Repo.Migrations.CreatePayrollTables do
  use Ecto.Migration

  def change do
    create table(:employee_salary_configs) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      # Semua nominal rupiah bulat, nullable: belum diisi HR != nol.
      add :basic_salary, :bigint
      add :allowance, :bigint
      add :meal_daily_rate, :bigint
      add :transport_daily_rate, :bigint
      add :daily_wage, :bigint
      add :bpjs_full_enrolled, :boolean, default: false, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:employee_salary_configs, [:employee_id])

    create constraint(:employee_salary_configs, :salary_config_amounts_non_negative,
             check:
               "coalesce(basic_salary,0) >= 0 AND coalesce(allowance,0) >= 0 AND " <>
                 "coalesce(meal_daily_rate,0) >= 0 AND coalesce(transport_daily_rate,0) >= 0 AND " <>
                 "coalesce(daily_wage,0) >= 0"
           )

    create table(:payroll_runs) do
      add :period_start, :date, null: false
      add :period_end, :date, null: false
      add :payday_date, :date, null: false
      add :status, :string, default: "draft", null: false
      add :published_at, :utc_datetime
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :published_by_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create unique_index(:payroll_runs, [:payday_date])

    create constraint(:payroll_runs, :payroll_runs_status_valid,
             check: "status IN ('draft','published')"
           )

    create constraint(:payroll_runs, :payroll_runs_period_valid,
             check: "period_end >= period_start"
           )

    create table(:payslips) do
      add :payroll_run_id, references(:payroll_runs, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :employee_status, :string, null: false
      add :attendance_days, :integer, default: 0, null: false
      add :basic_salary, :bigint, default: 0, null: false
      add :allowance, :bigint, default: 0, null: false
      add :meal_amount, :bigint, default: 0, null: false
      add :transport_amount, :bigint, default: 0, null: false
      add :daily_wage_amount, :bigint, default: 0, null: false
      add :overtime_minutes, :integer, default: 0, null: false
      add :overtime_amount, :bigint, default: 0, null: false
      add :gross_amount, :bigint, default: 0, null: false
      add :bpjs_wage_base, :bigint, default: 0, null: false
      add :bpjs_kesehatan_employee, :bigint, default: 0, null: false
      add :bpjs_kesehatan_employer, :bigint, default: 0, null: false
      add :bpjs_jht_employee, :bigint, default: 0, null: false
      add :bpjs_jht_employer, :bigint, default: 0, null: false
      add :bpjs_jp_employee, :bigint, default: 0, null: false
      add :bpjs_jp_employer, :bigint, default: 0, null: false
      add :bpjs_jkk_employer, :bigint, default: 0, null: false
      add :bpjs_jkm_employer, :bigint, default: 0, null: false
      add :bpjs_employee_total, :bigint, default: 0, null: false
      add :bpjs_employer_total, :bigint, default: 0, null: false
      add :pph21_amount, :bigint, default: 0, null: false
      add :net_amount, :bigint, default: 0, null: false
      add :incomplete, :boolean, default: false, null: false
      add :warnings, {:array, :string}, default: [], null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:payslips, [:payroll_run_id, :employee_id],
             name: :payslips_run_employee_unique
           )

    create table(:payroll_corrections) do
      add :payslip_id, references(:payslips, on_delete: :delete_all), null: false
      add :field, :string, null: false
      add :old_value, :bigint, null: false
      add :new_value, :bigint, null: false
      add :reason, :string
      add :corrected_by_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:payroll_corrections, [:payslip_id])
  end
end
