defmodule HrisWeb.UserLive.Registration do
  use HrisWeb, :live_view

  alias Hris.Accounts
  alias Hris.Accounts.User
  alias Hris.RateLimiter

  # Registrasi mandiri email + password (Sprint 10): akun masuk
  # status menunggu persetujuan System Admin, belum bisa login
  # sampai disetujui di Setting.

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm">
        <div class="text-center">
          <img
            src={~p"/images/icons/icon-192.png"}
            width="64"
            height="64"
            alt="HRIS"
            class="mx-auto mb-2 rounded-2xl"
          />
          <.header>
            Daftar akun
            <:subtitle>
              Sudah terdaftar?
              <.link navigate={~p"/users/log-in"} class="font-semibold text-brand hover:underline">
                Masuk
              </.link>
              ke akunmu.
            </:subtitle>
          </.header>
        </div>

        <.form for={@form} id="registration_form" phx-submit="save" phx-change="validate">
          <.input
            field={@form[:email]}
            type="email"
            label="Email"
            autocomplete="username"
            spellcheck="false"
            required
            phx-mounted={JS.focus()}
          />
          <.input
            field={@form[:password]}
            type="password"
            label="Password"
            autocomplete="new-password"
            spellcheck="false"
            required
          />
          <.input
            field={@form[:password_confirmation]}
            type="password"
            label="Konfirmasi password"
            autocomplete="new-password"
            spellcheck="false"
            required
          />

          <.button phx-disable-with="Membuat akun..." class="btn btn-primary min-h-11 w-full">
            Buat akun
          </.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: %{user: user}}} = socket)
      when not is_nil(user) do
    {:ok, redirect(socket, to: HrisWeb.UserAuth.signed_in_path(socket))}
  end

  def mount(_params, _session, socket) do
    changeset = Accounts.change_user_registration(%User{}, %{}, validate_unique: false)

    {:ok, socket |> assign(:client_ip, client_ip(socket)) |> assign_form(changeset),
     temporary_assigns: [form: nil]}
  end

  # IP klien untuk rate limit registrasi (fly-client-ip bila ada,
  # selain itu peer address koneksi LiveView).
  defp client_ip(socket) do
    headers = get_connect_info(socket, :x_headers) || []
    peer = get_connect_info(socket, :peer_data)
    RateLimiter.client_ip(headers, peer && peer.address)
  end

  @impl true
  def handle_event("save", %{"user" => user_params}, socket) do
    # Rate limit per IP sebelum bcrypt/DB: antrean approval dan CPU
    # tidak bisa dibanjiri registrasi spam.
    case RateLimiter.check_and_record_registration(socket.assigns.client_ip) do
      {:error, retry_after} ->
        menit = max(div(retry_after + 59, 60), 1)

        {:noreply,
         socket
         |> put_flash(
           :error,
           "Terlalu banyak percobaan pendaftaran. Coba lagi dalam #{menit} menit."
         )
         |> assign_form(Accounts.change_user_registration(%User{}, user_params))}

      :ok ->
        register(socket, user_params)
    end
  end

  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset =
      Accounts.change_user_registration(%User{}, user_params, validate_unique: false)

    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  defp register(socket, user_params) do
    case Accounts.register_user(user_params) do
      {:ok, _user} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Pendaftaran diterima. Akun Anda menunggu persetujuan System Admin sebelum bisa masuk."
         )
         |> push_navigate(to: ~p"/users/log-in")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")
    assign(socket, form: form)
  end
end
