defmodule HrisWeb.InterviewSayaLive do
  @moduledoc """
  "Interview Saya" (FR-12 Sprint 14): interviewer tanpa izin
  rekrutmen hanya melihat lamaran yang ditugaskan kepadanya,
  nama pelamar + CV, catatan sendiri saja; tanpa kontak lengkap,
  skor tes, nominal offer, catatan interviewer lain, pipeline.
  """
  use HrisWeb, :live_view

  alias Hris.Recruitment
  alias Hris.Recruitment.Interview

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Interview Saya")
     |> load_interviews()}
  end

  defp load_interviews(socket) do
    assign(
      socket,
      :interviews,
      Recruitment.list_my_interviews(socket.assigns.current_scope.user)
    )
  end

  @impl true
  def handle_event("submit_note", %{"_id" => id, "note" => params}, socket) do
    user = socket.assigns.current_scope.user

    with %Interview{} = interview <- Recruitment.get_interview(id),
         {:ok, _updated} <- Recruitment.submit_interview_note(user, interview, params) do
      {:noreply,
       socket
       |> put_flash(:info, "Catatan interview tersimpan.")
       |> load_interviews()}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
      _ -> {:noreply, put_flash(socket, :error, "Interview tidak ditemukan.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/interview-saya">
      <.header>
        Interview Saya
        <:subtitle>
          Lamaran yang ditugaskan kepada Anda sebagai interviewer.
        </:subtitle>
      </.header>

      <p
        :if={@interviews == []}
        id="interview-saya-empty"
        class="rounded-box bg-base-200/60 p-6 text-center"
      >
        Belum ada interview yang ditugaskan kepada Anda.
      </p>

      <div class="space-y-3">
        <article
          :for={interview <- @interviews}
          id={"my-interview-#{interview.id}"}
          class="rounded-box bg-base-200/60 p-4"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="text-lg font-semibold">{interview.application.applicant.name}</span>
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Interview.status_label(interview.status)}
            </span>
          </p>
          <p class="pt-1 text-sm text-base-content/70">
            {interview.application.job_opening.title} · {Hris.Attendance.format_jakarta_datetime(
              interview.scheduled_at
            )} WIB <span :if={interview.place}>· {interview.place}</span>
          </p>

          <div :if={interview.application.cv_storage_key} class="pt-3">
            <a
              id={"my-interview-cv-#{interview.id}"}
              href={~p"/hr/rekrutmen/lamaran/#{interview.application_id}/cv"}
              target="_blank"
              rel="noopener"
              class="btn btn-primary btn-soft min-h-11"
            >
              Lihat CV
            </a>
          </div>

          <div :if={interview.submitted_at} class="pt-3 text-sm">
            <p class="font-medium">
              Rekomendasi Anda: {Interview.recommendation_label(interview.recommendation)}
            </p>
            <p class="whitespace-pre-line pt-1">{interview.note}</p>
          </div>

          <.form
            :let={_f}
            :if={is_nil(interview.submitted_at) and interview.status != "batal"}
            for={%{}}
            as={:note}
            id={"my-interview-note-form-#{interview.id}"}
            phx-submit="submit_note"
            class="mt-3 grid gap-3 sm:grid-cols-2"
          >
            <input type="hidden" name="_id" value={interview.id} />
            <div>
              <label class="label"><span>Rekomendasi</span></label>
              <select name="note[recommendation]" required class="select w-full">
                <option :for={rec <- Interview.recommendations()} value={rec}>
                  {Interview.recommendation_label(rec)}
                </option>
              </select>
            </div>
            <div>
              <label class="label"><span>Catatan hasil</span></label>
              <textarea name="note[note]" required rows="3" class="textarea w-full"></textarea>
            </div>
            <div class="sm:col-span-2">
              <button type="submit" class="btn btn-primary min-h-11">
                Simpan Catatan
              </button>
            </div>
          </.form>
        </article>
      </div>
    </Layouts.app>
    """
  end

  defp error_message(:unauthorized), do: "Anda tidak berhak mengisi catatan interview ini."
  defp error_message(:interview_cancelled), do: "Interview sudah dibatalkan."
  defp error_message(:note_already_submitted), do: "Catatan sudah terkirim dan tidak bisa diubah."
  defp error_message(%Ecto.Changeset{}), do: "Catatan dan rekomendasi wajib diisi."
  defp error_message(_other), do: "Terjadi kesalahan. Coba lagi."
end
