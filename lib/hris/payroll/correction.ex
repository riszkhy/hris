defmodule Hris.Payroll.Correction do
  @moduledoc """
  Audit koreksi komponen slip oleh HR pada jendela 21–25 (FR-07c):
  field, nilai lama, nilai baru, pelaku, waktu, alasan opsional.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "payroll_corrections" do
    field :field, :string
    field :old_value, :integer
    field :new_value, :integer
    field :reason, :string

    belongs_to :payslip, Hris.Payroll.Payslip
    belongs_to :corrected_by, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(correction, attrs) do
    correction
    |> cast(attrs, [:payslip_id, :field, :old_value, :new_value, :reason, :corrected_by_id])
    |> validate_required([:payslip_id, :field, :old_value, :new_value])
    |> validate_length(:reason, max: 500)
    |> assoc_constraint(:payslip)
  end
end
