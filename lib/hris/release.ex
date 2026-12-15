defmodule Hris.Release do
  @moduledoc """
  Tugas release untuk deploy: migrasi + bootstrap, dijalankan
  `bin/server` di machine app sendiri setiap boot (bukan
  `release_command` Fly, yang butuh machine sementara dan kena
  batas 3 machine free plan).
  """

  require Logger

  alias Hris.Accounts
  alias Hris.Accounts.User
  alias Hris.Repo
  alias Hris.Scheduling

  @app :hris

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Bootstrap idempoten setiap boot (disetujui Riszkhy 16 Des 2026):

  1. Seed 3 shift produksi (Pagi/Sore/Malam) — yang sudah ada
     tidak diubah/diduplikat.
  2. Akun HR pertama dari secret `BOOTSTRAP_HR_EMAIL` +
     `BOOTSTRAP_HR_PASSWORD` (dipasang Riszkhy sendiri di Fly,
     tidak pernah lewat chat): dibuat/dikonfirmasi/dinaikkan ke
     peran `hr` dengan password dari secret. Tanpa kedua secret,
     langkah ini tidak melakukan apa-apa. Hapus kedua secret
     setelah login pertama berhasil.

  Password tidak pernah ditulis ke log; log hanya menyebut email
  dan tindakan.
  """
  def bootstrap do
    load_app()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _repo ->
          Scheduling.seed_production_shifts!()
          bootstrap_hr()
        end)
    end

    :ok
  end

  defp bootstrap_hr do
    email = System.get_env("BOOTSTRAP_HR_EMAIL")
    password = System.get_env("BOOTSTRAP_HR_PASSWORD")

    if present?(email) and present?(password) do
      email = String.trim(email)

      case Accounts.get_user_by_email(email) do
        nil -> create_hr(email, password)
        user -> promote_hr(user, password)
      end
    else
      Logger.info("bootstrap: BOOTSTRAP_HR_* tidak terpasang, akun HR dilewati")
      :skipped
    end
  end

  defp create_hr(email, password) do
    with {:ok, user} <-
           Accounts.register_user(%{
             email: email,
             password: password,
             password_confirmation: password
           }),
         {:ok, user} <- confirm_and_promote(user) do
      Logger.info("bootstrap: akun HR #{user.email} dibuat")
      {:ok, user}
    else
      {:error, changeset} ->
        Logger.error("bootstrap: gagal membuat akun HR #{email}: #{inspect(changeset.errors)}")

        {:error, changeset}
    end
  end

  defp promote_hr(user, password) do
    with {:ok, {user, _expired_tokens}} <-
           Accounts.update_user_password(user, %{
             password: password,
             password_confirmation: password
           }),
         {:ok, user} <- confirm_and_promote(user) do
      Logger.info("bootstrap: akun #{user.email} dikonfirmasi dan dinaikkan ke HR")
      {:ok, user}
    else
      {:error, changeset} ->
        Logger.error(
          "bootstrap: gagal menaikkan akun #{user.email}: #{inspect(changeset.errors)}"
        )

        {:error, changeset}
    end
  end

  defp confirm_and_promote(user) do
    with {:ok, user} <- user |> User.confirm_changeset() |> Repo.update() do
      user |> User.role_changeset(%{role: "hr"}) |> Repo.update()
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
