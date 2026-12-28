defmodule Hris.Payroll.AdjustmentHistory do
  @moduledoc """
  Riwayat baris penyesuaian (Sprint 22 FR-20 §5.1): dibuat/diubah/
  dihapus, detail lama -> baru, pelaku, alasan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "payroll_adjustment_history" do
    field :action, :string
    field :detail, :string
    field :reason, :string

    belongs_to :adjustment, Hris.Payroll.Adjustment
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:adjustment_id, :action, :detail, :reason, :actor_id])
    |> validate_required([:adjustment_id, :action, :detail])
    |> validate_inclusion(:action, ~w(dibuat diubah dihapus))
    |> assoc_constraint(:adjustment)
  end
end
