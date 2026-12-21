defmodule HrisWeb.NotificationLive.Index do
  @moduledoc """
  Halaman /notifikasi (FR-10 Sprint 12, spesifikasi §5.3): daftar
  notifikasi milik sendiri (ditegakkan query per penerima, bukan
  permission modul), filter Semua/Belum dibaca, muat lagi 20 per
  halaman, klik = tandai dibaca + navigasi ke tautannya, tandai
  semua dibaca, dan preferensi email per kategori. Badge bergerak
  real-time lewat `HrisWeb.NotificationHooks`.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Notifications
  alias Hris.Notifications.Notification

  @page_size 20

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Notifikasi")
     |> assign(:filter, :all)
     |> assign(:limit, @page_size)
     |> reload()}
  end

  defp user(socket), do: socket.assigns.current_scope.user

  defp reload(socket) do
    user = user(socket)

    notifications =
      Notifications.list_for_user(user.id,
        unread: socket.assigns.filter == :unread,
        limit: socket.assigns.limit + 1
      )

    socket
    |> assign(:notifications, Enum.take(notifications, socket.assigns.limit))
    |> assign(:has_more, length(notifications) > socket.assigns.limit)
    |> assign(:unread_count, Notifications.unread_count(user.id))
    |> assign(:email_preferences, Notifications.email_preferences(user.id))
    |> assign(:mailer_configured, Notifications.mailer_configured?())
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) do
    filter = if filter == "unread", do: :unread, else: :all
    {:noreply, socket |> assign(:filter, filter) |> assign(:limit, @page_size) |> reload()}
  end

  def handle_event("load_more", _params, socket) do
    {:noreply, socket |> assign(:limit, socket.assigns.limit + @page_size) |> reload()}
  end

  def handle_event("open", %{"id" => id}, socket) do
    user = user(socket)
    notification = Enum.find(socket.assigns.notifications, &(to_string(&1.id) == id))

    {:ok, _count} = Notifications.mark_read(user.id, String.to_integer(id))

    socket = reload(socket)

    if notification && notification.path do
      {:noreply, push_navigate(socket, to: notification.path)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("mark_all_read", _params, socket) do
    {:ok, _count} = Notifications.mark_all_read(user(socket).id)
    {:noreply, reload(socket)}
  end

  def handle_event("toggle_email_preference", %{"category" => category}, socket) do
    user = user(socket)
    enabled = not Map.get(socket.assigns.email_preferences, category, true)
    {:ok, _preference} = Notifications.set_email_preference(user.id, category, enabled)
    {:noreply, reload(socket)}
  end

  @impl true
  def handle_info({:notification_created, _user_id}, socket) do
    {:noreply, reload(socket)}
  end

  def handle_info({:notifications_read, _user_id}, socket) do
    {:noreply, reload(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp relative_time(%DateTime{} = inserted_at) do
    seconds = DateTime.diff(DateTime.utc_now(:second), inserted_at, :second)

    cond do
      seconds < 60 -> "baru saja"
      seconds < 3_600 -> "#{div(seconds, 60)} menit lalu"
      seconds < 86_400 -> "#{div(seconds, 3_600)} jam lalu"
      seconds < 30 * 86_400 -> "#{div(seconds, 86_400)} hari lalu"
      true -> Attendance.format_jakarta_datetime(inserted_at) <> " WIB"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/notifikasi">
      <.header>
        Notifikasi
        <:subtitle>
          Kabar approval, keputusan, dan pengingat untuk Anda.
          <span :if={@unread_count > 0} id="unread-summary">
            {@unread_count} belum dibaca.
          </span>
        </:subtitle>
      </.header>

      <div class="mt-4 flex flex-wrap items-center gap-2">
        <div class="tabs tabs-box" role="tablist" aria-label="Filter notifikasi">
          <button
            type="button"
            id="filter-all"
            phx-click="filter"
            phx-value-filter="all"
            class={["tab min-h-11", @filter == :all && "tab-active"]}
          >
            Semua
          </button>
          <button
            type="button"
            id="filter-unread"
            phx-click="filter"
            phx-value-filter="unread"
            class={["tab min-h-11", @filter == :unread && "tab-active"]}
          >
            Belum dibaca
          </button>
        </div>
        <button
          :if={@unread_count > 0}
          type="button"
          id="mark-all-read"
          phx-click="mark_all_read"
          class="btn btn-sm btn-outline ms-auto min-h-11"
        >
          Tandai semua dibaca
        </button>
      </div>

      <div :if={@notifications == []} id="notifications-empty" class="card bg-base-200 mt-4 p-4">
        <p class="font-semibold">Belum ada notifikasi.</p>
        <p :if={@filter == :unread}>Semua notifikasi sudah dibaca.</p>
      </div>

      <div id="notification-list" class="mt-4 space-y-3">
        <article
          :for={notification <- @notifications}
          id={"notification-#{notification.id}"}
          class={[
            "rounded-box p-4 ring-1 ring-base-300",
            is_nil(notification.read_at) && "bg-warning/10"
          ]}
        >
          <button
            type="button"
            id={"open-notification-#{notification.id}"}
            phx-click="open"
            phx-value-id={notification.id}
            class="block w-full text-left"
          >
            <p class="flex flex-wrap items-center gap-2">
              <span
                :if={is_nil(notification.read_at)}
                class="inline-block size-2.5 shrink-0 rounded-full bg-yellow-400"
                aria-label="Belum dibaca"
              ></span>
              <span class="font-semibold">{notification.title}</span>
              <span class="badge badge-outline badge-sm">
                {Notification.category_label(notification.category)}
              </span>
              <span
                class="ms-auto text-xs text-base-content/60"
                title={Attendance.format_jakarta_datetime(notification.inserted_at) <> " WIB"}
              >
                {relative_time(notification.inserted_at)}
              </span>
            </p>
            <p class="mt-1 text-sm leading-6">{notification.body}</p>
          </button>
        </article>
      </div>

      <button
        :if={@has_more}
        type="button"
        id="load-more-notifications"
        phx-click="load_more"
        class="btn btn-outline mt-4 min-h-11 w-full"
      >
        Muat lagi
      </button>

      <section id="email-preferences" class="mt-8">
        <h2 class="text-lg font-semibold leading-7">Preferensi email</h2>
        <p class="mt-1 text-sm leading-6 text-base-content/70">
          Notifikasi di dalam aplikasi selalu tampil; saklar ini hanya untuk email.
        </p>
        <p :if={not @mailer_configured} id="mailer-not-configured" class="alert alert-warning mt-3">
          Email belum aktif di server; notifikasi tetap tampil di sini.
        </p>

        <ul class="mt-3 divide-y divide-base-300 rounded-box ring-1 ring-base-300">
          <li
            :for={category <- Notifications.categories()}
            class="flex min-h-14 items-center gap-3 px-4 py-2"
          >
            <span class="font-medium">{Notification.category_label(category)}</span>
            <button
              type="button"
              id={"email-preference-#{category}"}
              phx-click="toggle_email_preference"
              phx-value-category={category}
              role="switch"
              aria-checked={to_string(@email_preferences[category])}
              aria-label={"Email kategori #{Notification.category_label(category)}"}
              class={[
                "btn btn-sm ms-auto min-h-11",
                if(@email_preferences[category], do: "btn-primary", else: "btn-outline")
              ]}
            >
              {if @email_preferences[category], do: "Aktif", else: "Mati"}
            </button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
