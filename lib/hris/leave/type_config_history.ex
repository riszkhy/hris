defmodule Hris.Leave.TypeConfigHistory do
  @moduledoc "Riwayat perubahan konfigurasi cuti khusus (FR-21 §3.2), beralasan + pelaku."
  use Ecto.Schema
  import Ecto.Changeset

  schema "leave_type_config_history" do
    field :leave_type, :string
    field :old_values, :map, default: %{}
    field :new_values, :map, default: %{}
    field :reason, :string

    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:leave_type, :old_values, :new_values, :reason, :actor_id])
    |> validate_required([:leave_type, :reason])
    |> validate_length(:reason, max: 500)
  end
end
