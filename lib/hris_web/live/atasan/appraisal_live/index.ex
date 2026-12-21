defmodule HrisWeb.Atasan.AppraisalLive.Index do
  @moduledoc """
  Appraisal Bawahan (FR-13 Sprint 15): peserta yang dinilai user
  login sebagai penilai snapshot/pengganti + hasil terbit bawahan
  langsung saat ini. Ditegakkan hubungan karyawan di konteks.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents

  alias Hris.Appraisal

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Appraisal Bawahan")
     |> assign(:employee, Appraisal.employee_for_actor(user))
     |> assign(:tasks, Appraisal.rater_participations(user))
     |> assign(:published, Appraisal.published_subordinate_participations(user))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/appraisal">
      <.header>
        Appraisal Bawahan
        <:subtitle>
          Bawahan yang Anda nilai pada siklus appraisal, plus hasil terbit bawahan langsung Anda.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>Akun Anda belum terhubung ke data karyawan. Hubungi HR.</p>
      </div>

      <section :if={@employee} class="space-y-3">
        <h2 class="text-lg font-semibold">Tugas Penilaian Saya</h2>
        <p :if={@tasks == []} id="rater-tasks-empty" class="text-sm text-base-content/70">
          Belum ada bawahan yang Anda nilai. Tugas muncul saat HR membuka siklus appraisal.
        </p>
        <article
          :for={participant <- @tasks}
          id={"rater-task-#{participant.id}"}
          class="flex flex-wrap items-center gap-2 rounded-box bg-base-200/60 p-4 text-sm"
        >
          <.link
            navigate={~p"/atasan/appraisal/#{participant.id}"}
            class="font-semibold hover:underline"
          >
            {participant.employee.name}
          </.link>
          <span class="text-base-content/70">
            {participant.employee.employee_code} · {status_label(participant.employee_status_snapshot)} · {participant.cycle.name}
          </span>
          <.stage_badge stage={participant.stage} />
          <span :if={participant.stage == "diterbitkan"}>
            Nilai resmi {Appraisal.format_score(participant.official_score)}
          </span>
          <.category_badge
            :if={participant.stage == "diterbitkan"}
            category={participant.category}
          />
        </article>
      </section>

      <section :if={@employee && @published != []} class="space-y-3">
        <h2 class="text-lg font-semibold">Hasil Terbit Bawahan Langsung</h2>
        <article
          :for={participant <- @published}
          id={"published-subordinate-#{participant.id}"}
          class="flex flex-wrap items-center gap-2 rounded-box bg-base-200/60 p-4 text-sm"
        >
          <.link
            navigate={~p"/atasan/appraisal/#{participant.id}"}
            class="font-semibold hover:underline"
          >
            {participant.employee.name}
          </.link>
          <span class="text-base-content/70">{participant.cycle.name}</span>
          <span>Nilai resmi {Appraisal.format_score(participant.official_score)}</span>
          <.category_badge category={participant.category} />
        </article>
      </section>
    </Layouts.app>
    """
  end
end
