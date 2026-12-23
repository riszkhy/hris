defmodule HrisWeb.Hr.OnboardingLive.Show do
  @moduledoc """
  Detail onboarding (FR-15 Sprint 17): `/hr/onboarding/:id`.
  Otorisasi satu fungsi `Onboarding.can_view_onboarding?/2` —
  pemegang view/manage, karyawan sendiri, atasan snapshot, atau
  penunjuk akun tugasnya; URL langsung tanpa hak ditolak
  server-side. Tugas per penanggung jawab, centang/lewati/buka
  kembali/tunjuk, batalkan/selesai manual beralasan, riwayat.
  """
  use HrisWeb, :live_view

  import HrisWeb.OnboardingComponents

  alias Hris.Onboarding
  alias Hris.Onboarding.{EmployeeOnboarding, History}
  alias HrisWeb.OnboardingLiveHelpers

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns.current_scope.user
    onboarding = Onboarding.get_onboarding(id)

    if onboarding && Onboarding.can_view_onboarding?(user, onboarding) do
      {:ok,
       socket
       |> assign(:page_title, "Onboarding #{onboarding.snapshot_name}")
       |> assign(:onboarding_id, onboarding.id)
       |> load_data()}
    else
      {:ok,
       socket
       |> put_flash(:error, "Onboarding tidak ditemukan atau Anda tidak berhak melihatnya.")
       |> redirect(to: ~p"/")}
    end
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    onboarding = Onboarding.get_onboarding(socket.assigns.onboarding_id)

    socket
    |> assign(:onboarding, onboarding)
    |> assign(:entry, Onboarding.decorate(onboarding, Hris.Attendance.jakarta_today(), user))
    |> assign(:can_manage, Onboarding.can_manage?(user))
    |> assign(:user_options, Onboarding.assignable_user_options())
    |> assign(:cancel_form, to_form(%{"reason" => ""}, as: :cancel))
    |> assign(:complete_form, to_form(%{"reason" => ""}, as: :complete_manual))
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

  def handle_event("cancel", %{"cancel" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Onboarding.cancel_onboarding(user, socket.assigns.onboarding_id, params["reason"]) do
      {:ok, _onboarding} ->
        {:noreply, socket |> put_flash(:info, "Onboarding dibatalkan.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("complete_manual", %{"complete_manual" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Onboarding.complete_onboarding_manual(
           user,
           socket.assigns.onboarding_id,
           params["reason"]
         ) do
      {:ok, _onboarding} ->
        {:noreply, socket |> put_flash(:info, "Onboarding ditandai selesai.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/onboarding">
      <.header>
        Onboarding {@onboarding.snapshot_name}
        <:subtitle>
          {@onboarding.snapshot_department || "Tanpa departemen"} · {@onboarding.snapshot_position ||
            "Tanpa jabatan"} · atasan {@onboarding.snapshot_supervisor_name || "—"} · mulai kerja {Onboarding.format_date(
            @onboarding.start_on
          )} · {EmployeeOnboarding.source_label(@onboarding.source)}
        </:subtitle>
        <:actions>
          <.onboarding_status_badge status={@onboarding.status} />
          <.link
            :if={Hris.Onboarding.can_view?(@current_scope.user)}
            navigate={~p"/hr/onboarding"}
            class="btn btn-ghost min-h-11"
          >
            Kembali
          </.link>
        </:actions>
      </.header>

      <section id="onboarding-progress" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-2 text-lg font-semibold tracking-tight">Progres</h2>
        <.progress_bar entry={@entry} />
        <p :if={@onboarding.completed_at} class="pt-3 text-sm leading-relaxed break-words">
          Selesai {Hris.Attendance.format_jakarta_datetime(@onboarding.completed_at)} WIB
          <span :if={@can_manage && @onboarding.completed_reason}>
            — {@onboarding.completed_reason}
          </span>
        </p>
        <p :if={@onboarding.cancelled_at} class="pt-3 text-sm leading-relaxed break-words">
          Dibatalkan {Hris.Attendance.format_jakarta_datetime(@onboarding.cancelled_at)} WIB
          <span :if={@can_manage && @onboarding.cancelled_reason}>
            — {@onboarding.cancelled_reason}
          </span>
        </p>
      </section>

      <section class="space-y-3">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h2 class="text-lg font-semibold tracking-tight">Checklist Tugas</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {@entry.done}/{@entry.total} tuntas
          </span>
        </div>
        <.task_card
          :for={task_entry <- @entry.tasks}
          onboarding={@onboarding}
          task_entry={task_entry}
          actor={@current_scope.user}
          can_manage={@can_manage}
          user_options={@user_options}
        />
      </section>

      <section
        :if={@can_manage && @onboarding.status == "berjalan"}
        id="onboarding-manage-actions"
        class="grid gap-6 rounded-box bg-base-200/60 p-4 sm:p-5 lg:grid-cols-2"
      >
        <.form for={@complete_form} id="onboarding-complete-form" phx-submit="complete_manual">
          <h3 class="pb-1 font-semibold">Tandai Selesai Manual</h3>
          <p class="pb-2 text-sm leading-relaxed text-base-content/70">
            Tutup onboarding tanpa menunggu semua tugas tuntas.
          </p>
          <.input
            field={@complete_form[:reason]}
            type="text"
            label="Alasan (wajib)"
            required
          />
          <button type="submit" class="btn btn-success mt-2 min-h-11 w-full sm:w-auto">
            Selesai Manual
          </button>
        </.form>
        <.form for={@cancel_form} id="onboarding-cancel-form" phx-submit="cancel">
          <h3 class="pb-1 font-semibold">Batalkan Onboarding</h3>
          <p class="pb-2 text-sm leading-relaxed text-base-content/70">
            Hentikan checklist ini; riwayatnya tetap tersimpan.
          </p>
          <.input field={@cancel_form[:reason]} type="text" label="Alasan (wajib)" required />
          <button
            type="submit"
            class="btn btn-error btn-outline mt-2 min-h-11 w-full sm:w-auto"
            data-confirm="Batalkan onboarding ini?"
          >
            Batalkan
          </button>
        </.form>
      </section>

      <section id="onboarding-history" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-2 text-lg font-semibold tracking-tight">Riwayat</h2>
        <ul class="divide-y divide-base-300/60 text-sm">
          <li
            :for={history <- @onboarding.history}
            id={"onboarding-history-#{history.id}"}
            class="py-2 leading-relaxed break-words first:pt-0 last:pb-0"
          >
            <span class="font-medium">{History.action_label(history.action)}</span>
            <span :if={history.detail}>· {history.detail}</span>
            <span class="text-base-content/60">
              · {Hris.Attendance.format_jakarta_datetime(history.inserted_at)} WIB
              <span :if={history.actor}>· {history.actor.email}</span>
            </span>
            <span :if={@can_manage && history.reason} class="block text-base-content/70">
              Alasan: {history.reason}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
