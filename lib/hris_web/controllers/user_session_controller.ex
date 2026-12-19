defmodule HrisWeb.UserSessionController do
  use HrisWeb, :controller

  alias Hris.Accounts
  alias Hris.RateLimiter
  alias HrisWeb.UserAuth

  def create(conn, %{"_action" => "confirmed"} = params) do
    create(conn, params, "User confirmed successfully.")
  end

  def create(conn, params) do
    create(conn, params, "Welcome back!")
  end

  # magic link login (rate limit per IP: token ditebak pun dibatasi)
  defp create(conn, %{"user" => %{"token" => token} = user_params}, info, _opts) do
    ip = client_ip(conn)

    case RateLimiter.check_magic_link(ip) do
      {:error, retry_after} ->
        conn
        |> put_flash(:error, rate_limited_message(retry_after))
        |> redirect(to: ~p"/users/log-in")

      :ok ->
        case Accounts.login_user_by_magic_link(token) do
          {:ok, {user, tokens_to_disconnect}} ->
            UserAuth.disconnect_sessions(tokens_to_disconnect)

            conn
            |> put_flash(:info, info)
            |> UserAuth.log_in_user(user, user_params)

          _ ->
            RateLimiter.record_magic_link_failure(ip)

            conn
            |> put_flash(:error, "The link is invalid or it has expired.")
            |> redirect(to: ~p"/users/log-in")
        end
    end
  end

  # email + password login
  defp create(conn, %{"user" => user_params}, info, opts) do
    %{"email" => email, "password" => password} = user_params
    ip = client_ip(conn)

    # Rate limit diperiksa sebelum bcrypt supaya banjir percobaan
    # tidak membebani CPU. Pesannya generik dan berlaku sama untuk
    # email terdaftar/tidak, jadi bukan enumerasi.
    with :ok <- check_login_rate_limit(ip, email, opts) do
      user = Accounts.get_user_by_email_and_password(email, password)

      cond do
        user && user.status == "aktif" ->
          RateLimiter.reset_login(email)

          conn
          |> put_flash(:info, info)
          |> UserAuth.log_in_user(user, user_params)

        user && user.status == "menunggu_persetujuan" ->
          # Password benar: bukan kegagalan, hitungan email direset.
          RateLimiter.reset_login(email)

          conn
          |> put_flash(
            :error,
            "Akun Anda menunggu persetujuan System Admin. Anda belum bisa masuk."
          )
          |> redirect(to: ~p"/users/log-in")

        user ->
          RateLimiter.reset_login(email)

          conn
          |> put_flash(:error, "Akun Anda tidak aktif. Hubungi System Admin.")
          |> redirect(to: ~p"/users/log-in")

        true ->
          RateLimiter.record_login_failure(ip, email)

          # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
          conn
          |> put_flash(:error, "Invalid email or password")
          |> put_flash(:email, String.slice(email, 0, 160))
          |> redirect(to: ~p"/users/log-in")
      end
    else
      {:error, retry_after} ->
        conn
        |> put_flash(:error, rate_limited_message(retry_after))
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/users/log-in")
    end
  end

  defp create(conn, params, info), do: create(conn, params, info, [])

  # Jalur ganti password (sudah login + sudo mode) tidak kena rate
  # limit login; penanda diteruskan lewat opts.
  defp check_login_rate_limit(_ip, _email, skip_rate_limit: true), do: :ok
  defp check_login_rate_limit(ip, email, _opts), do: RateLimiter.check_login(ip, email)

  defp client_ip(conn), do: RateLimiter.client_ip(conn.req_headers, conn.remote_ip)

  defp rate_limited_message(retry_after) do
    menit = max(div(retry_after + 59, 60), 1)
    "Terlalu banyak percobaan. Coba lagi dalam #{menit} menit."
  end

  def update_password(conn, %{"user" => user_params} = params) do
    user = conn.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)
    {:ok, {_user, expired_tokens}} = Accounts.update_user_password(user, user_params)

    # disconnect all existing LiveViews with old sessions
    UserAuth.disconnect_sessions(expired_tokens)

    conn
    |> put_session(:user_return_to, ~p"/users/settings")
    |> create(params, "Password updated successfully!", skip_rate_limit: true)
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end
end
