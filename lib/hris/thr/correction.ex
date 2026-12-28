defmodule Hris.Thr.Correction do
  @moduledoc """
  Audit koreksi slip THR draf (FR-22 §4.3): nominal final atau
  dasar upah manual, nilai lama -> baru, alasan wajib, pelaku.
  Nilai hitungan sistem tetap tersimpan di slip di samping final.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @fields ~w(nominal_final dasar_manual)

  schema "thr_payslip_corrections" do
    field :field, :string
    field :old_value, :integer
    field :new_value, :integer
    field :reason, :string

    belongs_to :thr_payslip, Hris.Thr.Payslip
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def fields, do: @fields

  def field_label("nominal_final"), do: "Nominal final"
  def field_label("dasar_manual"), do: "Dasar upah manual"
  def field_label(other), do: other

  def changeset(correction, attrs) do
    correction
    |> cast(attrs, [:thr_payslip_id, :field, :old_value, :new_value, :reason, :actor_id])
    |> validate_required([:thr_payslip_id, :field, :reason])
    |> validate_inclusion(:field, @fields)
    |> validate_length(:reason, min: 3, max: 500)
    |> assoc_constraint(:thr_payslip)
    |> check_constraint(:field, name: :thr_payslip_corrections_field_valid)
  end
end
