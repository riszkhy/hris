defmodule Hris.Repo.Migrations.AddRoleToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :role, :string, default: "karyawan", null: false
    end

    create constraint(:users, :users_role_must_be_valid,
             check: "role IN ('hr', 'atasan', 'karyawan')"
           )
  end
end
