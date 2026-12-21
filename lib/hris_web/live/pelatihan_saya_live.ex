defmodule HrisWeb.PelatihanSayaLive do
  @moduledoc """
  Pelatihan Saya (FR-14 Sprint 16, OI-32): sesi mendatang diri
  sendiri (terdaftar/daftar tunggu + posisi), riwayat pelatihan +
  status + nilai sendiri + tautan sertifikat sendiri, dan status
  kepatuhan pelatihan wajib dirinya. Tanpa biaya, tanpa peserta
  lain. Akun tanpa tautan karyawan melihat pesan jelas.
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.Training
  alias Hris.Training.Participant

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Training.employee_for_actor(user)

    socket = assign(socket, :page_title, "Pelatihan Saya") |> assign(:employee, employee)

    socket =
      if employee do
        participants = Training.my_participants(employee.id)
        now = Hris.Attendance.utc_now()

        upcoming =
          Enum.filter(participants, fn participant ->
            Participant.active?(participant) and
              participant.session.status in ["terjadwal", "berjalan"] and
              DateTime.compare(participant.session.ends_at, now) == :gt
          end)

        history = participants -- upcoming

        waitlist_ranks =
          Map.new(
            Enum.filter(participants, &(&1.status == "daftar_tunggu")),
            &{&1.id, Training.waitlist_rank(&1)}
          )

        socket
        |> assign(:upcoming, Enum.sort_by(upcoming, & &1.session.starts_at, DateTime))
        |> assign(:history, history)
        |> assign(:waitlist_ranks, waitlist_ranks)
        |> assign(:compliance, Training.my_compliance(employee))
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
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/pelatihan-saya">
      <.header>
        Pelatihan Saya
        <:subtitle>
          Jadwal dan riwayat pelatihan Anda. Peserta didaftarkan HR;
          hubungi HR bila ada jadwal yang bentrok dengan shift Anda.
        </:subtitle>
      </.header>

      <p
        :if={is_nil(@employee)}
        id="training-no-employee"
        class="rounded-box bg-warning/15 p-4 text-sm"
      >
        Akun Anda belum terhubung ke data karyawan, jadi jadwal pelatihan pribadi
        belum bisa ditampilkan. Hubungi HR untuk menghubungkan akun Anda.
      </p>

      <section :if={@employee} class="space-y-3">
        <h2 class="font-semibold">Sesi Mendatang</h2>
        <p :if={@upcoming == []} id="training-my-upcoming-empty" class="text-sm">
          Belum ada sesi pelatihan mendatang untuk Anda.
        </p>
        <.participant_card
          :for={participant <- @upcoming}
          participant={participant}
          waitlist_rank={@waitlist_ranks[participant.id]}
        />
      </section>

      <section
        :if={@employee && @compliance != []}
        id="training-my-compliance"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">Pelatihan Wajib Saya</h2>
        <ul class="space-y-1 text-sm">
          <li
            :for={row <- @compliance}
            class="flex min-h-11 flex-wrap items-center gap-2"
          >
            <span class="font-medium">{row.catalog.title}</span>
            <.compliance_badge status={row.status} />
            <span :if={row.certificate_expires_on} class="opacity-70">
              kedaluwarsa {Calendar.strftime(row.certificate_expires_on, "%d/%m/%Y")}
            </span>
          </li>
        </ul>
      </section>

      <section :if={@employee} class="space-y-3">
        <h2 class="font-semibold">Riwayat Pelatihan</h2>
        <p :if={@history == []} class="text-sm">Belum ada riwayat pelatihan.</p>
        <.participant_card
          :for={participant <- @history}
          participant={participant}
          waitlist_rank={@waitlist_ranks[participant.id]}
        />
      </section>
    </Layouts.app>
    """
  end
end
