defmodule HrisWeb.Atasan.ShiftSwapLive.Index do
  @moduledoc """
  Tukar Shift Bawahan (FR-18 Sprint 20): `/atasan/tukar-shift`,
  login wajib. Antrean penilaian slot atasan user login
  (termasuk menunggu atasan kedua) + pantauan yang pernah
  dinilai. Peringatan jeda/bentrok wajib dikonfirmasi eksplisit
  saat menyetujui; penolakan beralasan wajib. Atasan hanya
  melihat pengajuan yang ia nilai / bawahan langsungnya
  (ditegakkan `ShiftSwaps.can_view?/2`).
  """
  use HrisWeb, :live_view

  import HrisWeb.ShiftSwapComponents

  alias Hris.ShiftSwaps

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Tukar Shift Bawahan")
     |> assign(:detail, nil)
     |> load_data()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      case params["detail"] do
        nil ->
          assign(socket, :detail, nil)

        id ->
          user = socket.assigns.current_scope.user

          case ShiftSwaps.get_for_user(user, id) do
            {:ok, request} ->
              assign(socket, :detail, request)

            {:error, reason} ->
              socket
              |> assign(:detail, nil)
              |> put_flash(:error, ShiftSwaps.error_message(reason))
          end
      end

    {:noreply, socket}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    %{queue: queue, monitored: monitored} = ShiftSwaps.list_approver(user)

    socket
    |> assign(:queue, queue)
    |> assign(:monitored, monitored)
  end

  defp reload(socket) do
    socket = load_data(socket)

    case socket.assigns.detail do
      nil ->
        socket

      detail ->
        user = socket.assigns.current_scope.user

        case ShiftSwaps.get_for_user(user, detail.id) do
          {:ok, request} -> assign(socket, :detail, request)
          _ -> assign(socket, :detail, nil)
        end
    end
  end

  @impl true
  def handle_event("approve", %{"approve" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.approver_decide(user, params["request_id"], "setuju", params) do
      {:ok, request} ->
        message =
          if request.status == "disetujui",
            do: "Tukar shift disetujui dan jadwal kedua pihak diperbarui.",
            else: "Persetujuan Anda tercatat; menunggu penilai kedua."

        {:noreply, socket |> put_flash(:info, message) |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  def handle_event("reject", %{"reject" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.approver_decide(user, params["request_id"], "tolak", params) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan tukar shift ditolak.") |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/tukar-shift">
      <.header>
        Tukar Shift Bawahan
        <:subtitle>
          Nilai pengajuan tukar shift bawahan: snapshot kedua pihak, peringatan jeda/bentrok
          dikonfirmasi eksplisit, penolakan beralasan wajib.
        </:subtitle>
      </.header>

      <section
        id="atasan-tukar-shift-summary"
        aria-label="Ringkasan antrean tukar shift"
        class="grid grid-cols-2 gap-3"
      >
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Menunggu penilaian saya</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@queue)}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Pantauan</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@monitored)}</p>
        </div>
      </section>

      <section
        :if={@detail}
        id="atasan-tukar-shift-detail"
        class="rounded-box bg-base-200/60 p-4 sm:p-5 space-y-3"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h2 class="text-lg font-semibold tracking-tight">Detail Pengajuan #{@detail.id}</h2>
          <.link patch={~p"/atasan/tukar-shift"} class="btn btn-ghost btn-sm min-h-11">
            Tutup detail
          </.link>
        </div>
        <.swap_summary request={@detail} show_reason />
        <.swap_warnings warnings={@detail.warnings} />
        <.swap_approvers request={@detail} />
        <.swap_history entries={@detail.history_entries} />
      </section>

      <section id="atasan-tukar-shift-queue" class="space-y-3">
        <h2 class="text-lg font-semibold tracking-tight">Antrean Penilaian</h2>
        <.swap_empty
          :if={@queue == []}
          id="atasan-tukar-shift-queue-empty"
          message="Tidak ada pengajuan tukar shift menunggu penilaian Anda."
        />
        <article
          :for={request <- @queue}
          id={"atasan-tukar-shift-#{request.id}"}
          class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 space-y-3"
        >
          <.swap_summary request={request} show_reason />
          <.swap_warnings warnings={request.warnings} />
          <.swap_approvers request={request} />
          <.form
            for={to_form(%{"request_id" => request.id}, as: :approve)}
            id={"atasan-tukar-shift-approve-form-#{request.id}"}
            phx-submit="approve"
            class="space-y-3"
          >
            <input type="hidden" name="approve[request_id]" value={request.id} />
            <label :if={request.warnings != []} class="flex min-h-11 items-start gap-2 text-sm">
              <input
                type="checkbox"
                name="approve[confirm_warnings]"
                value="true"
                class="checkbox mt-0.5"
                required
              /> Saya mengonfirmasi peringatan di atas dan tetap menyetujui tukar shift ini.
            </label>
            <button
              type="submit"
              id={"atasan-tukar-shift-approve-#{request.id}"}
              class="btn btn-primary min-h-11 w-full sm:w-auto"
            >
              Setujui
            </button>
          </.form>
          <.form
            for={to_form(%{"request_id" => request.id, "reason" => ""}, as: :reject)}
            id={"atasan-tukar-shift-reject-form-#{request.id}"}
            phx-submit="reject"
            class="grid items-end gap-3 sm:grid-cols-[minmax(0,1fr)_auto]"
          >
            <input type="hidden" name="reject[request_id]" value={request.id} />
            <.input name="reject[reason]" value="" label="Alasan menolak (wajib)" required />
            <button
              type="submit"
              id={"atasan-tukar-shift-reject-#{request.id}"}
              class="btn btn-error btn-outline min-h-11 w-full sm:w-auto"
            >
              Tolak
            </button>
          </.form>
          <.link
            patch={~p"/atasan/tukar-shift?detail=#{request.id}"}
            class="btn btn-outline btn-sm min-h-11"
          >
            Detail & riwayat
          </.link>
        </article>
      </section>

      <section id="atasan-tukar-shift-monitored" class="space-y-3">
        <h2 class="text-lg font-semibold tracking-tight">Pantauan Penilaian</h2>
        <.swap_empty
          :if={@monitored == []}
          id="atasan-tukar-shift-monitored-empty"
          message="Belum ada pengajuan tukar shift yang Anda nilai."
        />
        <article
          :for={request <- @monitored}
          id={"atasan-tukar-shift-monitored-#{request.id}"}
          class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 space-y-3"
        >
          <.swap_summary request={request} show_reason />
          <.swap_approvers request={request} />
          <.link
            patch={~p"/atasan/tukar-shift?detail=#{request.id}"}
            class="btn btn-outline btn-sm min-h-11"
          >
            Detail & riwayat
          </.link>
        </article>
      </section>
    </Layouts.app>
    """
  end
end
