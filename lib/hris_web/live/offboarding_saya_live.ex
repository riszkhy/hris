defmodule HrisWeb.OffboardingSayaLive do
  @moduledoc """
  Offboarding Saya (FR-16 Sprint 18): checklist proses keluar
  diri sendiri selama akun aktif dan karyawan dikabari (bukan
  meninggal), tanpa jenis keluar/rincian alasan/tugas sensitif;
  progres dihitung dari tugas yang terlihat. Centang tugas
  `karyawan`. Tugas yang ditunjuk ke akun ini tampil terpisah.
  Menu hanya tampil bila ada offboarding berjalan yang dikabari.
  """
  use HrisWeb, :live_view

  import HrisWeb.OffboardingComponents

  alias Hris.Offboarding
  alias HrisWeb.OffboardingLiveHelpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Offboarding Saya") |> load_data()}
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    employee = Offboarding.employee_for_actor(user)

    socket
    |> assign(:employee, employee)
    |> assign(:entry, employee && Offboarding.my_offboarding(employee.id, user))
    |> assign(:assigned, Offboarding.assigned_tasks(user.id, user))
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
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/offboarding-saya">
      <.header>
        Offboarding Saya
        <:subtitle>
          Checklist proses keluar Anda. Tugas otomatis terpenuhi sendiri saat
          datanya lengkap; tugas Anda centang sendiri sesudah dikerjakan.
          Salinan slip terakhir dan paklaring diserahkan HR.
        </:subtitle>
      </.header>

      <p
        :if={is_nil(@employee)}
        id="offboarding-no-employee"
        class="rounded-box bg-warning/15 p-4 text-sm"
      >
        Akun Anda belum terhubung ke data karyawan, jadi checklist proses
        keluar pribadi belum bisa ditampilkan. Hubungi HR untuk menghubungkan akun Anda.
      </p>

      <div
        :if={@employee && is_nil(@entry) && @assigned == []}
        id="offboarding-saya-empty"
        class="rounded-box bg-base-200/60 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
      >
        <.icon name="hero-clipboard-document-check" class="mx-auto size-10 text-base-content/40" />
        <p class="mx-auto max-w-md pt-2 text-sm leading-relaxed text-base-content/70">
          Tidak ada proses keluar berjalan untuk Anda saat ini.
        </p>
      </div>

      <section :if={@entry} id="offboarding-saya" class="space-y-3">
        <div class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
            <h2 class="text-lg font-semibold tracking-tight">
              Hari kerja terakhir {Offboarding.format_date(@entry.offboarding.effective_on)}
            </h2>
            <.offboarding_status_badge status={@entry.offboarding.status} />
          </div>
          <.progress_bar entry={@entry} />
        </div>
        <.task_card
          :for={task_entry <- @entry.tasks}
          offboarding={@entry.offboarding}
          task_entry={task_entry}
          actor={@current_scope.user}
          can_manage={@can_manage}
          user_options={@user_options}
        />
      </section>

      <section :if={@assigned != []} id="offboarding-assigned" class="space-y-3">
        <h2 class="text-lg font-semibold tracking-tight">Tugas yang Ditunjuk ke Saya</h2>
        <div :for={assigned <- @assigned} class="space-y-1">
          <p class="text-sm text-base-content/70 break-words">
            Proses keluar {assigned.offboarding.snapshot_name}
          </p>
          <.task_card
            offboarding={assigned.offboarding}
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
