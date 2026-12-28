defmodule Hris.Payroll.RunExclusion do
  @moduledoc """
  Keputusan beralasan melewatkan karyawan aktif tanpa slip pada
  satu run (Sprint 22 FR-20 §3.3/OI-68): tanpa keputusan ini,
  karyawan tanpa slip memblokir pengajuan persetujuan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "payroll_run_exclusions" do
    field :reason, :string

    belongs_to :payroll_run, Hris.Payroll.Run
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :created_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(exclusion, attrs) do
    exclusion
    |> cast(attrs, [:payroll_run_id, :employee_id, :reason, :created_by_id])
    |> validate_required([:payroll_run_id, :employee_id, :reason])
    |> validate_length(:reason, min: 3, max: 500)
    |> unique_constraint([:payroll_run_id, :employee_id],
      name: :payroll_run_exclusions_run_employee_unique
    )
    |> assoc_constraint(:payroll_run)
    |> assoc_constraint(:employee)
  end
end
