defmodule HrisWeb.UserLive.Login do
  use HrisWeb, :live_view

  # Login email + password saja. Form magic link disembunyikan
  # (keputusan Riszkhy, 16 Des 2026) karena mailer produksi belum
  # terkonfigurasi; jalur token di backend tidak dihapus.

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm space-y-4">
        <div class="text-center">
          <img
            src={~p"/images/icons/icon-192.png"}
            width="64"
            height="64"
            alt="HRIS"
            class="mx-auto mb-2 rounded-2xl"
          />
          <.header>
            <p>Masuk</p>
            <:subtitle>
              <%= if @current_scope do %>
                Masuk ulang untuk melakukan tindakan sensitif pada akunmu.
              <% else %>
                Belum punya akun? <.link
                  navigate={~p"/users/register"}
                  class="font-semibold text-brand hover:underline"
                  phx-no-format
                >Daftar</.link> sekarang.
              <% end %>
            </:subtitle>
          </.header>
        </div>

        <.form
          :let={f}
          for={@form}
          id="login_form_password"
          action={~p"/users/log-in"}
          phx-submit="submit_password"
          phx-trigger-action={@trigger_submit}
        >
          <.input
            readonly={!!@current_scope}
            field={f[:email]}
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
            autocomplete="current-password"
            spellcheck="false"
            required
          />
          <.button
            class="btn btn-primary min-h-11 w-full"
            name={@form[:remember_me].name}
            value="true"
          >
            Masuk dan tetap masuk <span aria-hidden="true">→</span>
          </.button>
          <.button class="btn btn-primary btn-soft min-h-11 w-full mt-2">
            Masuk kali ini saja
          </.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    form = to_form(%{"email" => email}, as: "user")

    {:ok, assign(socket, form: form, trigger_submit: false)}
  end

  @impl true
  def handle_event("submit_password", _params, socket) do
    {:noreply, assign(socket, :trigger_submit, true)}
  end
end
