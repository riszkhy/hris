defmodule HrisWeb.RateLimitTest do
  # async: false — rate limiter state global + config enabled diubah.
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.AccountsFixtures

  alias Hris.RateLimiter

  setup do
    Application.put_env(:hris, RateLimiter, enabled: true)
    RateLimiter.reset_all()

    on_exit(fn ->
      Application.put_env(:hris, RateLimiter, enabled: false)
      RateLimiter.reset_all()
    end)

    :ok
  end

  test "login: setelah 5 gagal, password benar pun ditolak sementara", %{conn: conn} do
    user = user_fixture() |> set_password()

    for _ <- 1..5 do
      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"email" => user.email, "password" => "salah-terus-123"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
    end

    conn =
      post(conn, ~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => valid_user_password()}
      })

    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Terlalu banyak percobaan"
    refute get_session(conn, :user_token)
    assert redirected_to(conn) == ~p"/users/log-in"
  end

  test "login sukses mereset hitungan gagal", %{conn: conn} do
    user = user_fixture() |> set_password()

    for _ <- 1..4 do
      post(conn, ~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => "salah-terus-123"}
      })
    end

    conn =
      post(conn, ~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => valid_user_password()}
      })

    assert get_session(conn, :user_token)

    # 4 gagal lagi belum memblokir (hitungan mulai dari nol).
    for _ <- 1..4 do
      RateLimiter.record_login_failure("127.0.0.1", user.email)
    end

    assert :ok = RateLimiter.check_login("127.0.0.1", user.email)
  end

  test "registrasi: percobaan keenam dari IP sama dalam sejam ditolak", %{conn: conn} do
    for _ <- 1..5 do
      assert :ok = RateLimiter.check_and_record_registration("127.0.0.1")
    end

    {:ok, lv, _html} = live(conn, ~p"/users/register")

    html =
      lv
      |> form("#registration_form", user: valid_user_attributes())
      |> render_submit()

    assert html =~ "Terlalu banyak percobaan pendaftaran"
  end
end
