defmodule HrisWeb.Hr.ShiftSwapLive.Index do
  @moduledoc """
  Tukar Shift HR (FR-18 Sprint 20): `/hr/tukar-shift`,
  live_session shift_swaps.view/manage. Daftar semua pengajuan +
  filter status/departemen/tanggal/cari, detail + riwayat,
  batalkan beralasan (`shift_swaps.manage`; sesudah disetujui
  transaksi kebalikan sebelum shift mulai), Unduh Laporan
  (reports.export + shift_swaps.view, tanpa alasan). HR tidak
  membuatkan pengajuan atas nama karyawan dan tidak menyetujui
  menggantikan atasan kecuali slot HR tanpa atasan (antrean di
  halaman ini juga).
  """
  use HrisWeb, :live_view

  import HrisWeb.ShiftSwapComponents
  import HrisWeb.ReportExportComponents

  alias Hris.{Authorization, Employees, ShiftSwaps}
  alias Hris.ShiftSwaps.Request

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Tukar Shift")
     |> assign(:can_manage, ShiftSwaps.can_manage?(user))
     |> assign(
       :can_export,
       Authorization.can?(user, "reports.export") and
         Authorization.can?(user, "shift_swaps.view")
     )
     |> assign(:filters, %{
       "status" => params["status"] || "",
       "department_id" => params["department_id"] || "",
       "search" => params["search"] || "",
       "date_from" => params["date_from"] || "",
       "date_to" => params["date_to"] || ""
     })
     |> assign(:departments, Employees.list_departments())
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
    filters = socket.assigns.filters
    user = socket.assigns.current_scope.user
    entries = ShiftSwaps.list_hr(filters)
    %{queue: hr_queue} = ShiftSwaps.list_approver(user)

    socket
    |> assign(:entries, entries)
    |> assign(:hr_queue, hr_queue)
    |> assign(:summary, %{
      total: length(entries),
      waiting_atasan: Enum.count(entries, &(&1.status == "menunggu_atasan")),
      open_offers: Enum.count(entries, &(&1.status == "tawaran_terbuka")),
      approved: Enum.count(entries, &(&1.status == "disetujui"))
    })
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
  def handle_event("filter", %{"filters" => params}, socket) do
    filters = Map.merge(socket.assigns.filters, params)
    {:noreply, socket |> assign(:filters, filters) |> load_data()}
  end

  def handle_event("hr_cancel", %{"cancel" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.hr_cancel(user, params["request_id"], params["reason"]) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Tukar shift dibatalkan HR.") |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  def handle_event("hr_approve", %{"approve" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.approver_decide(user, params["request_id"], "setuju", params) do
      {:ok, request} ->
        message =
          if request.status == "disetujui",
            do: "Tukar shift disetujui HR (jalur tanpa atasan) dan jadwal diperbarui.",
            else: "Persetujuan HR tercatat; menunggu penilai lain."

        {:noreply, socket |> put_flash(:info, message) |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  def handle_event("hr_reject", %{"reject" => params}, socket) do
    user = socket.assigns.current_scope.user

    case ShiftSwaps.approver_decide(user, params["request_id"], "tolak", params) do
      {:ok, _request} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan tukar shift ditolak HR.") |> reload()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, ShiftSwaps.error_message(reason)) |> reload()}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/tukar-shift">
      <.header>
        Tukar Shift
        <:subtitle>
          Pantau semua pengajuan tukar shift, nilai jalur tanpa atasan, batalkan beralasan
          bila perlu. Persetujuan utama tetap rekan lalu atasan.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-tukar-shift"
            report="tukar_shift"
            params={
              %{
                "status" => @filters["status"],
                "department_id" => @filters["department_id"],
                "date_from" => @filters["date_from"],
                "date_to" => @filters["date_to"]
              }
            }
            datasets={[{"daftar", "Daftar Pengajuan"}, {"distribusi", "Distribusi"}]}
            pdf_note="PDF hanya distribusi status per departemen; daftar hanya CSV/XLSX. Tanpa alasan."
          />
        </:actions>
      </.header>

      <section
        id="hr-tukar-shift-summary"
        aria-label="Ringkasan tukar shift yang tampil"
        class="grid grid-cols-2 gap-3 lg:grid-cols-4"
      >
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Menunggu atasan</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {@summary.waiting_atasan}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Tawaran terbuka</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.open_offers}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Disetujui</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.approved}</p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Total tampil</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@summary.total}</p>
        </div>
      </section>

      <section :if={@can_manage and @hr_queue != []} id="hr-tukar-shift-queue" class="space-y-3">
        <h2 class="text-lg font-semibold tracking-tight">
          Antrean Penilaian HR (tanpa atasan/konflik)
        </h2>
        <article
          :for={request <- @hr_queue}
          id={"hr-tukar-shift-queue-#{request.id}"}
          class="rounded-box bg-base-100 p-4 ring-1 ring-warning/50 space-y-3"
        >
          <.swap_summary request={request} show_reason />
          <.swap_warnings warnings={request.warnings} />
          <.swap_approvers request={request} />
          <.form
            for={to_form(%{"request_id" => request.id}, as: :approve)}
            id={"hr-tukar-shift-approve-form-#{request.id}"}
            phx-submit="hr_approve"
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
              id={"hr-tukar-shift-approve-#{request.id}"}
              class="btn btn-primary min-h-11 w-full sm:w-auto"
            >
              Setujui (HR)
            </button>
          </.form>
          <.form
            for={to_form(%{"request_id" => request.id, "reason" => ""}, as: :reject)}
            id={"hr-tukar-shift-reject-form-#{request.id}"}
            phx-submit="hr_reject"
            class="grid items-end gap-3 sm:grid-cols-[minmax(0,1fr)_auto]"
          >
            <input type="hidden" name="reject[request_id]" value={request.id} />
            <.input name="reject[reason]" value="" label="Alasan menolak (wajib)" required />
            <button
              type="submit"
              id={"hr-tukar-shift-reject-#{request.id}"}
              class="btn btn-error btn-outline min-h-11 w-full sm:w-auto"
            >
              Tolak (HR)
            </button>
          </.form>
        </article>
      </section>

      <section
        :if={@detail}
        id="hr-tukar-shift-detail"
        class="rounded-box bg-base-200/60 p-4 sm:p-5 space-y-3"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h2 class="text-lg font-semibold tracking-tight">Detail Pengajuan #{@detail.id}</h2>
          <.link patch={~p"/hr/tukar-shift"} class="btn btn-ghost btn-sm min-h-11">
            Tutup detail
          </.link>
        </div>
        <.swap_summary request={@detail} show_reason />
        <.swap_warnings warnings={@detail.warnings} />
        <.swap_approvers request={@detail} />
        <.swap_history entries={@detail.history_entries} />
      </section>

      <section class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
          <h2 class="text-lg font-semibold tracking-tight">Daftar Pengajuan</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {@summary.total} tampil
          </span>
        </div>

        <.form
          for={to_form(@filters, as: :filters)}
          id="hr-tukar-shift-filters"
          phx-change="filter"
          class="grid gap-3 pb-4 sm:grid-cols-2 lg:grid-cols-3"
        >
          <.input
            name="filters[search]"
            value={@filters["search"]}
            label="Cari nama"
            phx-debounce="300"
          />
          <.input
            name="filters[status]"
            value={@filters["status"]}
            type="select"
            label="Status"
            prompt="Semua status"
            options={for status <- Request.statuses(), do: {Request.status_label(status), status}}
          />
          <.input
            name="filters[department_id]"
            value={@filters["department_id"]}
            type="select"
            label="Departemen"
            prompt="Semua departemen"
            options={for department <- @departments, do: {department.name, department.id}}
          />
          <.input
            name="filters[date_from]"
            value={@filters["date_from"]}
            type="date"
            label="Tanggal pengaju dari"
          />
          <.input
            name="filters[date_to]"
            value={@filters["date_to"]}
            type="date"
            label="Tanggal pengaju sampai"
          />
        </.form>

        <.swap_empty
          :if={@entries == []}
          id="hr-tukar-shift-empty"
          message="Belum ada pengajuan tukar shift yang cocok. Karyawan mengajukan dari menu Tukar Shift; HR tidak membuatkan pengajuan atas nama karyawan."
        />

        <ul class="space-y-3">
          <li
            :for={request <- @entries}
            id={"hr-tukar-shift-#{request.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 space-y-3"
          >
            <.swap_summary request={request} show_reason />
            <.swap_approvers request={request} />
            <div class="flex flex-wrap gap-2">
              <.link
                patch={~p"/hr/tukar-shift?detail=#{request.id}"}
                class="btn btn-outline btn-sm min-h-11"
              >
                Detail & riwayat
              </.link>
            </div>
            <.form
              :if={
                @can_manage and
                  request.status in [
                    "tawaran_terbuka",
                    "menunggu_rekan",
                    "menunggu_atasan",
                    "disetujui"
                  ]
              }
              for={to_form(%{"request_id" => request.id, "reason" => ""}, as: :cancel)}
              id={"hr-tukar-shift-cancel-form-#{request.id}"}
              phx-submit="hr_cancel"
              class="grid items-end gap-3 sm:grid-cols-[minmax(0,1fr)_auto]"
            >
              <input type="hidden" name="cancel[request_id]" value={request.id} />
              <.input
                name="cancel[reason]"
                value=""
                label="Alasan pembatalan HR (wajib)"
                required
              />
              <button
                type="submit"
                id={"hr-tukar-shift-cancel-#{request.id}"}
                class="btn btn-error btn-outline min-h-11 w-full sm:w-auto"
              >
                Batalkan (HR)
              </button>
            </.form>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
