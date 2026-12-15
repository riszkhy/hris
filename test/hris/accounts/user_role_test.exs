defmodule Hris.Accounts.UserRoleTest do
  use Hris.DataCase, async: true

  alias Hris.Accounts.User

  test "user baru default status menunggu persetujuan" do
    assert %User{}.status == "menunggu_persetujuan"
    assert %User{}.must_change_password == false
  end

  test "role_id_changeset menerima role_id, menolak kosong" do
    assert User.role_id_changeset(%User{}, %{role_id: 1}).valid?
    changeset = User.role_id_changeset(%User{}, %{})
    refute changeset.valid?
    assert %{role_id: [_]} = errors_on(changeset)
  end

  test "status_changeset hanya status yang dikenal" do
    for status <- User.statuses() do
      assert User.status_changeset(%User{}, %{status: status}).valid?
    end

    refute User.status_changeset(%User{}, %{status: "bebas"}).valid?
  end

  test "registration changeset tidak cast role/status" do
    changeset =
      User.registration_changeset(
        %User{},
        %{
          email: "a@example.com",
          password: "password-panjang",
          password_confirmation: "password-panjang",
          role_id: 999,
          status: "aktif"
        },
        validate_unique: false
      )

    assert Ecto.Changeset.get_field(changeset, :role_id) == nil
    assert Ecto.Changeset.get_field(changeset, :status) == "menunggu_persetujuan"
  end
end
