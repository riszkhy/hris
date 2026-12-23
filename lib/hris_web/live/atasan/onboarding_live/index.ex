defmodule HrisWeb.Atasan.OnboardingLive.Index do
  @moduledoc """
  Onboarding Bawahan (FR-15 Sprint 17): bawahan snapshot yang
  onboardingnya berjalan, centang tugas `atasan` bawahannya.
  Pola Interview Saya — menu hanya bila ada bawahan berjalan.
  """
  use HrisWeb, :live_view

  import HrisWeb.OnboardingComponents

  alias Hris.Onboarding
  alias HrisWeb.OnboardingLiveHelpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Onboarding Bawahan") |> load_data()}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    employee = Onboarding.employee_for_actor(user)

    entries =
      if employee,
        do: Onboarding.subordinate_onboardings(employee.id, user),
        else: []

    socket
    |> assign(:employee, employee)
    |> assign(:entries, entries)
    |> assign(:can_manage, Onboarding.can_manage?(user))
    |> assign(:user_options, Onboarding.assignable_user_options())
  end

  @impl true
  def handle_event(event, params, socket)
      when event in ["complete_task", "skip_task", "reopen_task", "assign_task"] do
    user = socket.assigns.current_scope.user

    case OnboardingLiveHelpers.task_event(event, params, user) do
      {:ok, message} -> {:noreply, socket |> put_flash(:info, message) |> load_data()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/onboarding">
      <.header>
        Onboarding Bawahan
        <:subtitle>
          Checklist kesiapan bawahan langsung Anda yang sedang onboarding.
          Centang tugas atasan sesudah dikerjakan bersama karyawan baru.
        </:subtitle>
      </.header>

      <p
        :if={@entries == []}
        id="onboarding-bawahan-empty"
        class="rounded-box bg-base-200/60 p-4 text-sm"
      >
        Tidak ada bawahan langsung yang onboardingnya berjalan saat ini.
      </p>

      <section
        :for={entry <- @entries}
        id={"onboarding-bawahan-#{entry.onboarding.id}"}
        class="space-y-3"
      >
        <div class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
            <h2 class="min-w-0 text-lg font-semibold tracking-tight break-words">
              <.link navigate={~p"/hr/onboarding/#{entry.onboarding.id}"} class="hover:underline">
                {entry.onboarding.snapshot_name}
              </.link>
              <span class="text-sm font-normal text-base-content/70">
                · {entry.onboarding.snapshot_department || "Tanpa departemen"} · mulai {Onboarding.format_date(
                  entry.onboarding.start_on
                )}
              </span>
            </h2>
            <.onboarding_status_badge status={entry.onboarding.status} />
          </div>
          <.progress_bar entry={entry} />
        </div>
        <.task_card
          :for={task_entry <- entry.tasks}
          onboarding={entry.onboarding}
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
