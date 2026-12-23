defmodule Hris.Payroll.TaxProfileHistory do
  @moduledoc """
  Riwayat perubahan profil pajak (Sprint 19 FR-17 §4.1/§4.4):
  pembuatan, koreksi beralasan sesudah slip terbit, dan perubahan
  saldo awal tercatat siapa + alasannya. Detail ringkas status,
  tanpa nomor NPWP/NIK (memang tidak disimpan).
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "employee_tax_profile_history" do
    field :action, :string
    field :detail, :string
    field :reason, :string

    belongs_to :tax_profile, Hris.Payroll.TaxProfile
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:tax_profile_id, :actor_id, :action, :detail, :reason])
    |> validate_required([:tax_profile_id, :action])
    |> assoc_constraint(:tax_profile)
    |> assoc_constraint(:actor)
  end
end
