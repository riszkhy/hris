defmodule HrisWeb.Hr.AppraisalLive.ParticipantShow do
  @moduledoc """
  Detail peserta appraisal HR (FR-13 Sprint 15): goals, nilai
  diri/atasan, tinjauan, kalibrasi beralasan, rekomendasi,
  terbitkan/buka kembali, penilai pengganti, tidak dinilai,
  pengisian susulan, riwayat tahap. Mutasi hanya
  appraisal.manage, ditegakkan konteks.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents

  alias Hris.Appraisal
  alias Hris.Appraisal.{Calibration, Participant}

  @impl true
  def mount(%{"id" => cycle_id, "participant_id" => participant_id}, _session, socket) do
    user = socket.assigns.current_scope.user
    participant = Appraisal.get_participant(user, participant_id)

    if participant == nil or to_string(participant.cycle_id) != cycle_id do
      {:ok,
       socket
       |> put_flash(:error, "Peserta appraisal tidak ditemukan.")
       |> push_navigate(to: ~p"/hr/appraisal")}
    else
      {:ok,
       socket
       |> assign(:page_title, "Appraisal #{participant.employee.name}")
       |> assign(:participant_id, participant.id)
       |> assign(:rater_options, Appraisal.rater_options())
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
          act(socket, Appraisal.submit_goals(user(socket), saved), "Goals diajukan.")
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

  def handle_event("skip_goals", %{"reason" => reason}, socket) do
    act(
      socket,
      Appraisal.skip_goals(user(socket), participant(socket), reason),
      "Peserta ditandai tanpa goals; nilai akhir dari aspek saja."
    )
  end

  def handle_event("reopen_goals", %{"reason" => reason}, socket) do
    act(
      socket,
      Appraisal.reopen_goals(user(socket), participant(socket), reason),
      "Goals dibuka kembali; persetujuan ulang wajib."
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
        do: "Penilaian atasan terkirim; masuk tinjauan HR.",
        else: "Draf penilaian atasan tersimpan."
      )
    )
  end

  def handle_event("return_to_supervisor", %{"reason" => reason}, socket) do
    act(
      socket,
      Appraisal.return_to_supervisor(user(socket), participant(socket), reason),
      "Peserta dikembalikan ke tahap atasan."
    )
  end

  def handle_event("complete_review", params, socket) do
    act(
      socket,
      Appraisal.complete_review(user(socket), participant(socket), params),
      "Tinjauan selesai tanpa kalibrasi; siap diterbitkan."
    )
  end

  def handle_event("calibrate", params, socket) do
    act(
      socket,
      Appraisal.calibrate(user(socket), participant(socket), params),
      "Nilai akhir resmi dikalibrasi beralasan."
    )
  end

  def handle_event("set_recommendation", params, socket) do
    act(
      socket,
      Appraisal.set_recommendation(user(socket), participant(socket), params),
      "Rekomendasi tindak lanjut tersimpan."
    )
  end

  def handle_event("publish", _params, socket) do
    act(
      socket,
      Appraisal.publish_participant(user(socket), participant(socket)),
      "Hasil diterbitkan ke karyawan."
    )
  end

  def handle_event("reopen", %{"reason" => reason}, socket) do
    act(
      socket,
      Appraisal.reopen_participant(user(socket), participant(socket), reason),
      "Hasil dibuka kembali; terbit ulang wajib."
    )
  end

  def handle_event("mark_not_rated", %{"reason" => reason}, socket) do
    act(
      socket,
      Appraisal.mark_not_rated(user(socket), participant(socket), reason),
      "Peserta ditandai tidak dinilai beralasan."
    )
  end

  def handle_event("replace_rater", params, socket) do
    act(
      socket,
      Appraisal.replace_rater(
        user(socket),
        participant(socket),
        params["rater_employee_id"],
        params["reason_category"],
        params["reason"]
      ),
      "Penilai diganti beralasan; penilai lama kehilangan akses."
    )
  end

  def handle_event("open_late_filling", params, socket) do
    act(
      socket,
      Appraisal.open_late_filling(user(socket), participant(socket), params["reason"]),
      "Pengisian susulan dibuka untuk peserta ini."
    )
  end

  def handle_event("reactivate_self", _params, socket) do
    act(
      socket,
      Appraisal.reactivate_self_stage(user(socket), participant(socket)),
      "Tahap penilaian diri diaktifkan kembali."
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/appraisal">
      <.header>
        {@participant.employee.name}
        <:subtitle>
          {@cycle.name} · {@participant.employee.employee_code} · {status_label(
            @participant.employee_status_snapshot
          )} · {@participant.department_name_snapshot || "-"} / {@participant.position_name_snapshot ||
            "-"} ·
          penilai {(@participant.rater_employee && @participant.rater_employee.name) || "HR"}
        </:subtitle>
        <:actions>
          <.stage_badge stage={@participant.stage} />
          <.link navigate={~p"/hr/appraisal/#{@cycle.id}"} class="btn btn-ghost min-h-11">
            Kembali ke Siklus
          </.link>
        </:actions>
      </.header>

      <div class="flex flex-wrap gap-2 text-sm">
        <span :if={@participant.without_supervisor} class="badge badge-warning">
          Tanpa atasan — tahap atasan diisi HR
        </span>
        <span :if={@participant.self_skipped_without_account} class="badge badge-outline">
          Penilaian diri dilewati — tanpa akun
        </span>
        <span :if={@participant.added_manually} class="badge badge-outline">Ditambah manual</span>
        <span :if={@participant.supervisor_filled_by_hr} class="badge badge-outline">
          Penilaian atasan diisi HR berpenanda
        </span>
        <span :if={@participant.late_filling_open} class="badge badge-info">
          Pengisian susulan terbuka
        </span>
        <span :if={@participant.without_goals} class="badge badge-outline">Tanpa goals</span>
      </div>

      <p
        :if={@participant.stage == "tidak_dinilai" and @access.view_not_rated_reason}
        id="not-rated-reason"
        class="rounded-box bg-error/10 p-3 text-sm ring-1 ring-error/40"
      >
        <strong>Tidak dinilai.</strong> Alasan (hanya HR): {@participant.not_rated_reason}
      </p>

      <section class="space-y-3 rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">
          Goals
          <span class="badge badge-outline badge-sm">
            {Participant.goals_status_label(@participant.goals_status)}
          </span>
          <span :if={@participant.goals_awaiting} class="text-sm font-normal text-base-content/70">
            menunggu {if @participant.goals_awaiting == "atasan", do: "penilai/HR", else: "karyawan"}
          </span>
        </h2>
        <p
          :if={@participant.goals_status == "draf" and not @access.view_goals}
          class="text-sm text-base-content/70"
        >
          Goals masih draf penulisnya dan belum diajukan; isinya belum terlihat HR.
        </p>
        <.goals_list :if={@access.view_goals} goals={@detail.goals} />
        <p :if={@participant.goals_return_reason} class="text-sm">
          Alasan pengembalian: {@participant.goals_return_reason}
        </p>

        <div :if={@access.hr_manage} class="space-y-3">
          <.goals_form
            :if={
              (@participant.stage == "goals" and
                 @participant.goals_status in ["belum", "dikembalikan"]) or
                (@participant.goals_status == "draf" and
                   @participant.goals_author_user_id == @current_scope.user.id)
            }
            rows={@goal_rows}
            id="hr-goals-form"
          />

          <div
            :if={
              @participant.goals_status == "diajukan" and @participant.goals_awaiting == "atasan" and
                @participant.without_supervisor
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
              Setujui Goals (HR)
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
            :if={@participant.goals_status in ["diajukan", "dikembalikan"]}
            for={%{}}
            id="unilateral-goals-form"
            phx-submit="set_goals_unilateral"
            class="flex flex-wrap gap-2"
          >
            <input
              type="text"
              name="reason"
              required
              placeholder="Alasan penetapan sepihak"
              class="input input-bordered min-h-11"
              aria-label="Alasan penetapan sepihak"
            />
            <button type="submit" class="btn btn-outline min-h-11">Tetapkan Sepihak</button>
          </.form>

          <.form
            :if={@participant.stage == "goals" and @participant.goals_status != "disetujui"}
            for={%{}}
            id="skip-goals-form"
            phx-submit="skip_goals"
            class="flex flex-wrap gap-2"
          >
            <input
              type="text"
              name="reason"
              required
              placeholder="Alasan tanpa goals"
              class="input input-bordered min-h-11"
              aria-label="Alasan tanpa goals"
            />
            <button type="submit" class="btn btn-outline min-h-11">Tanpa Goals</button>
          </.form>

          <.form
            :if={
              @participant.goals_status in ["disetujui", "tanpa_goals"] and
                @participant.stage not in ["diterbitkan", "tidak_dinilai"]
            }
            for={%{}}
            id="reopen-goals-form"
            phx-submit="reopen_goals"
            class="flex flex-wrap gap-2"
          >
            <input
              type="text"
              name="reason"
              required
              placeholder="Alasan membuka goals"
              class="input input-bordered min-h-11"
              aria-label="Alasan membuka goals"
            />
            <button type="submit" class="btn btn-outline min-h-11">Buka Kembali Goals</button>
          </.form>
        </div>
      </section>

      <section class="space-y-3 rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Penilaian</h2>
        <p class="text-sm text-base-content/70">
          Penilaian diri: {cond do
            @participant.self_skipped_without_account -> "dilewati (tanpa akun)"
            @participant.self_submitted_at -> "terkirim"
            true -> "belum terkirim (isi belum terlihat HR/penilai)"
          end} · Penilaian atasan: {if @participant.supervisor_submitted_at,
            do: "terkirim",
            else: "belum terkirim"}
        </p>

        <.scores_table
          :if={@access.view_self_scores or @access.view_supervisor_scores}
          detail={@detail}
          show_self={@access.view_self_scores}
          show_supervisor={@access.view_supervisor_scores}
        />
        <p :if={not is_nil(@participant.self_comment) and @access.view_self_scores} class="text-sm">
          <strong>Komentar diri:</strong> {@participant.self_comment}
        </p>
        <p
          :if={not is_nil(@participant.supervisor_comment) and @access.view_supervisor_scores}
          class="text-sm"
        >
          <strong>Komentar atasan:</strong> {@participant.supervisor_comment}
        </p>

        <div
          :if={
            @access.hr_manage and @participant.stage == "penilaian_atasan" and
              (@participant.without_supervisor or @cycle.status in ["kalibrasi", "diterbitkan"])
          }
          class="space-y-2"
        >
          <h3 class="font-medium">Isi Penilaian Atasan (HR berpenanda)</h3>
          <.scores_form
            detail={@detail}
            scores={@detail.supervisor_scores}
            comment={@participant.supervisor_comment}
            id="hr-supervisor-scores-form"
            submit_label="Kirim Penilaian Atasan"
            note="Diisi HR karena tanpa atasan/penilai berhalangan; tercatat berpenanda di hasil."
          />
        </div>
      </section>

      <section
        :if={@participant.stage in ["tinjauan_hr", "kalibrasi", "diterbitkan"]}
        class="space-y-4 rounded-box bg-base-200/60 p-4"
      >
        <h2 class="font-semibold">Tinjauan, Kalibrasi & Penerbitan</h2>
        <dl class="grid grid-cols-2 gap-3 text-sm sm:grid-cols-4">
          <div>
            <dt class="text-base-content/60">Nilai aspek</dt>
            <dd class="text-xl font-bold">{Appraisal.format_score(@participant.aspect_score)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Nilai goals</dt>
            <dd class="text-xl font-bold">{Appraisal.format_score(@participant.goals_score)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Nilai terhitung</dt>
            <dd class="text-xl font-bold">{Appraisal.format_score(@participant.computed_score)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Nilai resmi</dt>
            <dd class="text-xl font-bold text-primary">
              {Appraisal.format_score(@participant.official_score)}
            </dd>
          </div>
        </dl>
        <.category_badge category={@participant.category} />
        <span :if={@participant.calibrated} class="badge badge-warning">Dikalibrasi</span>

        <div :if={@detail.calibrations != []} class="space-y-2 text-sm">
          <h3 class="font-medium">Riwayat kalibrasi</h3>
          <p :for={calibration <- @detail.calibrations} class="rounded-box bg-base-100 p-3">
            {Appraisal.format_score(calibration.previous_score)} → {Appraisal.format_score(
              calibration.new_score
            )} · {Calibration.reason_category_label(calibration.reason_category)} — {calibration.note}
          </p>
        </div>

        <div
          :if={@access.hr_manage and @participant.stage in ["tinjauan_hr", "kalibrasi"]}
          class="space-y-4"
        >
          <.form
            for={%{}}
            id="calibrate-form"
            phx-submit="calibrate"
            class="grid gap-2 sm:grid-cols-2"
          >
            <label class="form-control">
              <span class="label-text text-sm font-medium">Nilai akhir resmi (1,00-5,00)</span>
              <input
                type="text"
                name="official_score"
                required
                placeholder="mis. 4,25"
                class="input input-bordered min-h-11"
              />
            </label>
            <label class="form-control">
              <span class="label-text text-sm font-medium">Kategori alasan kalibrasi</span>
              <select name="reason_category" required class="select select-bordered min-h-11">
                <option value="">Pilih kategori</option>
                <option :for={category <- Calibration.reason_categories()} value={category}>
                  {Calibration.reason_category_label(category)}
                </option>
              </select>
            </label>
            <label class="form-control sm:col-span-2">
              <span class="label-text text-sm font-medium">Catatan alasan (terlihat karyawan sesudah terbit)</span>
              <textarea name="note" required rows="2" class="textarea textarea-bordered"></textarea>
            </label>
            <button type="submit" class="btn btn-warning min-h-11">Kalibrasi Nilai Resmi</button>
          </.form>

          <.form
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

          <div class="flex flex-wrap gap-2">
            <button
              :if={@participant.stage == "tinjauan_hr"}
              type="button"
              phx-click="complete_review"
              id="complete-review"
              class="btn btn-outline min-h-11"
            >
              Setujui Tanpa Kalibrasi
            </button>
            <button
              :if={@participant.stage == "kalibrasi"}
              type="button"
              phx-click="publish"
              id="publish-participant"
              data-confirm="Terbitkan hasil peserta ini ke karyawan?"
              class="btn btn-primary min-h-11"
            >
              Terbitkan Hasil
            </button>
          </div>

          <.form
            for={%{}}
            id="return-supervisor-form"
            phx-submit="return_to_supervisor"
            class="flex flex-wrap gap-2"
          >
            <input
              type="text"
              name="reason"
              required
              placeholder="Alasan mengembalikan ke penilai"
              class="input input-bordered min-h-11"
              aria-label="Alasan mengembalikan ke penilai"
            />
            <button type="submit" class="btn btn-outline min-h-11">Kembalikan ke Penilai</button>
          </.form>
        </div>

        <.form
          :if={
            @access.hr_manage and @participant.stage == "diterbitkan" and @cycle.status != "ditutup"
          }
          for={%{}}
          id="reopen-form"
          phx-submit="reopen"
          class="flex flex-wrap gap-2"
        >
          <input
            type="text"
            name="reason"
            required
            placeholder="Alasan membuka kembali hasil"
            class="input input-bordered min-h-11"
            aria-label="Alasan membuka kembali hasil"
          />
          <button type="submit" class="btn btn-outline btn-warning min-h-11">Buka Kembali Hasil</button>
        </.form>
      </section>

      <section :if={@participant.stage == "diterbitkan"} class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Hasil Terbit (tampilan karyawan)</h2>
        <.published_result detail={@detail} />
      </section>

      <section :if={@access.hr_manage} class="space-y-4 rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Tindakan HR Lain</h2>

        <.form
          :if={
            @participant.stage in ["goals", "penilaian_diri", "penilaian_atasan"] and
              @cycle.status in ["berjalan", "kalibrasi"]
          }
          for={%{}}
          id="replace-rater-form"
          phx-submit="replace_rater"
          class="grid gap-2 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text text-sm font-medium">Penilai pengganti</span>
            <select name="rater_employee_id" class="select select-bordered min-h-11">
              <option value="">HR mengambil alih (tanpa atasan)</option>
              <option
                :for={{label, id} <- @rater_options}
                value={id}
                selected={@participant.rater_employee_id == id}
              >
                {label}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text text-sm font-medium">Kategori alasan</span>
            <select name="reason_category" required class="select select-bordered min-h-11">
              <option value="">Pilih kategori</option>
              <option :for={category <- Appraisal.rater_replace_categories()} value={category}>
                {Appraisal.rater_replace_category_label(category)}
              </option>
            </select>
          </label>
          <label class="form-control sm:col-span-2">
            <span class="label-text text-sm font-medium">Catatan alasan</span>
            <input type="text" name="reason" required class="input input-bordered min-h-11" />
          </label>
          <button type="submit" class="btn btn-outline min-h-11">Ganti Penilai</button>
        </.form>

        <div class="flex flex-wrap gap-2">
          <button
            :if={@participant.self_skipped_without_account and @cycle.status == "berjalan"}
            type="button"
            phx-click="reactivate_self"
            id="reactivate-self"
            class="btn btn-outline min-h-11"
          >
            Aktifkan Penilaian Diri
          </button>
        </div>

        <.form
          :if={
            @cycle.status in ["kalibrasi", "diterbitkan"] and
              @participant.stage in ["goals", "penilaian_diri", "penilaian_atasan"]
          }
          for={%{}}
          id="late-filling-form"
          phx-submit="open_late_filling"
          class="flex flex-wrap gap-2"
        >
          <input
            type="text"
            name="reason"
            placeholder="Catatan pengisian susulan (opsional)"
            class="input input-bordered min-h-11"
            aria-label="Catatan pengisian susulan"
          />
          <button type="submit" class="btn btn-outline min-h-11">Buka Pengisian Susulan</button>
        </.form>

        <.form
          :if={
            @participant.stage not in ["diterbitkan", "tidak_dinilai"] and @cycle.status != "ditutup"
          }
          for={%{}}
          id="not-rated-form"
          phx-submit="mark_not_rated"
          class="flex flex-wrap gap-2"
        >
          <input
            type="text"
            name="reason"
            required
            placeholder="Alasan tidak dinilai (hanya HR)"
            class="input input-bordered min-h-11"
            aria-label="Alasan tidak dinilai"
          />
          <button type="submit" class="btn btn-outline btn-error min-h-11">Tandai Tidak Dinilai</button>
        </.form>
      </section>

      <section class="space-y-2">
        <h2 class="font-semibold">Riwayat Tahap</h2>
        <.history_list history={@detail.history} show_reasons={@access.hr_view} />
      </section>
    </Layouts.app>
    """
  end
end
