defmodule Hris.ReleaseBootstrapTest do
  use Hris.DataCase, async: false

  import ExUnit.CaptureLog

  alias Hris.Accounts
  alias Hris.Scheduling

  @email "hr-pertama@example.com"
  @password "password-bootstrap-kuat"

  setup do
    previous_level = Logger.level()
    Logger.configure(level: :info)

    on_exit(fn ->
      Logger.configure(level: previous_level)
      System.delete_env("BOOTSTRAP_HR_EMAIL")
      System.delete_env("BOOTSTRAP_HR_PASSWORD")
    end)

    :ok
  end

  test "tanpa secret: seed shift saja, tidak membuat user" do
    System.delete_env("BOOTSTRAP_HR_EMAIL")
    System.delete_env("BOOTSTRAP_HR_PASSWORD")

    assert :ok = Hris.Release.bootstrap()

    assert length(Scheduling.list_shifts()) == 3
    assert Accounts.get_user_by_email(@email) == nil
  end

  test "dengan secret: membuat akun System Admin terkonfirmasi yang bisa login password" do
    System.put_env("BOOTSTRAP_HR_EMAIL", @email)
    System.put_env("BOOTSTRAP_HR_PASSWORD", @password)

    log = capture_log([level: :info], fn -> assert :ok = Hris.Release.bootstrap() end)

    user = Accounts.get_user_by_email_and_password(@email, @password)
    assert user.role.slug == "system_admin"
    assert user.confirmed_at
    assert log =~ @email
    refute log =~ @password
  end

  test "dijalankan dua kali tidak menduplikat user/shift" do
    System.put_env("BOOTSTRAP_HR_EMAIL", @email)
    System.put_env("BOOTSTRAP_HR_PASSWORD", @password)

    assert :ok = Hris.Release.bootstrap()
    assert :ok = Hris.Release.bootstrap()

    assert length(Scheduling.list_shifts()) == 3
    assert Repo.aggregate(Accounts.User, :count) == 1
    assert Accounts.get_user_by_email_and_password(@email, @password).role.slug == "system_admin"
  end

  test "user yang sudah ada dinaikkan ke System Admin dan password di-set dari secret" do
    {:ok, _user} =
      Accounts.register_user(%{
        email: @email,
        password: "password-lama-sekali",
        password_confirmation: "password-lama-sekali"
      })

    System.put_env("BOOTSTRAP_HR_EMAIL", @email)
    System.put_env("BOOTSTRAP_HR_PASSWORD", @password)

    assert :ok = Hris.Release.bootstrap()

    user = Accounts.get_user_by_email_and_password(@email, @password)
    assert user.role.slug == "system_admin"
    assert user.confirmed_at
  end

  test "bootstrap tidak crash saat tzdata belum start (regresi crash boot live)" do
    System.delete_env("BOOTSTRAP_HR_EMAIL")
    System.delete_env("BOOTSTRAP_HR_PASSWORD")

    previous = Application.get_env(:elixir, :time_zone_database)
    Application.put_env(:elixir, :time_zone_database, Hris.UnavailableTimeZoneDatabase)
    on_exit(fn -> Application.put_env(:elixir, :time_zone_database, previous) end)

    assert :ok = Hris.Release.bootstrap()
    assert length(Scheduling.list_shifts()) == 3
  end
end
