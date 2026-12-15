defmodule HrisWeb.UserLive.ChangePassword do
  @moduledoc "Wajib ganti password sementara dari System Admin (Sprint 10)."
  use HrisWeb, :live_view

  alias Hris.Accounts

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    form = to_form(Accounts.change_user_password(user), as: "user")
    {:ok, assign(socket, form: form, page_title: "Ganti Password")}
  end

  @impl true
  def handle_event("save", %{"user" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Accounts.change_own_password(user, params) do
      {:ok, _user} ->
        {:noreply,
         socket
         |> put_flash(:info, "Password berhasil diganti. Selamat datang di HRIS.")
         |> redirect(to: ~p"/")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "user"))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm">
        <.header>
          Ganti Password
          <:subtitle>
            Password sementara dari System Admin wajib diganti sebelum melanjutkan.
          </:subtitle>
        </.header>

        <.form for={@form} id="change-password-form" phx-submit="save" class="mt-4 space-y-2">
          <.input
            field={@form[:password]}
            type="password"
            label="Password baru"
            autocomplete="new-password"
            required
            phx-mounted={JS.focus()}
          />
          <.input
            field={@form[:password_confirmation]}
            type="password"
            label="Konfirmasi password baru"
            autocomplete="new-password"
            required
          />
          <.button class="btn btn-primary min-h-11 w-full" phx-disable-with="Menyimpan...">
            Simpan password baru
          </.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
