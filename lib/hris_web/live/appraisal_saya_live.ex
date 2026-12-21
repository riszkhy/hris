defmodule HrisWeb.AppraisalSayaLive do
  @moduledoc """
  Appraisal Saya (FR-13 Sprint 15): goals saya, penilaian diri,
  hasil terbit + tanggapan, riwayat siklus lalu. Hanya peserta
  milik akun login, ditegakkan `Hris.Appraisal.access/2`; nilai
  atasan tidak terlihat sebelum hasil diterbitkan.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents

  alias Hris.Appraisal
  alias Hris.Appraisal.Participant
  alias Hris.Scheduling

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)
    participations = Appraisal.my_participations(user)

    selected =
      Enum.find(participations, &(to_string(&1.id) == params["peserta"])) ||
        List.first(participations)

    {:ok,
     socket
     |> assign(:page_title, "Appraisal Saya")
     |> assign(:employee, employee)
     |> assign(:participations, participations)
     |> assign(:selected_id, selected && selected.id)
     |> load_detail()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    participations = socket.assigns.participations

    selected =
      Enum.find(participations, &(to_string(&1.id) == params["peserta"])) ||
        List.first(participations)

    {:noreply, socket |> assign(:selected_id, selected && selected.id) |> load_detail()}
  end

  defp load_detail(socket) do
    user = socket.assigns.current_scope.user

    case socket.assigns.selected_id &&
           Appraisal.get_participant(user, socket.assigns.selected_id) do
      nil ->
        socket |> assign(:detail, nil) |> assign(:participant, nil) |> assign(:goal_rows, [])

      participant ->
        detail = Appraisal.participant_detail(user, participant)

        socket
        |> assign(:detail, detail)
        |> assign(:participant, detail.participant)
        |> assign(:cycle, detail.cycle)
        |> assign(:access, detail.access)
        |> assign(:goal_rows, goal_rows(detail))
    end
  end

  defp goal_rows(detail) do
    rows =
      Enum.map(detail.goals, fn goal ->
        %{
          "id" => to_string(goal.id),
          "title" => goal.title,
          "target" => goal.target || "",
          "weight" => to_string(goal.weight)
        }
      end)

    if rows == [] do
      for _ <- 1..3, do: %{"id" => "", "title" => "", "target" => "", "weight" => ""}
    else
      rows
    end
  end

  defp act(socket, result, success_message) do
    case result do
      {:ok, _participant} ->
        {:noreply,
         socket
         |> put_flash(:info, success_message)
         |> assign(
           :participations,
           Appraisal.my_participations(socket.assigns.current_scope.user)
         )
         |> load_detail()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp user(socket), do: socket.assigns.current_scope.user
  defp participant(socket), do: socket.assigns.participant

  @impl true
  def handle_event("add_goal_row", _params, socket) do
    rows =
      socket.assigns.goal_rows ++ [%{"id" => "", "title" => "", "target" => "", "weight" => ""}]

    {:noreply, assign(socket, :goal_rows, rows)}
  end

  def handle_event("remove_goal_row", %{"index" => index}, socket) do
    {:noreply,
     assign(
       socket,
       :goal_rows,
       List.delete_at(socket.assigns.goal_rows, String.to_integer(index))
     )}
  end

  def handle_event("goals_form", %{"goals" => goals, "_action" => action}, socket) do
    case Appraisal.save_goals(user(socket), participant(socket), goals) do
      {:ok, saved} ->
        if action == "submit" do
          act(
            socket,
            Appraisal.submit_goals(user(socket), saved),
            "Goals diajukan ke penilai untuk persetujuan."
          )
        else
          act(socket, {:ok, saved}, "Draf goals tersimpan (hanya Anda yang melihat).")
        end

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("decide_goals", %{"decision" => decision} = params, socket) do
    act(
      socket,
      Appraisal.decide_goals(user(socket), participant(socket), decision, params["reason"]),
      if(decision == "setujui",
        do: "Goals disetujui dan terkunci. Lanjut penilaian diri.",
        else: "Goals dikembalikan ke penilai."
      )
    )
  end

  def handle_event("scores_form", %{"scores" => scores, "_action" => action}, socket) do
    result =
      if action == "submit" do
        Appraisal.submit_self_scores(user(socket), participant(socket), scores)
      else
        Appraisal.save_self_scores(user(socket), participant(socket), scores)
      end

    act(
      socket,
      result,
      if(action == "submit",
        do: "Penilaian diri terkirim ke penilai.",
        else: "Draf penilaian diri tersimpan (belum terlihat penilai/HR)."
      )
    )
  end

  def handle_event("set_response", %{"response_text" => text}, socket) do
    act(
      socket,
      Appraisal.set_response(user(socket), participant(socket), text),
      "Tanggapan tersimpan."
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/appraisal-saya">
      <.header>
        Appraisal Saya
        <:subtitle>
          Goals, penilaian diri, dan hasil appraisal tahunan Anda.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi appraisal belum bisa
          ditampilkan. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee && @participations == []} id="no-participation" class="alert">
        <p>
          Anda belum menjadi peserta siklus appraisal. HR membuka siklus tahunan dari menu Appraisal.
        </p>
      </div>

      <div :if={@detail} class="space-y-4">
        <nav :if={length(@participations) > 1} class="flex flex-wrap gap-2" aria-label="Siklus saya">
          <.link
            :for={participation <- @participations}
            patch={~p"/appraisal-saya?peserta=#{participation.id}"}
            class={[
              "btn btn-sm min-h-11",
              participation.id == @selected_id && "btn-primary",
              participation.id != @selected_id && "btn-outline"
            ]}
          >
            {participation.cycle.name}
          </.link>
        </nav>

        <section class="space-y-2 rounded-box bg-base-200/60 p-4">
          <div class="flex flex-wrap items-center gap-2">
            <h2 class="text-lg font-semibold">{@cycle.name}</h2>
            <.cycle_status_badge status={@cycle.status} />
            <.stage_badge stage={@participant.stage} />
          </div>
          <p class="text-sm text-base-content/70">
            Penilai: {(@participant.rater_employee && @participant.rater_employee.name) || "HR"}
            <span :if={@participant.without_supervisor}>(tanpa atasan)</span>
            · bobot goals {@cycle.goals_weight}% / aspek {@cycle.aspects_weight}%
          </p>
          <p :if={deadline_text(@cycle, @participant)} class="text-sm font-medium">
            {deadline_text(@cycle, @participant)}
          </p>
          <p
            :if={@participant.stage == "tidak_dinilai"}
            id="not-rated-note"
            class="rounded-box bg-error/10 p-3 text-sm ring-1 ring-error/40"
          >
            Anda tercatat tidak dinilai pada siklus ini. Hubungi HR bila ada pertanyaan.
          </p>
        </section>

        <section
          :if={@participant.stage != "tidak_dinilai"}
          class="space-y-3 rounded-box bg-base-200/60 p-4"
        >
          <h2 class="font-semibold">
            Goals
            <span class="badge badge-outline badge-sm">
              {Participant.goals_status_label(@participant.goals_status)}
            </span>
          </h2>
          <p :if={@participant.goals_status == "tanpa_goals"} class="text-sm">
            Siklus ini tanpa goals; nilai akhir dari aspek saja.
          </p>
          <.goals_list
            :if={@access.view_goals and @participant.goals_status != "tanpa_goals"}
            goals={@detail.goals}
          />
          <p :if={@participant.goals_return_reason} class="text-sm">
            Alasan pengembalian: {@participant.goals_return_reason}
          </p>

          <.goals_form
            :if={
              @participant.stage == "goals" and
                @participant.goals_status in ["belum", "draf", "dikembalikan"] and
                (@participant.goals_status != "draf" or
                   @participant.goals_author_user_id == @current_scope.user.id)
            }
            rows={@goal_rows}
            id="my-goals-form"
          />
          <p
            :if={
              @participant.stage == "goals" and @participant.goals_status == "draf" and
                @participant.goals_author_user_id != @current_scope.user.id
            }
            class="text-sm text-base-content/70"
          >
            Goals sedang disusun penilai/HR dan belum diajukan ke Anda.
          </p>

          <div
            :if={
              @participant.goals_status == "diajukan" and @participant.goals_awaiting == "karyawan"
            }
            class="space-y-2"
          >
            <p class="text-sm">Goals di atas diajukan penilai/HR untuk Anda pahami.</p>
            <div class="flex flex-wrap gap-2">
              <button
                type="button"
                phx-click="decide_goals"
                phx-value-decision="setujui"
                id="acknowledge-goals"
                class="btn btn-primary min-h-11"
              >
                Saya Pahami
              </button>
              <.form
                for={%{}}
                id="return-my-goals-form"
                phx-submit="decide_goals"
                class="flex flex-wrap gap-2"
              >
                <input type="hidden" name="decision" value="kembalikan" />
                <input
                  type="text"
                  name="reason"
                  required
                  placeholder="Alasan mengembalikan"
                  class="input input-bordered min-h-11"
                  aria-label="Alasan mengembalikan goals"
                />
                <button type="submit" class="btn btn-outline min-h-11">Kembalikan</button>
              </.form>
            </div>
          </div>
          <p
            :if={@participant.goals_status == "diajukan" and @participant.goals_awaiting == "atasan"}
            class="text-sm text-base-content/70"
          >
            Goals menunggu persetujuan penilai/HR.
          </p>
        </section>

        <section
          :if={@participant.stage == "penilaian_diri"}
          class="space-y-3 rounded-box bg-base-200/60 p-4"
        >
          <h2 class="font-semibold">Penilaian Diri</h2>
          <.scores_form
            detail={@detail}
            scores={@detail.self_scores}
            comment={@participant.self_comment}
            id="self-scores-form"
            submit_label="Kirim Penilaian Diri"
            note="Nilai diri adalah bahan diskusi dan tidak masuk hitungan nilai akhir. Draf belum terlihat penilai/HR; sesudah dikirim isian terkunci."
          />
        </section>

        <section
          :if={@participant.stage in ["penilaian_atasan", "tinjauan_hr", "kalibrasi"]}
          class="space-y-3 rounded-box bg-base-200/60 p-4"
        >
          <h2 class="font-semibold">Penilaian Anda Terkirim</h2>
          <p class="text-sm text-base-content/70">
            Tahap saat ini: {Participant.stage_label(@participant.stage)}.
            Nilai atasan baru terlihat sesudah hasil diterbitkan HR.
          </p>
          <.scores_table detail={@detail} show_supervisor={false} />
          <p :if={@participant.self_comment} class="text-sm">
            <strong>Komentar diri:</strong> {@participant.self_comment}
          </p>
        </section>

        <section
          :if={@participant.stage == "diterbitkan"}
          class="space-y-4 rounded-box bg-base-200/60 p-4"
        >
          <h2 class="font-semibold">Hasil Appraisal</h2>
          <.published_result detail={@detail} />

          <.form
            :if={@cycle.status != "ditutup"}
            for={%{}}
            id="response-form"
            phx-submit="set_response"
            class="space-y-2"
          >
            <label class="form-control">
              <span class="label-text font-medium">Tanggapan Anda atas hasil ini</span>
              <textarea
                name="response_text"
                rows="3"
                class="textarea textarea-bordered w-full"
                placeholder="Tulis tanggapan (terlihat penilai + HR, tidak mengubah nilai)"
              >{@participant.response_text}</textarea>
            </label>
            <button type="submit" class="btn btn-outline min-h-11">Simpan Tanggapan</button>
          </.form>
        </section>

        <section class="space-y-2">
          <h2 class="font-semibold">Riwayat Siklus Saya</h2>
          <ul class="space-y-2 text-sm">
            <li
              :for={participation <- @participations}
              id={"my-history-#{participation.id}"}
              class="flex flex-wrap items-center gap-2 rounded-box bg-base-200/60 p-3"
            >
              <.link
                patch={~p"/appraisal-saya?peserta=#{participation.id}"}
                class="font-medium hover:underline"
              >
                {participation.cycle.name} ({participation.cycle.year})
              </.link>
              <.stage_badge stage={participation.stage} />
              <span :if={participation.stage == "diterbitkan"}>
                Nilai resmi {Appraisal.format_score(participation.official_score)}
              </span>
              <.category_badge
                :if={participation.stage == "diterbitkan"}
                category={participation.category}
              />
            </li>
          </ul>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp deadline_text(cycle, participant) do
    case Appraisal.stage_deadline(cycle, participant.stage) do
      nil ->
        nil

      deadline ->
        "Batas #{String.downcase(Participant.stage_label(participant.stage))}: " <>
          Hris.Notifications.Templates.format_date(deadline)
    end
  end
end
