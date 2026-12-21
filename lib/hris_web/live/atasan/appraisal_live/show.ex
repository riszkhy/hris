defmodule HrisWeb.Atasan.AppraisalLive.Show do
  @moduledoc """
  Detail appraisal bawahan untuk penilai (FR-13 Sprint 15):
  setujui/kembalikan goals, isi penilaian atasan, rekomendasi,
  hasil terbit. Atasan saat ini bukan penilai hanya melihat hasil
  terbit. Ditegakkan `Hris.Appraisal.access/2`.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents

  alias Hris.Appraisal
  alias Hris.Appraisal.Participant

  @impl true
  def mount(%{"participant_id" => participant_id}, _session, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.get_participant(user, participant_id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Peserta appraisal tidak ditemukan atau bukan tugas Anda.")
         |> push_navigate(to: ~p"/atasan/appraisal")}

      participant ->
        {:ok,
         socket
         |> assign(:page_title, "Appraisal #{participant.employee.name}")
         |> assign(:participant_id, participant.id)
         |> load_detail()}
    end
  end

  defp load_detail(socket) do
    user = socket.assigns.current_scope.user
    participant = Appraisal.get_participant(user, socket.assigns.participant_id)
    detail = Appraisal.participant_detail(user, participant)

    socket
    |> assign(:detail, detail)
    |> assign(:participant, detail.participant)
    |> assign(:cycle, detail.cycle)
    |> assign(:access, detail.access)
    |> assign(:goal_rows, goal_rows(detail))
    |> assign(:history, Appraisal.history_for_employee(user, detail.participant.employee_id))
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
        {:noreply, socket |> put_flash(:info, success_message) |> load_detail()}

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
            "Goals diajukan ke karyawan untuk diakui."
          )
        else
          act(socket, {:ok, saved}, "Draf goals tersimpan.")
        end

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("decide_goals", %{"decision" => decision} = params, socket) do
    act(
      socket,
      Appraisal.decide_goals(user(socket), participant(socket), decision, params["reason"]),
      "Keputusan goals tersimpan."
    )
  end

  def handle_event("set_goals_unilateral", %{"reason" => reason}, socket) do
    act(
      socket,
      Appraisal.set_goals_unilateral(user(socket), participant(socket), reason),
      "Goals ditetapkan sepihak beralasan."
    )
  end

  def handle_event("scores_form", %{"scores" => scores, "_action" => action}, socket) do
    result =
      if action == "submit" do
        Appraisal.submit_supervisor_scores(user(socket), participant(socket), scores)
      else
        Appraisal.save_supervisor_scores(user(socket), participant(socket), scores)
      end

    act(
      socket,
      result,
      if(action == "submit",
        do: "Penilaian atasan terkirim; menunggu tinjauan HR.",
        else: "Draf penilaian atasan tersimpan."
      )
    )
  end

  def handle_event("set_recommendation", params, socket) do
    act(
      socket,
      Appraisal.set_recommendation(user(socket), participant(socket), params),
      "Rekomendasi tindak lanjut tersimpan."
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/appraisal">
      <.header>
        {@participant.employee.name}
        <:subtitle>
          {@cycle.name} · {status_label(@participant.employee_status_snapshot)} · {@participant.department_name_snapshot ||
            "-"}
        </:subtitle>
        <:actions>
          <.stage_badge stage={@participant.stage} />
          <.link navigate={~p"/atasan/appraisal"} class="btn btn-ghost min-h-11">Kembali</.link>
        </:actions>
      </.header>

      <p
        :if={not @access.rater and @participant.stage == "diterbitkan"}
        class="rounded-box bg-info/10 p-3 text-sm ring-1 ring-info/40"
      >
        Anda atasan langsung saat ini; hasil terbit ini untuk tindak lanjut bawahan Anda.
        Penilaian siklus ini dilakukan penilai snapshot.
      </p>

      <section class="space-y-3 rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">
          Goals
          <span class="badge badge-outline badge-sm">
            {Participant.goals_status_label(@participant.goals_status)}
          </span>
        </h2>
        <.goals_list :if={@access.view_goals} goals={@detail.goals} />
        <p :if={@participant.goals_return_reason} class="text-sm">
          Alasan pengembalian: {@participant.goals_return_reason}
        </p>

        <.goals_form
          :if={
            (@access.rater and @participant.stage == "goals" and
               @participant.goals_status in ["belum", "dikembalikan"]) or
              (@access.rater and @participant.goals_status == "draf" and
                 @participant.goals_author_user_id == @current_scope.user.id)
          }
          rows={@goal_rows}
          id="rater-goals-form"
        />

        <div
          :if={
            @access.rater and @participant.goals_status == "diajukan" and
              @participant.goals_awaiting == "atasan"
          }
          class="flex flex-wrap gap-2"
        >
          <button
            type="button"
            phx-click="decide_goals"
            phx-value-decision="setujui"
            id="approve-goals"
            class="btn btn-primary min-h-11"
          >
            Setujui Goals
          </button>
          <.form
            for={%{}}
            id="return-goals-form"
            phx-submit="decide_goals"
            class="flex flex-wrap gap-2"
          >
            <input type="hidden" name="decision" value="kembalikan" />
            <input
              type="text"
              name="reason"
              required
              placeholder="Alasan pengembalian"
              class="input input-bordered min-h-11"
              aria-label="Alasan pengembalian goals"
            />
            <button type="submit" class="btn btn-outline min-h-11">Kembalikan Goals</button>
          </.form>
        </div>

        <.form
          :if={@access.rater and @participant.goals_status in ["diajukan", "dikembalikan"]}
          for={%{}}
          id="unilateral-goals-form"
          phx-submit="set_goals_unilateral"
          class="flex flex-wrap gap-2"
        >
          <input
            type="text"
            name="reason"
            required
            placeholder="Alasan penetapan sepihak (karyawan diam)"
            class="input input-bordered min-h-11"
            aria-label="Alasan penetapan sepihak"
          />
          <button type="submit" class="btn btn-outline min-h-11">Tetapkan Sepihak</button>
        </.form>
      </section>

      <section class="space-y-3 rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Penilaian</h2>
        <p class="text-sm text-base-content/70">
          Penilaian diri: {cond do
            @participant.self_skipped_without_account -> "dilewati (tanpa akun)"
            @participant.self_submitted_at -> "terkirim, tampil berdampingan di bawah"
            true -> "belum terkirim (isinya belum terlihat Anda)"
          end}
        </p>

        <.scores_form
          :if={@access.rater and @participant.stage == "penilaian_atasan"}
          detail={@detail}
          scores={@detail.supervisor_scores}
          comment={@participant.supervisor_comment}
          id="supervisor-scores-form"
          submit_label="Kirim Penilaian Atasan"
          note="Nilai diri tidak masuk nilai akhir; nilai akhir dari nilai atasan berbobot goals/aspek. Karyawan baru melihat nilai Anda sesudah hasil diterbitkan HR."
        />

        <div :if={@participant.stage != "penilaian_atasan"}>
          <.scores_table
            detail={@detail}
            show_self={@access.view_self_scores}
            show_supervisor={@access.view_supervisor_scores}
          />
          <p
            :if={not is_nil(@participant.self_comment) and @access.view_self_scores}
            class="mt-2 text-sm"
          >
            <strong>Komentar diri:</strong> {@participant.self_comment}
          </p>
          <p
            :if={not is_nil(@participant.supervisor_comment) and @access.view_supervisor_scores}
            class="mt-1 text-sm"
          >
            <strong>Komentar atasan:</strong> {@participant.supervisor_comment}
          </p>
        </div>

        <.form
          :if={@access.rater and @participant.stage in ["tinjauan_hr", "kalibrasi"]}
          for={%{}}
          id="recommendation-form"
          phx-submit="set_recommendation"
          class="grid gap-2 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text text-sm font-medium">Rekomendasi tindak lanjut</span>
            <select name="recommendation_category" class="select select-bordered min-h-11">
              <option value="">Tanpa rekomendasi</option>
              <option
                :for={category <- Appraisal.recommendation_categories()}
                value={category}
                selected={@participant.recommendation_category == category}
              >
                {Appraisal.recommendation_label(category)}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text text-sm font-medium">Teks rekomendasi</span>
            <input
              type="text"
              name="recommendation_text"
              value={@participant.recommendation_text}
              class="input input-bordered min-h-11"
            />
          </label>
          <button type="submit" class="btn btn-outline min-h-11">Simpan Rekomendasi</button>
        </.form>
      </section>

      <section
        :if={@participant.stage == "diterbitkan"}
        class="space-y-3 rounded-box bg-base-200/60 p-4"
      >
        <h2 class="font-semibold">Hasil Terbit</h2>
        <.published_result detail={@detail} />
      </section>

      <section :if={@history != []} class="space-y-2">
        <h2 class="font-semibold">Riwayat Appraisal Bawahan</h2>
        <ul class="space-y-2 text-sm">
          <li
            :for={participant <- @history}
            id={"subordinate-history-#{participant.id}"}
            class="flex flex-wrap items-center gap-2 rounded-box bg-base-200/60 p-3"
          >
            <span class="font-medium">{participant.cycle.name} ({participant.cycle.year})</span>
            <.stage_badge stage={participant.stage} />
            <span :if={participant.stage == "diterbitkan"}>
              Nilai resmi {Appraisal.format_score(participant.official_score)}
            </span>
            <.category_badge
              :if={participant.stage == "diterbitkan"}
              category={participant.category}
            />
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
