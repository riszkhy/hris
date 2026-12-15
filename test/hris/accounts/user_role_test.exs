defmodule Hris.Accounts.UserRoleTest do
  use Hris.DataCase, async: true

  alias Hris.Accounts.User

  test "new users default to karyawan role" do
    assert %User{}.role == "karyawan"
  end

  test "role_changeset accepts hr, atasan, karyawan" do
    for role <- ~w(hr atasan karyawan) do
      changeset = User.role_changeset(%User{}, %{role: role})
      assert changeset.valid?, "expected role #{role} to be valid"
    end
  end

  test "role_changeset rejects unknown roles" do
    changeset = User.role_changeset(%User{}, %{role: "admin"})
    refute changeset.valid?
    assert %{role: [_]} = errors_on(changeset)
  end

  test "registration changeset does not cast role" do
    changeset =
      User.email_changeset(%User{}, %{email: "a@example.com", role: "hr"}, validate_unique: false)

    assert Ecto.Changeset.get_field(changeset, :role) == "karyawan"
  end
end
