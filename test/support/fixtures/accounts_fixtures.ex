defmodule Hris.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Hris.Accounts` context.
  """

  import Ecto.Query

  alias Hris.Accounts
  alias Hris.Accounts.Scope

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"
  def valid_user_password, do: "hello world!"

  def valid_user_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      email: unique_user_email(),
      password: valid_user_password(),
      password_confirmation: valid_user_password()
    })
  end

  # User belum terkonfirmasi tanpa password (jalur magic link lama,
  # masih dipakai test token/konfirmasi). Registrasi UI sekarang
  # email + password lewat Accounts.register_user/1.
  def unconfirmed_user_fixture(attrs \\ %{}) do
    email = Map.get(attrs, :email) || Map.get(attrs, "email") || unique_user_email()

    Hris.Roles.seed_builtin!()
    karyawan = Hris.Roles.get_role_by_slug!("karyawan")

    Hris.Repo.insert!(%Accounts.User{email: email, role_id: karyawan.id, status: "aktif"})
    |> Hris.Authorization.preload_user()
  end

  def user_fixture(attrs \\ %{}) do
    {:ok, user} =
      attrs
      |> valid_user_attributes()
      |> Accounts.register_user()

    # Registrasi mandiri sekarang menunggu persetujuan; fixture
    # mengaktifkan langsung (setara sudah disetujui admin).
    {:ok, user} =
      user
      |> Ecto.Changeset.change(%{
        confirmed_at: DateTime.utc_now(:second),
        status: "aktif"
      })
      |> Hris.Repo.update()

    user = Hris.Authorization.preload_user(user)
    %{user | authenticated_at: DateTime.utc_now(:second)}
  end

  def user_scope_fixture do
    user = user_fixture()
    user_scope_fixture(user)
  end

  def user_scope_fixture(user) do
    Scope.for_user(user)
  end

  def set_password(user) do
    {:ok, {user, _expired_tokens}} =
      Accounts.update_user_password(user, %{password: valid_user_password()})

    user
  end

  def extract_user_token(fun) do
    {:ok, captured_email} = fun.(&"[TOKEN]#{&1}[TOKEN]")
    [_, token | _] = String.split(captured_email.text_body, "[TOKEN]")
    token
  end

  def override_token_authenticated_at(token, authenticated_at) when is_binary(token) do
    Hris.Repo.update_all(
      from(t in Accounts.UserToken,
        where: t.token == ^token
      ),
      set: [authenticated_at: authenticated_at]
    )
  end

  def generate_user_magic_link_token(user) do
    {encoded_token, user_token} = Accounts.UserToken.build_email_token(user, "login")
    Hris.Repo.insert!(user_token)
    {encoded_token, user_token.token}
  end

  def offset_user_token(token, amount_to_add, unit) do
    dt = DateTime.add(DateTime.utc_now(:second), amount_to_add, unit)

    Hris.Repo.update_all(
      from(ut in Accounts.UserToken, where: ut.token == ^token),
      set: [inserted_at: dt, authenticated_at: dt]
    )
  end
end
