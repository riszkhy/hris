defmodule HrisWeb.NotificationHooks do
  @moduledoc """
  Hook badge notifikasi real-time (FR-10 Sprint 12, spesifikasi
  §5.2): subscribe topik PubSub user login dan picu render ulang
  saat notifikasi baru / sudah dibaca, supaya badge lonceng di
  layout bergerak tanpa refresh. Dipasang di semua `live_session`
  terautentikasi sesudah `:require_authenticated`. Sumber badge
  tetap query di layout, jadi kegagalan PubSub tidak menggagalkan
  apa pun — badge benar lagi pada render berikutnya.
  """

  import Phoenix.Component
  import Phoenix.LiveView

  alias Hris.Notifications

  def on_mount(:default, _params, _session, socket) do
    user = socket.assigns[:current_scope] && socket.assigns.current_scope.user

    socket =
      if connected?(socket) && user do
        Phoenix.PubSub.subscribe(Hris.PubSub, Notifications.topic(user.id))

        socket
        |> assign(:notification_unread_count, Notifications.unread_count(user.id))
        |> attach_hook(:notifications, :handle_info, &handle_notification_info/2)
      else
        assign(socket, :notification_unread_count, 0)
      end

    {:cont, socket}
  end

  defp handle_notification_info({:notification_created, _user_id}, socket) do
    socket = refresh_count(socket)

    # Halaman /notifikasi ikut me-refresh daftarnya sendiri.
    if socket.view == HrisWeb.NotificationLive.Index do
      {:cont, socket}
    else
      {:halt, socket}
    end
  end

  defp handle_notification_info({:notifications_read, _user_id}, socket) do
    socket = refresh_count(socket)

    if socket.view == HrisWeb.NotificationLive.Index do
      {:cont, socket}
    else
      {:halt, socket}
    end
  end

  defp handle_notification_info(_message, socket), do: {:cont, socket}

  defp refresh_count(socket) do
    user = socket.assigns.current_scope.user
    count = Notifications.unread_count(user.id)

    for id <- ["sidebar-notifications", "mobile-notifications"] do
      Phoenix.LiveView.send_update(HrisWeb.NotificationBellComponent,
        id: id,
        unread_count: count
      )
    end

    assign(socket, :notification_unread_count, count)
  end
end
