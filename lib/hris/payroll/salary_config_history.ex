defmodule Hris.Payroll.SalaryConfigHistory do
  @moduledoc """
  Audit perubahan konfigurasi gaji per karyawan (Sprint 22 FR-20
  §3.4): field, nilai lama -> baru (teks; kosong = belum diisi),
  pelaku, alasan opsional.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "salary_config_history" do
    field :field, :string
    field :old_value, :string
    field :new_value, :string
    field :reason, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:employee_id, :field, :old_value, :new_value, :reason, :actor_id])
    |> validate_required([:employee_id, :field])
    |> assoc_constraint(:employee)
  end
end
