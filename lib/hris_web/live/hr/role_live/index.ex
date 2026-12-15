defmodule HrisWeb.Hr.RoleLive.Index do
  use HrisWeb, :live_view

  alias Hris.Accounts

  @role_options [{"HR", "hr"}, {"Atasan", "atasan"}, {"Karyawan", "karyawan"}]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Peran Pengguna")
     |> assign(:role_options, @role_options)
     |> stream(:users, Accounts.list_users())}
  end

  @impl true
  def handle_event("change_role", %{"user_id" => user_id, "role" => role}, socket) do
    actor = socket.assigns.current_scope.user
    user = Accounts.get_user!(user_id)

    case Accounts.update_user_role(actor, user, %{"role" => role}) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> put_flash(:info, "Peran #{updated.email} diubah menjadi #{updated.role}.")
         |> stream_insert(:users, updated)}

      {:error, :cannot_change_own_role} ->
        {:noreply, put_flash(socket, :error, "Anda tidak dapat mengubah peran Anda sendiri.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Peran tidak valid.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/peran">
      <.header>
        Peran Pengguna
        <:subtitle>
          Penetapan peran oleh HR (FR-01). Peran Anda sendiri tidak dapat diubah di sini.
        </:subtitle>
      </.header>

      <.table id="users" rows={@streams.users}>
        <:col :let={{_id, user}} label="Email">{user.email}</:col>
        <:col :let={{_id, user}} label="Peran saat ini">
          <span class="badge badge-outline">{user.role}</span>
        </:col>
        <:action :let={{_id, user}}>
          <.form
            for={%{}}
            as={:role_change}
            id={"role-form-#{user.id}"}
            phx-submit="change_role"
            class="flex items-end gap-2"
          >
            <input type="hidden" name="user_id" value={user.id} />
            <.input
              name="role"
              value={user.role}
              type="select"
              label="Ubah peran"
              options={@role_options}
              disabled={user.id == @current_scope.user.id}
            />
            <.button
              variant="primary"
              phx-disable-with="Menyimpan..."
              disabled={user.id == @current_scope.user.id}
            >
              Simpan
            </.button>
          </.form>
        </:action>
      </.table>
    </Layouts.app>
    """
  end
end
