defmodule Hris.Accounts.RolePermission do
  @moduledoc "Satu izin dalam matriks role (Sprint 10)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "role_permissions" do
    field :permission, :string
    belongs_to :role, Hris.Accounts.Role

    timestamps(type: :utc_datetime)
  end

  def changeset(role_permission, attrs) do
    role_permission
    |> cast(attrs, [:role_id, :permission])
    |> validate_required([:role_id, :permission])
    |> validate_inclusion(:permission, Hris.Authorization.permission_keys())
    |> unique_constraint([:role_id, :permission])
    |> foreign_key_constraint(:role_id)
  end
end
