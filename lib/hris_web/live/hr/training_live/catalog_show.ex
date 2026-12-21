defmodule HrisWeb.Hr.TrainingLive.CatalogShow do
  @moduledoc """
  Detail katalog pelatihan HR (FR-14 Sprint 16 §3, §9.1): rincian
  katalog + cakupan wajib + daftar sesi katalog. Ubah/nonaktif/
  hapus (hanya katalog tanpa sesi) untuk `training.manage`.
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.Training
  alias Hris.Training.Catalog

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Training.get_catalog(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Katalog pelatihan tidak ditemukan.")
         |> redirect(to: ~p"/hr/pelatihan")}

      catalog ->
        {:ok,
         socket
         |> assign(:page_title, catalog.title)
         |> assign(:can_manage, Training.can_manage?(socket.assigns.current_scope.user))
         |> assign(:catalog, catalog)
         |> load_sessions()}
    end
  end

  defp load_sessions(socket) do
    sessions = Training.list_sessions(catalog_id: socket.assigns.catalog.id)

    assign(socket,
      sessions: sessions,
      counts: Training.participant_counts(Enum.map(sessions, & &1.id)),
      now: Hris.Attendance.utc_now()
    )
  end

  @impl true
  def handle_event("toggle_active", _params, socket) do
    user = socket.assigns.current_scope.user
    catalog = socket.assigns.catalog

    case Training.update_catalog(user, catalog, %{"active" => not catalog.active}) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:catalog, updated)
         |> put_flash(
           :info,
           if(updated.active,
             do: "Katalog diaktifkan kembali.",
             else: "Katalog dinonaktifkan; sesi lama tetap terbaca, sesi baru tidak bisa dibuat."
           )
         )}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("delete", _params, socket) do
    user = socket.assigns.current_scope.user

    case Training.delete_catalog(user, socket.assigns.catalog) do
      {:ok, _catalog} ->
        {:noreply,
         socket
         |> put_flash(:info, "Katalog pelatihan dihapus.")
         |> push_navigate(to: ~p"/hr/pelatihan")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/pelatihan">
      <.header>
        {@catalog.title}
        <:subtitle>
          {Catalog.category_label(@catalog.category)} · Penyelenggara {Catalog.provider_label(
            @catalog
          )}
        </:subtitle>
        <:actions>
          <.link
            :if={@can_manage}
            navigate={~p"/hr/pelatihan/katalog/#{@catalog.id}/edit"}
            id="training-catalog-edit"
            class="btn btn-outline min-h-11"
          >
            Ubah katalog
          </.link>
        </:actions>
      </.header>

      <section id="training-catalog-detail" class="rounded-box bg-base-200/60 p-4">
        <div class="flex flex-wrap gap-1">
          <.catalog_badges catalog={@catalog} />
        </div>
        <p :if={@catalog.description} class="mt-3 text-sm whitespace-pre-line">
          {@catalog.description}
        </p>
        <dl class="mt-3 grid gap-2 text-sm sm:grid-cols-2">
          <div>
            <dt class="opacity-70">Sertifikat</dt>
            <dd>
              {if @catalog.has_certificate, do: "Ya", else: "Tidak"}
              <span :if={@catalog.certificate_validity_months}>
                · masa berlaku {@catalog.certificate_validity_months} bulan
              </span>
              <span :if={@catalog.has_certificate and is_nil(@catalog.certificate_validity_months)}>
                · tanpa kedaluwarsa
              </span>
            </dd>
          </div>
          <div :if={@catalog.is_mandatory}>
            <dt class="opacity-70">Cakupan wajib</dt>
            <dd>{Training.scope_label(@catalog)}</dd>
          </div>
        </dl>

        <div :if={@can_manage} class="mt-4 flex flex-wrap gap-2">
          <.link
            :if={@catalog.active}
            navigate={~p"/hr/pelatihan/sesi/baru?catalog_id=#{@catalog.id}"}
            id="training-catalog-new-session"
            class="btn btn-primary min-h-11"
          >
            Buat sesi dari katalog ini
          </.link>
          <button
            type="button"
            phx-click="toggle_active"
            id="training-catalog-toggle-active"
            class="btn btn-outline min-h-11"
          >
            {if @catalog.active, do: "Nonaktifkan katalog", else: "Aktifkan katalog"}
          </button>
          <button
            :if={@sessions == []}
            type="button"
            phx-click="delete"
            data-confirm="Hapus katalog ini? Katalog tanpa sesi boleh dihapus permanen."
            id="training-catalog-delete"
            class="btn btn-error btn-outline min-h-11"
          >
            Hapus katalog
          </button>
        </div>
      </section>

      <section class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Sesi Katalog Ini</h2>
        <p :if={@sessions == []} class="text-sm">Belum ada sesi untuk katalog ini.</p>
        <ul class="space-y-2">
          <li :for={session <- @sessions}>
            <.link
              navigate={~p"/hr/pelatihan/sesi/#{session.id}"}
              id={"training-catalog-session-#{session.id}"}
              class="block rounded-box bg-base-100 p-3 ring-1 ring-base-300/60 hover:ring-primary/40"
            >
              <div class="flex flex-wrap items-center justify-between gap-2">
                <span class="font-medium">{Training.session_when_label(session)}</span>
                <.session_status_badge
                  status={Hris.Training.Session.display_status(session, @now)}
                  overdue={Hris.Training.Session.overdue?(session, @now)}
                />
              </div>
              <p class="text-sm opacity-80">
                {session.location} · Kapasitas {session.capacity} · {Map.get(@counts, session.id, %{
                  seat: 0
                }).seat} terdaftar · {Map.get(@counts, session.id, %{waitlist: 0}).waitlist} daftar tunggu
              </p>
            </.link>
          </li>
        </ul>
      </section>

      <.link navigate={~p"/hr/pelatihan"} class="btn btn-ghost min-h-11">
        ← Kembali ke Pelatihan
      </.link>
    </Layouts.app>
    """
  end
end
