defmodule HrisWeb.NotificationBellComponent do
  @moduledoc """
  Lonceng notifikasi + badge belum dibaca (FR-10 Sprint 12).
  LiveComponent supaya badge bisa bergerak real-time: hook
  `HrisWeb.NotificationHooks` mengirim `send_update` saat PubSub
  kabar baru/dibaca masuk (layout function component tidak
  ter-render ulang hanya dari assign hook). Badge maks tampil
  `99+`, tidak tampil bila 0.
  """
  use HrisWeb, :live_component

  alias Hris.Notifications

  @impl true
  def update(assigns, socket) do
    unread_count =
      cond do
        Map.has_key?(assigns, :unread_count) -> assigns.unread_count
        socket.assigns[:user_id] -> Notifications.unread_count(socket.assigns.user_id)
        assigns[:user_id] -> Notifications.unread_count(assigns.user_id)
        true -> 0
      end

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:unread_count, unread_count)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <span class="contents">
      <.link
        navigate={~p"/notifikasi"}
        id={@id}
        class={@class}
        title="Notifikasi"
        aria-label={
          if @unread_count > 0,
            do: "Notifikasi, #{@unread_count} belum dibaca",
            else: "Notifikasi"
        }
      >
        <.icon name="hero-bell" class="size-5 shrink-0" />
        <span
          :if={@unread_count > 0}
          id={"#{@id}-badge"}
          class="sidebar-bell-badge badge badge-warning badge-sm absolute -top-0.5 -right-0.5 px-1"
        >
          {if @unread_count > 99, do: "99+", else: @unread_count}
        </span>
      </.link>
    </span>
    """
  end
end
