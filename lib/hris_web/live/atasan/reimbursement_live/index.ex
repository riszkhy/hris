defmodule HrisWeb.Atasan.ReimbursementLive.Index do
  @moduledoc """
  Antrean klaim reimbursement bawahan (FR-24 Sprint 24): hanya
  klaim snapshot atasan = karyawan user login, ditegakkan
  relasi atasan di `Hris.Reimbursements`. Atasan memeriksa
  keperluan + bukti, lalu lanjut HR.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReimbursementComponents

  alias Hris.Reimbursements
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Klaim Bawahan")
     |> assign(:employee, employee)
     |> load_queue()}
  end

  defp load_queue(socket) do
    case socket.assigns.employee do
      nil ->
        socket |> assign(:queue, []) |> assign(:duplicate_counts, %{})

      employee ->
        queue = Reimbursements.list_supervisor_queue(employee.id)

        socket
        |> assign(:queue, queue)
        |> assign(:duplicate_counts, Reimbursements.duplicate_counts(queue))
    end
  end

  @impl true
  def handle_event("approve", %{"id" => id}, socket) do
    decide(
      socket,
      id,
      fn claim, employee, user ->
        Reimbursements.approve_supervisor(claim, employee, user)
      end,
      "Disetujui atasan, lanjut menunggu persetujuan HR."
    )
  end

  def handle_event("reject", %{"claim_id" => id, "rejection_reason" => reason}, socket) do
    decide(
      socket,
      id,
      fn claim, employee, user ->
        Reimbursements.reject_supervisor(claim, employee, user, reason)
      end,
      "Klaim ditolak dengan alasan tercatat."
    )
  end

  defp decide(socket, id, fun, success_message) do
    employee = socket.assigns.employee
    user = socket.assigns.current_scope.user
    claim = Reimbursements.get_claim(id)

    cond do
      is_nil(employee) ->
        {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}

      is_nil(claim) ->
        {:noreply, put_flash(socket, :error, "Klaim tidak ditemukan.")}

      true ->
        case fun.(claim, employee, user) do
          {:ok, _claim} ->
            {:noreply, socket |> put_flash(:info, success_message) |> load_queue()}

          {:error, reason} ->
            {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_queue()}
        end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/klaim">
      <.header>
        Klaim Bawahan
        <:subtitle>
          FR-24 — antrean reimbursement tahap atasan untuk bawahan langsung Anda.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>Akun Anda belum terhubung ke data karyawan, antrean tidak bisa ditampilkan.</p>
      </div>

      <div :if={@employee} class="space-y-4">
        <section class="grid grid-cols-2 gap-3" id="supervisor-claim-strip">
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Menunggu keputusan Anda</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{length(@queue)}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Peringatan dobel</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@queue, &(Map.get(@duplicate_counts, &1.id, 0) > 0))}
            </p>
          </div>
        </section>

        <p :if={@queue == []} id="supervisor-claim-queue-empty" class="text-sm">
          Tidak ada klaim bawahan yang menunggu persetujuan Anda.
        </p>

        <.claim_card
          :for={claim <- @queue}
          claim={claim}
          show_employee={true}
          duplicate_count={Map.get(@duplicate_counts, claim.id, 0)}
        >
          <:actions>
            <div class="flex flex-wrap items-end gap-3">
              <.button
                id={"approve-claim-#{claim.id}"}
                phx-click="approve"
                phx-value-id={claim.id}
                class="min-h-11"
              >
                Setujui
              </.button>
              <.form
                for={%{}}
                id={"reject-claim-form-#{claim.id}"}
                phx-submit="reject"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="claim_id" value={claim.id} />
                <label class="form-control">
                  <span class="label-text">Alasan penolakan</span>
                  <input
                    type="text"
                    name="rejection_reason"
                    class="input input-bordered min-h-11"
                    required
                  />
                </label>
                <.button id={"reject-claim-#{claim.id}"} class="min-h-11">Tolak</.button>
              </.form>
            </div>
          </:actions>
        </.claim_card>
      </div>
    </Layouts.app>
    """
  end
end
