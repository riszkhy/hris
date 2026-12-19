defmodule Hris.RateLimiterTest do
  # async: false — limiter adalah state global (ETS) dan config
  # enabled diubah selama test ini.
  use ExUnit.Case, async: false

  alias Hris.RateLimiter

  @ip "203.0.113.10"
  @ip2 "203.0.113.11"
  @email "hr@contoh.id"
  @t0 1_700_000_000

  setup do
    Application.put_env(:hris, RateLimiter, enabled: true)
    RateLimiter.reset_all()

    on_exit(fn ->
      Application.put_env(:hris, RateLimiter, enabled: false)
      RateLimiter.reset_all()
    end)

    :ok
  end

  defp fail_login(ip, email, now, times) do
    for _ <- 1..times, do: RateLimiter.record_login_failure(ip, email, now: now)
  end

  describe "login per email+IP" do
    test "5 gagal dalam 5 menit memblokir, jeda progresif, lalu lepas" do
      fail_login(@ip, @email, @t0, 4)
      assert :ok = RateLimiter.check_login(@ip, @email, now: @t0)

      fail_login(@ip, @email, @t0, 1)
      assert {:error, retry} = RateLimiter.check_login(@ip, @email, now: @t0)
      assert retry in 1..60

      # Setelah jeda 60 detik lewat boleh coba lagi.
      assert :ok = RateLimiter.check_login(@ip, @email, now: @t0 + 61)

      # Kegagalan berikutnya: jeda berlipat jadi ~120 detik.
      fail_login(@ip, @email, @t0 + 61, 1)
      assert {:error, retry2} = RateLimiter.check_login(@ip, @email, now: @t0 + 61)
      assert retry2 > 60
      assert {:error, _} = RateLimiter.check_login(@ip, @email, now: @t0 + 121)
      assert :ok = RateLimiter.check_login(@ip, @email, now: @t0 + 182)
    end

    test "setelah jendela 5 menit lewat hitungan bersih" do
      fail_login(@ip, @email, @t0, 5)
      assert {:error, _} = RateLimiter.check_login(@ip, @email, now: @t0)
      assert :ok = RateLimiter.check_login(@ip, @email, now: @t0 + 301)
    end

    test "email dan IP lain tidak ikut terblokir; email case-insensitive" do
      fail_login(@ip, @email, @t0, 5)

      assert {:error, _} = RateLimiter.check_login(@ip, "HR@Contoh.ID", now: @t0)
      assert :ok = RateLimiter.check_login(@ip, "lain@contoh.id", now: @t0)
      assert :ok = RateLimiter.check_login(@ip2, @email, now: @t0)
    end

    test "login sukses mereset hitungan email" do
      fail_login(@ip, @email, @t0, 5)
      assert {:error, _} = RateLimiter.check_login(@ip, @email, now: @t0)

      RateLimiter.reset_login(@email)
      assert :ok = RateLimiter.check_login(@ip, @email, now: @t0)
    end
  end

  describe "login per email dan per IP" do
    test "10 gagal per email dari IP berganti tetap memblokir email itu" do
      for i <- 1..10 do
        RateLimiter.record_login_failure("203.0.113.#{i}", @email, now: @t0)
      end

      assert {:error, _} = RateLimiter.check_login(@ip2, @email, now: @t0)
      assert :ok = RateLimiter.check_login(@ip2, "lain@contoh.id", now: @t0)
    end

    test "20 gagal per IP (credential stuffing) memblokir IP itu" do
      for i <- 1..20 do
        RateLimiter.record_login_failure(@ip, "user#{i}@contoh.id", now: @t0)
      end

      assert {:error, _} = RateLimiter.check_login(@ip, "baru@contoh.id", now: @t0)
      assert :ok = RateLimiter.check_login(@ip2, "baru@contoh.id", now: @t0)

      # Reset email tidak membuka blokir IP.
      RateLimiter.reset_login("baru@contoh.id")
      assert {:error, _} = RateLimiter.check_login(@ip, "baru@contoh.id", now: @t0)
    end
  end

  describe "registrasi per IP" do
    test "5 percobaan per jam, keenam ditolak, lepas setelah sejam" do
      for _ <- 1..5 do
        assert :ok = RateLimiter.check_and_record_registration(@ip, now: @t0)
      end

      assert {:error, retry} = RateLimiter.check_and_record_registration(@ip, now: @t0)
      assert retry in 1..3_600
      assert :ok = RateLimiter.check_and_record_registration(@ip2, now: @t0)
      assert :ok = RateLimiter.check_and_record_registration(@ip, now: @t0 + 3_601)
    end
  end

  describe "magic link per IP" do
    test "10 gagal dalam 5 menit memblokir sementara" do
      for _ <- 1..10, do: RateLimiter.record_magic_link_failure(@ip, now: @t0)

      assert {:error, _} = RateLimiter.check_magic_link(@ip, now: @t0)
      assert :ok = RateLimiter.check_magic_link(@ip2, now: @t0)
      assert :ok = RateLimiter.check_magic_link(@ip, now: @t0 + 61)
    end
  end

  describe "client_ip/2" do
    test "fly-client-ip valid menang atas remote_ip" do
      assert RateLimiter.client_ip([{"fly-client-ip", "198.51.100.7"}], {10, 0, 0, 1}) ==
               "198.51.100.7"
    end

    test "header tidak valid / tidak ada jatuh ke remote_ip" do
      assert RateLimiter.client_ip([{"fly-client-ip", "bukan-ip"}], {10, 0, 0, 1}) ==
               "10.0.0.1"

      assert RateLimiter.client_ip([], {10, 0, 0, 2}) == "10.0.0.2"
      assert RateLimiter.client_ip([], nil) == "unknown"
    end

    test "x-forwarded-for tidak dipercaya" do
      assert RateLimiter.client_ip([{"x-forwarded-for", "198.51.100.7"}], {10, 0, 0, 1}) ==
               "10.0.0.1"
    end
  end

  test "nonaktif: semua lolos" do
    Application.put_env(:hris, RateLimiter, enabled: false)
    fail_login(@ip, @email, @t0, 30)
    assert :ok = RateLimiter.check_login(@ip, @email, now: @t0)
    assert :ok = RateLimiter.check_and_record_registration(@ip, now: @t0)
  end
end
