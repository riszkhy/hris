defmodule Hris.Accounts.Role do
  @moduledoc "Role RBAC (Sprint 10): bawaan system_admin/hr/atasan/karyawan + custom."
  use Ecto.Schema
  import Ecto.Changeset

  schema "roles" do
    field :name, :string
    field :slug, :string
    field :builtin, :boolean, default: false

    has_many :permissions, Hris.Accounts.RolePermission
    has_many :users, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(role, attrs) do
    role
    |> cast(attrs, [:name, :slug])
    |> validate_required([:name, :slug])
    |> validate_format(:slug, ~r/^[a-z][a-z0-9_]*$/,
      message: "hanya huruf kecil, angka, dan garis bawah, diawali huruf"
    )
    |> validate_length(:name, max: 80)
    |> validate_length(:slug, max: 50)
    |> unique_constraint(:slug)
  end
end
