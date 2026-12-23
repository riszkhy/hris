defmodule HrisWeb.TukarShiftLive do
  @moduledoc """
  Tukar Shift karyawan (FR-18 Sprint 20): `/tukar-shift`, login
  wajib, hanya data karyawan akun sendiri. Tab Pengajuan saya,
  Permintaan masuk (setuju/tolak rekan), Papan tawaran (klaim,
  tanpa alasan pengaju), Ajukan (tunjuk rekan / pasang tawaran
  dengan pratinjau pemeriksaan §5). Strip ringkasan + kartu
  mobile + badge nowrap; navigasi bawah HP tetap 6 menu.
  """
  use HrisWeb, :live_view

  import HrisWeb.ShiftSwapComponents

  alias Hris.{Attendance, ShiftSwaps}
  alias Hris.ShiftSwaps.Request

  @tabs ~w(pengajuan masuk papan ajukan)

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = ShiftSwaps.employee_for_user(user)
    default_date = Date.add(Attendance.jakarta_today(), 3)

    {:ok,
     socket
     |> assign(:page_title, "Tukar Shift")
     |> assign(:employee, employee)
     |> assign(:tab, "pengajuan")
     |> assign(:detail, nil)
     |> assign(:counterpart_options, ShiftSwaps.counterpart_options(employee))
     |> assign(:tunjuk_params, %{
       "kind" => "shift",
       "requester_date" => Date.to_iso8601(default_date),
       "counterpart_id" => "",
       "counterpart_date" => Date.to_iso8601(Date.add(default_date, 1)),
       "reason" => ""
     })
     |> assign(:offer_params, %{
       "requester_date" => Date.to_iso8601(default_date),
       "accepted_kinds" => ["shift"],
       "reason" => ""
     })
     |> assign(:preview_errors, [])
     |> assign(:preview_warnings, [])
     |> assign(:preview_text, nil)
     |> load_data()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: "pengajuan"
    socket = assign(socket, :tab, tab)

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
    case socket.assigns.employee do
      nil ->
        socket
        |> assign(:summary, %{waiting_me: 0, my_offers: 0, approved_upcoming: 0})
        |> assign(:mine, [])
        |> assign(:incoming, [])
        |> assign(:board, [])

      employee ->
        socket
        |> assign(:summary, ShiftSwaps.summary_for_employee(employee))
        |> assign(:mine, ShiftSwaps.list_mine(employee.id))
        |> assign(:incoming, ShiftSwaps.list_incoming(employee.id))
        |> assign(:board, ShiftSwaps.list_board(employee))
    end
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
  def handle_event("validate_tunjuk", %{"tunjuk" => params}, socket) do
    user = socket.assigns.current_scope.user
    socket = assign(socket, :tunjuk_params, params)

    socket =
      if params["counterpart_id"] in [nil, ""] do
        socket
        |> assign(:preview_errors, [])
        |> assign(:preview_warnings, [])
        |> assign(:preview_text, nil)
      else
        case ShiftSwaps.preview(user, params) do
          {:ok, info} ->
            socket
            |> assign(:preview_errors, [])
            |> assign(:preview_warnings, info.warnings)
            |> assign(
              :preview_text,
              "Shift asal Anda #{info.requester_shift.name}, rekan #{info.counterpart_shift.name}. Pemeriksaan lolos#{if info.warnings != [], do: " dengan peringatan di bawah", else: ""}."
            )

          {:error, {:validation, messages}} ->
            socket
            |> assign(:preview_errors, messages)
            |> assign(:preview_warnings, [])
            |> assign(:preview_text, nil)

          {:error, reason} ->
            socket
            |> assign(:preview_errors, [ShiftSwaps.error_message(reason)])
            |> assign(:preview_warnings, [])
            |> assign(:preview_text, nil)
        end
      end

    {:noreply, socket}
  end

  def handle_event("submit_tunjuk", %{"tunjuk" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.create_request(user, params) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> put_flash(:info, "Pengajuan tukar shift terkirim ke rekan.")
         |> assign(:tab, "pengajuan")
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, ShiftSwaps.error_message(reason))}
    end
  end

  def handle_event("submit_offer", %{"offer" => params}, socket) do
    user = socket.assigns.current_scope.user
    params = Map.put_new(params, "accepted_kinds", [])

    case ShiftSwaps.create_offer(user, params) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> put_flash(:info, "Tawaran tukar shift dipasang di papan departemen Anda.")
         |> assign(:tab, "pengajuan")
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, ShiftSwaps.error_message(reason))}
    end
  end

  def handle_event("claim", %{"claim" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.claim_offer(user, params["request_id"], params) do
      {:ok, _request} ->
        {:noreply,
         socket
         |> put_flash(:info, "Tawaran terklaim. Menunggu penilaian atasan.")
         |> assign(:tab, "masuk")
         |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  def handle_event("counterpart_setuju", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.counterpart_decide(user, id, "setuju") do
      {:ok, _request} ->
        {:noreply,
         socket |> put_flash(:info, "Anda setuju. Menunggu penilaian atasan.") |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  def handle_event("counterpart_tolak", %{"tolak" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.counterpart_decide(user, params["request_id"], "tolak", params["reason"]) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Permintaan tukar shift ditolak.") |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  def handle_event("cancel_mine", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.cancel_by_requester(user, id) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan/tawaran dibatalkan.") |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/tukar-shift">
      <.header>
        Tukar Shift
        <:subtitle>
          Tukar shift/hari dengan rekan departemen sama: rekan setuju, lalu atasan menilai,
          jadwal hasil tukar langsung dipakai check-in.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="tukar-shift-no-employee" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi tukar shift belum bisa dipakai.
          Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-4">
        <section
          id="tukar-shift-summary"
          aria-label="Ringkasan tukar shift saya"
          class="grid grid-cols-3 gap-3"
        >
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Menunggu saya</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.waiting_me}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Tawaran saya</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.my_offers}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Disetujui mendatang</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {@summary.approved_upcoming}
            </p>
          </div>
        </section>

        <nav id="tukar-shift-tabs" class="flex flex-wrap gap-2" aria-label="Tab tukar shift">
          <.link
            :for={{tab, label} <- tabs()}
            patch={~p"/tukar-shift?tab=#{tab}"}
            id={"tukar-shift-tab-#{tab}"}
            class={[
              "btn btn-sm min-h-11 whitespace-nowrap",
              if(@tab == tab, do: "btn-primary", else: "btn-outline")
            ]}
          >
            {label}
          </.link>
        </nav>

        <section
          :if={@detail}
          id="tukar-shift-detail"
          class="rounded-box bg-base-200/60 p-4 sm:p-5 space-y-3"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h2 class="text-lg font-semibold tracking-tight">Detail Pengajuan #{@detail.id}</h2>
            <.link patch={~p"/tukar-shift?tab=#{@tab}"} class="btn btn-ghost btn-sm min-h-11">
              Tutup detail
            </.link>
          </div>
          <.swap_summary request={@detail} show_reason />
          <.swap_warnings warnings={@detail.warnings} />
          <.swap_approvers request={@detail} />
          <.swap_history entries={@detail.history_entries} />
        </section>

        <section :if={@tab == "pengajuan"} id="tukar-shift-mine" class="space-y-3">
          <.swap_empty
            :if={@mine == []}
            id="tukar-shift-mine-empty"
            message="Belum ada pengajuan tukar shift dari Anda. Ajukan lewat tab Ajukan: tunjuk rekan atau pasang tawaran di papan departemen."
          />
          <article
            :for={request <- @mine}
            id={"tukar-shift-mine-#{request.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 space-y-3"
          >
            <.swap_summary request={request} show_reason />
            <.swap_warnings warnings={request.warnings} />
            <div class="flex flex-wrap gap-2">
              <.link
                patch={~p"/tukar-shift?tab=pengajuan&detail=#{request.id}"}
                class="btn btn-outline btn-sm min-h-11"
              >
                Detail & riwayat
              </.link>
              <button
                :if={request.status in ["tawaran_terbuka", "menunggu_rekan", "menunggu_atasan"]}
                type="button"
                id={"tukar-shift-cancel-#{request.id}"}
                phx-click="cancel_mine"
                phx-value-id={request.id}
                data-confirm="Batalkan pengajuan/tawaran ini?"
                class="btn btn-error btn-outline btn-sm min-h-11"
              >
                Batalkan
              </button>
            </div>
          </article>
        </section>

        <section :if={@tab == "masuk"} id="tukar-shift-incoming" class="space-y-3">
          <.swap_empty
            :if={@incoming == []}
            id="tukar-shift-incoming-empty"
            message="Belum ada permintaan tukar shift masuk untuk Anda."
          />
          <article
            :for={request <- @incoming}
            id={"tukar-shift-incoming-#{request.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 space-y-3"
          >
            <.swap_summary request={request} show_reason />
            <.swap_warnings warnings={request.warnings} />
            <div :if={request.status == "menunggu_rekan"} class="space-y-3">
              <button
                type="button"
                id={"tukar-shift-setuju-#{request.id}"}
                phx-click="counterpart_setuju"
                phx-value-id={request.id}
                class="btn btn-primary min-h-11 w-full sm:w-auto"
              >
                Setuju Tukar
              </button>
              <.form
                for={to_form(%{"request_id" => request.id, "reason" => ""}, as: :tolak)}
                id={"tukar-shift-tolak-form-#{request.id}"}
                phx-submit="counterpart_tolak"
                class="grid items-end gap-3 sm:grid-cols-[minmax(0,1fr)_auto]"
              >
                <input type="hidden" name="tolak[request_id]" value={request.id} />
                <.input name="tolak[reason]" value="" label="Alasan menolak (opsional)" />
                <button type="submit" class="btn btn-error btn-outline min-h-11 w-full sm:w-auto">
                  Tolak
                </button>
              </.form>
            </div>
            <.link
              patch={~p"/tukar-shift?tab=masuk&detail=#{request.id}"}
              class="btn btn-outline btn-sm min-h-11"
            >
              Detail & riwayat
            </.link>
          </article>
        </section>

        <section :if={@tab == "papan"} id="tukar-shift-board" class="space-y-3">
          <p class="text-sm text-base-content/70">
            Tawaran rekan departemen Anda yang layak diklaim. Alasan pengaju tidak ditampilkan.
            Klaim pertama yang sah mengunci tawaran.
          </p>
          <.swap_empty
            :if={@board == []}
            id="tukar-shift-board-empty"
            message="Belum ada tawaran tukar shift dari rekan departemen Anda."
          />
          <article
            :for={request <- @board}
            id={"tukar-shift-board-#{request.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 space-y-3"
          >
            <.swap_summary request={request} />
            <.form
              for={
                to_form(
                  %{
                    "request_id" => request.id,
                    "kind" => hd(request.accepted_kinds),
                    "counterpart_date" => ""
                  },
                  as: :claim
                )
              }
              id={"tukar-shift-claim-form-#{request.id}"}
              phx-submit="claim"
              class="grid items-end gap-3 sm:grid-cols-3"
            >
              <input type="hidden" name="claim[request_id]" value={request.id} />
              <.input
                name="claim[kind]"
                value={hd(request.accepted_kinds)}
                type="select"
                label="Bentuk balasan saya"
                options={for kind <- request.accepted_kinds, do: {Request.kind_label(kind), kind}}
              />
              <.input
                name="claim[counterpart_date]"
                value=""
                type="date"
                label="Tanggal balasan (tukar hari)"
              />
              <button
                type="submit"
                id={"tukar-shift-claim-#{request.id}"}
                class="btn btn-primary min-h-11 w-full"
              >
                Klaim Tawaran
              </button>
            </.form>
          </article>
        </section>

        <section :if={@tab == "ajukan"} id="tukar-shift-ajukan" class="space-y-4">
          <div class="rounded-box bg-base-200/60 p-4 sm:p-5 space-y-3">
            <h2 class="text-lg font-semibold tracking-tight">Tunjuk Rekan</h2>
            <p class="text-sm text-base-content/70">
              Paling lambat 24 jam sebelum shift paling awal, paling jauh 60 hari.
              Departemen sama wajib; jabatan beda jadi peringatan atasan.
            </p>
            <.form
              for={to_form(@tunjuk_params, as: :tunjuk)}
              id="tukar-shift-tunjuk-form"
              phx-change="validate_tunjuk"
              phx-submit="submit_tunjuk"
              class="grid gap-3 sm:grid-cols-2"
            >
              <.input
                name="tunjuk[kind]"
                value={@tunjuk_params["kind"]}
                type="select"
                label="Bentuk tukar"
                options={for kind <- Request.kinds(), do: {Request.kind_label(kind), kind}}
              />
              <.input
                name="tunjuk[requester_date]"
                value={@tunjuk_params["requester_date"]}
                type="date"
                label="Tanggal shift saya"
                required
              />
              <.input
                name="tunjuk[counterpart_id]"
                value={@tunjuk_params["counterpart_id"]}
                type="select"
                label="Rekan (departemen sama)"
                prompt="— pilih rekan —"
                options={@counterpart_options}
                required
              />
              <.input
                :if={@tunjuk_params["kind"] == "hari"}
                name="tunjuk[counterpart_date]"
                value={@tunjuk_params["counterpart_date"]}
                type="date"
                label="Tanggal shift rekan (balasan)"
                required
              />
              <div class="sm:col-span-2">
                <.input
                  name="tunjuk[reason]"
                  value={@tunjuk_params["reason"]}
                  label="Alasan (opsional, maks 255; hanya pihak/atasan/HR)"
                  maxlength="255"
                />
              </div>
              <div :if={@preview_text} id="tukar-shift-preview" class="alert alert-info sm:col-span-2">
                <p>{@preview_text}</p>
              </div>
              <div
                :if={@preview_errors != []}
                id="tukar-shift-preview-errors"
                class="alert alert-error sm:col-span-2"
              >
                <ul class="list-disc ps-5 text-sm">
                  <li :for={message <- @preview_errors}>{message}</li>
                </ul>
              </div>
              <div class="sm:col-span-2">
                <.swap_warnings warnings={@preview_warnings} />
              </div>
              <button
                type="submit"
                id="tukar-shift-tunjuk-submit"
                class="btn btn-primary min-h-11 sm:col-span-2"
              >
                Kirim ke Rekan
              </button>
            </.form>
          </div>

          <div class="rounded-box bg-base-200/60 p-4 sm:p-5 space-y-3">
            <h2 class="text-lg font-semibold tracking-tight">Pasang Tawaran di Papan</h2>
            <p class="text-sm text-base-content/70">
              Maks 3 tawaran terbuka bersamaan. Nama Anda tampil, alasan tidak tampil di papan.
            </p>
            <.form
              for={to_form(@offer_params, as: :offer)}
              id="tukar-shift-offer-form"
              phx-submit="submit_offer"
              class="grid gap-3 sm:grid-cols-2"
            >
              <.input
                name="offer[requester_date]"
                value={@offer_params["requester_date"]}
                type="date"
                label="Tanggal shift saya"
                required
              />
              <fieldset class="space-y-2">
                <legend class="text-sm font-medium">Bentuk yang diterima</legend>
                <label class="flex min-h-11 items-center gap-2">
                  <input
                    type="checkbox"
                    name="offer[accepted_kinds][]"
                    value="shift"
                    checked
                    class="checkbox"
                  /> Tukar shift (tanggal sama)
                </label>
                <label class="flex min-h-11 items-center gap-2">
                  <input type="checkbox" name="offer[accepted_kinds][]" value="hari" class="checkbox" />
                  Tukar hari (tanggal beda)
                </label>
              </fieldset>
              <div class="sm:col-span-2">
                <.input
                  name="offer[reason]"
                  value={@offer_params["reason"]}
                  label="Alasan (opsional; tidak tampil di papan)"
                  maxlength="255"
                />
              </div>
              <button
                type="submit"
                id="tukar-shift-offer-submit"
                class="btn btn-primary min-h-11 sm:col-span-2"
              >
                Pasang Tawaran
              </button>
            </.form>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp tabs do
    [
      {"pengajuan", "Pengajuan Saya"},
      {"masuk", "Permintaan Masuk"},
      {"papan", "Papan Tawaran"},
      {"ajukan", "Ajukan"}
    ]
  end
end
