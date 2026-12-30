defmodule Hris.Release do
  @moduledoc """
  Tugas release untuk deploy: migrasi + bootstrap, dijalankan
  `bin/server` di machine app sendiri setiap boot (bukan
  `release_command` Fly, yang butuh machine sementara dan kena
  batas 3 machine free plan).
  """

  require Logger

  alias Hris.Accounts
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

  1. Seed 3 shift produksi (Pagi/Sore/Malam) + template appraisal
     bawaan manufaktur (Sprint 15) + template onboarding bawaan
     manufaktur (Sprint 17) + template offboarding bawaan
     manufaktur (Sprint 18) + label 6 kategori reimbursement
     (Sprint 24 FR-24, hanya bila tabel kosong, tanpa
     tanggal/Tzdata) + baris konfigurasi kasbon kosong
     (Sprint 24 FR-25, belum dikonfigurasi, tanpa
     tanggal/Tzdata) — yang sudah ada tidak
     diubah/diduplikat, suntingan HR tidak ditimpa.
  2. Akun System Admin pertama dari secret `BOOTSTRAP_HR_EMAIL` +
     `BOOTSTRAP_HR_PASSWORD` (dipasang Riszkhy sendiri di Fly,
     tidak pernah lewat chat): dibuat/dikonfirmasi/dinaikkan ke
     peran `system_admin` (Sprint 10) dengan password dari secret. Tanpa kedua secret,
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
          Hris.Roles.seed_builtin!()
          Scheduling.seed_production_shifts!()
          Hris.Appraisal.seed_default_template!()
          Hris.Onboarding.seed_default_template!()
          Hris.Offboarding.seed_default_template!()
          Hris.Leave.seed_default_configs!()
          Hris.Reimbursements.seed_default_categories!()
          Hris.Loans.seed_default_config!()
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
      Logger.info("bootstrap: BOOTSTRAP_HR_* tidak terpasang, akun System Admin dilewati")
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
      Logger.info("bootstrap: akun System Admin #{user.email} dibuat")
      {:ok, user}
    else
      {:error, changeset} ->
        Logger.error(
          "bootstrap: gagal membuat akun System Admin #{email}: #{inspect(changeset.errors)}"
        )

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
      Logger.info("bootstrap: akun #{user.email} dikonfirmasi dan dinaikkan ke System Admin")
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
    admin = Hris.Roles.get_role_by_slug!("system_admin")

    user
    |> Ecto.Changeset.change(%{
      confirmed_at: user.confirmed_at || DateTime.utc_now(:second),
      role_id: admin.id,
      status: "aktif",
      must_change_password: false
    })
    |> Repo.update()
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
