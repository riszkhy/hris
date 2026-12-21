defmodule HrisWeb.Atasan.TrainingLive.Index do
  @moduledoc """
  Pelatihan Bawahan (FR-14 Sprint 16, OI-32): bawahan langsung
  yang terdaftar sesi mendatang + riwayat selesai bawahan +
  bawahan belum patuh pelatihan wajib. Murni baca, tanpa biaya,
  difilter hubungan atasan langsung di query konteks.
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.Training
  alias Hris.Training.Participant

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Training.employee_for_actor(user)

    socket =
      socket
      |> assign(:page_title, "Pelatihan Bawahan")
      |> assign(:employee, employee)

    socket =
      if employee do
        participants = Training.subordinate_participants(employee.id)
        now = Hris.Attendance.utc_now()

        upcoming =
          participants
          |> Enum.filter(fn participant ->
            Participant.active?(participant) and
              participant.session.status in ["terjadwal", "berjalan"] and
              DateTime.compare(participant.session.ends_at, now) == :gt
          end)
          |> Enum.sort_by(& &1.session.starts_at, DateTime)

        history =
          Enum.filter(participants, fn participant ->
            participant.status in ["selesai", "tidak_selesai", "hadir", "tidak_hadir"] or
              participant.session.status == "selesai"
          end)

        waitlist_ranks =
          Map.new(
            Enum.filter(participants, &(&1.status == "daftar_tunggu")),
            &{&1.id, Training.waitlist_rank(&1)}
          )

        socket
        |> assign(:upcoming, upcoming)
        |> assign(:history, history)
        |> assign(:waitlist_ranks, waitlist_ranks)
        |> assign(:compliance, Training.subordinate_compliance(employee.id))
      else
        socket
        |> assign(:upcoming, [])
        |> assign(:history, [])
        |> assign(:waitlist_ranks, %{})
        |> assign(:compliance, [])
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/pelatihan">
      <.header>
        Pelatihan Bawahan
        <:subtitle>
          Jadwal dan riwayat pelatihan bawahan langsung Anda. Pendaftaran peserta
          adalah wewenang HR.
        </:subtitle>
      </.header>

      <p
        :if={is_nil(@employee)}
        id="training-atasan-no-employee"
        class="rounded-box bg-warning/15 p-4 text-sm"
      >
        Akun Anda belum terhubung ke data karyawan, jadi daftar bawahan belum bisa
        ditampilkan. Hubungi HR untuk menghubungkan akun Anda.
      </p>

      <section
        :if={@employee && @compliance != []}
        id="training-subordinate-compliance"
        class="rounded-box bg-warning/10 p-4"
      >
        <h2 class="pb-2 font-semibold">Bawahan Belum Patuh Pelatihan Wajib</h2>
        <div :for={entry <- @compliance} class="pb-2">
          <h3 class="text-sm font-semibold">{entry.catalog.title}</h3>
          <ul class="space-y-1 text-sm">
            <li
              :for={row <- entry.rows}
              class="flex min-h-11 flex-wrap items-center gap-2"
            >
              <span class="font-medium">{row.employee.name}</span>
              <.compliance_badge status={row.status} />
              <span :if={row.certificate_expires_on} class="opacity-70">
                kedaluwarsa {Calendar.strftime(row.certificate_expires_on, "%d/%m/%Y")}
              </span>
            </li>
          </ul>
        </div>
      </section>

      <section :if={@employee} class="space-y-3">
        <h2 class="font-semibold">Sesi Mendatang Bawahan</h2>
        <p :if={@upcoming == []} id="training-subordinate-upcoming-empty" class="text-sm">
          Belum ada bawahan langsung yang terdaftar sesi mendatang.
        </p>
        <.participant_card
          :for={participant <- @upcoming}
          participant={participant}
          show_employee={true}
          waitlist_rank={@waitlist_ranks[participant.id]}
        />
      </section>

      <section :if={@employee} class="space-y-3">
        <h2 class="font-semibold">Riwayat Pelatihan Bawahan</h2>
        <p :if={@history == []} class="text-sm">Belum ada riwayat pelatihan bawahan.</p>
        <.participant_card
          :for={participant <- @history}
          participant={participant}
          show_employee={true}
          waitlist_rank={@waitlist_ranks[participant.id]}
        />
      </section>
    </Layouts.app>
    """
  end
end
