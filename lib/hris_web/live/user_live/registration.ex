defmodule HrisWeb.UserLive.Registration do
  use HrisWeb, :live_view

  alias Hris.Accounts
  alias Hris.Accounts.User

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

    {:ok, assign_form(socket, changeset), temporary_assigns: [form: nil]}
  end

  @impl true
  def handle_event("save", %{"user" => user_params}, socket) do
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

  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset =
      Accounts.change_user_registration(%User{}, user_params, validate_unique: false)

    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")
    assign(socket, form: form)
  end
end
