defmodule HrisWeb.Atasan.OffboardingLive.Index do
  @moduledoc """
  Offboarding Bawahan (FR-16 Sprint 18): bawahan snapshot yang
  offboardingnya berjalan, centang tugas `atasan` bawahannya.
  Tanpa jenis keluar/rincian alasan/tugas sensitif. Menu hanya
  bila ada bawahan berjalan.
  """
  use HrisWeb, :live_view

  import HrisWeb.OffboardingComponents

  alias Hris.Offboarding
  alias HrisWeb.OffboardingLiveHelpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Offboarding Bawahan") |> load_data()}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    employee = Offboarding.employee_for_actor(user)

    entries =
      if employee,
        do: Offboarding.subordinate_offboardings(employee.id, user),
        else: []

    socket
    |> assign(:employee, employee)
    |> assign(:entries, entries)
    |> assign(:can_manage, Offboarding.can_manage?(user))
    |> assign(:user_options, Offboarding.assignable_user_options())
  end

  @impl true
  def handle_event(event, params, socket)
      when event in ["complete_task", "skip_task", "reopen_task", "assign_task"] do
    user = socket.assigns.current_scope.user

    case OffboardingLiveHelpers.task_event(event, params, user) do
      {:ok, message} -> {:noreply, socket |> put_flash(:info, message) |> load_data()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/offboarding">
      <.header>
        Offboarding Bawahan
        <:subtitle>
          Checklist proses keluar bawahan langsung Anda. Centang tugas atasan
          sesudah serah terima pekerjaan selesai.
        </:subtitle>
      </.header>

      <div
        :if={@entries == []}
        id="offboarding-bawahan-empty"
        class="rounded-box bg-base-200/60 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
      >
        <.icon name="hero-clipboard-document-check" class="mx-auto size-10 text-base-content/40" />
        <p class="mx-auto max-w-md pt-2 text-sm leading-relaxed text-base-content/70">
          Tidak ada bawahan langsung yang proses keluarnya berjalan saat ini.
        </p>
      </div>

      <section
        :for={entry <- @entries}
        id={"offboarding-bawahan-#{entry.offboarding.id}"}
        class="space-y-3"
      >
        <div class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
            <h2 class="min-w-0 text-lg font-semibold tracking-tight break-words">
              <.link navigate={~p"/hr/offboarding/#{entry.offboarding.id}"} class="hover:underline">
                {entry.offboarding.snapshot_name}
              </.link>
              <span class="text-sm font-normal text-base-content/70">
                · {entry.offboarding.snapshot_department || "Tanpa departemen"} · hari terakhir {Offboarding.format_date(
                  entry.offboarding.effective_on
                )}
              </span>
            </h2>
            <.offboarding_status_badge status={entry.offboarding.status} />
          </div>
          <.progress_bar entry={entry} />
        </div>
        <.task_card
          :for={task_entry <- entry.tasks}
          offboarding={entry.offboarding}
          task_entry={task_entry}
          actor={@current_scope.user}
          can_manage={@can_manage}
          user_options={@user_options}
        />
      </section>
    </Layouts.app>
    """
  end
end
