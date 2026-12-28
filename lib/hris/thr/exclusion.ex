defmodule Hris.Thr.Exclusion do
  @moduledoc """
  Pengecualian penerima THR beralasan (FR-22 §4.2, pola
  `run_exclusions` Sprint 22): mis. hari rayanya berbeda atau
  sudah menerima di run lain. Terlihat pemeriksa; karyawan
  dikecualikan tidak masuk total, tidak memblokir pengajuan
  walau slipnya incomplete, dan tidak menerima slip THR terbit.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "thr_run_exclusions" do
    field :reason, :string

    belongs_to :thr_run, Hris.Thr.Run
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :created_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(exclusion, attrs) do
    exclusion
    |> cast(attrs, [:thr_run_id, :employee_id, :reason, :created_by_id])
    |> validate_required([:thr_run_id, :employee_id, :reason])
    |> validate_length(:reason, min: 3, max: 500)
    |> unique_constraint([:thr_run_id, :employee_id],
      name: :thr_run_exclusions_run_employee_unique
    )
    |> assoc_constraint(:thr_run)
    |> assoc_constraint(:employee)
  end
end
