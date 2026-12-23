defmodule HrisWeb.OnboardingSayaLive do
  @moduledoc """
  Onboarding Saya (FR-15 Sprint 17): checklist onboarding berjalan
  diri sendiri, centang tugas `karyawan`, lihat progres + tenggat.
  Tugas yang ditunjuk ke akun ini (mis. buddy) tampil terpisah.
  Menu hanya tampil bila ada onboarding berjalan.
  """
  use HrisWeb, :live_view

  import HrisWeb.OnboardingComponents

  alias Hris.Onboarding
  alias HrisWeb.OnboardingLiveHelpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Onboarding Saya") |> load_data()}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    employee = Onboarding.employee_for_actor(user)

    socket
    |> assign(:employee, employee)
    |> assign(:entry, employee && Onboarding.my_onboarding(employee.id, user))
    |> assign(:assigned, Onboarding.assigned_tasks(user.id))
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
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/onboarding-saya">
      <.header>
        Onboarding Saya
        <:subtitle>
          Checklist kesiapan kerja Anda. Tugas otomatis terpenuhi sendiri saat
          datanya lengkap; tugas Anda centang sendiri sesudah dikerjakan.
        </:subtitle>
      </.header>

      <p
        :if={is_nil(@employee)}
        id="onboarding-no-employee"
        class="rounded-box bg-warning/15 p-4 text-sm"
      >
        Akun Anda belum terhubung ke data karyawan, jadi checklist onboarding
        pribadi belum bisa ditampilkan. Hubungi HR untuk menghubungkan akun Anda.
      </p>

      <p
        :if={@employee && is_nil(@entry) && @assigned == []}
        id="onboarding-saya-empty"
        class="rounded-box bg-base-200/60 p-4 text-sm"
      >
        Tidak ada onboarding berjalan untuk Anda saat ini.
      </p>

      <section :if={@entry} id="onboarding-saya" class="space-y-3">
        <div class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
            <h2 class="text-lg font-semibold tracking-tight">
              Mulai kerja {Onboarding.format_date(@entry.onboarding.start_on)}
            </h2>
            <.onboarding_status_badge status={@entry.onboarding.status} />
          </div>
          <.progress_bar entry={@entry} />
        </div>
        <.task_card
          :for={task_entry <- @entry.tasks}
          onboarding={@entry.onboarding}
          task_entry={task_entry}
          actor={@current_scope.user}
          can_manage={@can_manage}
          user_options={@user_options}
        />
      </section>

      <section :if={@assigned != []} id="onboarding-assigned" class="space-y-3">
        <h2 class="text-lg font-semibold tracking-tight">Tugas yang Ditunjuk ke Saya</h2>
        <div :for={assigned <- @assigned} class="space-y-1">
          <p class="text-sm text-base-content/70 break-words">
            Onboarding {assigned.onboarding.snapshot_name}
          </p>
          <.task_card
            onboarding={assigned.onboarding}
            task_entry={assigned.task_entry}
            actor={@current_scope.user}
            can_manage={@can_manage}
            user_options={@user_options}
          />
        </div>
      </section>
    </Layouts.app>
    """
  end
end
