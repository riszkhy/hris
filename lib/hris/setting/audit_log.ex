defmodule Hris.Setting.AuditLog do
  @moduledoc "Audit perubahan Setting (Sprint 10): actor, action, target, lama -> baru."
  use Ecto.Schema
  import Ecto.Changeset

  schema "setting_audit_logs" do
    field :action, :string
    field :target, :string
    field :detail, :map, default: %{}

    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(audit_log, attrs) do
    audit_log
    |> cast(attrs, [:actor_id, :action, :target, :detail])
    |> validate_required([:action, :target])
  end
end
