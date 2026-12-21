defmodule HrisWeb.AppraisalComponents do
  @moduledoc """
  Komponen bersama layar appraisal (FR-13 Sprint 15): badge tahap/
  kategori, pilihan nilai 1-5 berlabel besar (mobile-utama),
  daftar goals, hasil terbit, riwayat tahap, progres siklus, dan
  pemetaan pesan error konteks ke Bahasa Indonesia. Data yang
  dirender selalu sudah terfilter `Hris.Appraisal.access/2`.
  """
  use Phoenix.Component

  alias Hris.Appraisal
  alias Hris.Appraisal.{Calibration, Cycle, Participant, StageHistory}
  alias Hris.Employees.Employee

  ## Pesan error

  def error_message(:unauthorized),
    do: "Anda tidak memiliki izin untuk tindakan appraisal ini."

  def error_message(:template_not_found), do: "Template appraisal tidak ditemukan."
  def error_message(:template_inactive), do: "Template nonaktif tidak bisa dipakai siklus baru."

  def error_message(:template_in_use),
    do: "Template sudah dipakai siklus; nonaktifkan saja, tidak bisa dihapus."

  def error_message(:aspects_required), do: "Minimal satu aspek penilaian wajib diisi."
  def error_message(:aspect_weight_invalid), do: "Bobot aspek harus 0-100."

  def error_message(:aspects_weight_must_100),
    do: "Jumlah bobot aspek harus tepat 100%."

  def error_message(:cycle_locked),
    do: "Siklus sudah terkunci untuk perubahan ini (status berjalan/terbit/tutup)."

  def error_message(:invalid_cycle_transition),
    do: "Perpindahan status siklus tidak valid dari status saat ini."

  def error_message(:active_cycle_exists),
    do: "Sudah ada siklus berjalan/kalibrasi di tahun yang sama; tutup dulu siklus itu."

  def error_message(:employee_not_found), do: "Karyawan tidak ditemukan atau sudah nonaktif."
  def error_message(:already_participant), do: "Karyawan sudah menjadi peserta siklus ini."
  def error_message(:rater_is_self), do: "Penilai tidak boleh menilai diri sendiri."
  def error_message(:rater_without_account), do: "Penilai pengganti wajib punya akun aktif."
  def error_message(:rater_unchanged), do: "Penilai tidak berubah."

  def error_message(:supervisor_already_submitted),
    do: "Penilaian atasan sudah terkirim; penilai tidak bisa diganti lagi."

  def error_message(:reason_category_required), do: "Kategori alasan wajib dipilih."
  def error_message(:reason_required), do: "Alasan wajib diisi."
  def error_message(:self_not_skipped), do: "Tahap diri peserta ini tidak sedang dilewati."
  def error_message(:employee_without_account), do: "Karyawan belum terhubung akun aktif."
  def error_message(:self_deadline_passed), do: "Batas penilaian diri sudah lewat."
  def error_message(:goals_locked), do: "Goals sudah terkunci atau tahapnya sudah lewat."

  def error_message(:goals_draft_by_other),
    do: "Goals masih draf pihak lain dan belum diajukan; tunggu diajukan atau hubungi HR."

  def error_message(:goals_required), do: "Minimal satu goal wajib diisi."
  def error_message(:goals_too_few), do: "Goals wajib 3-5 per peserta."
  def error_message(:goals_too_many), do: "Goals maksimal 5 per peserta."
  def error_message(:goal_weight_invalid), do: "Bobot goal harus 0-100."
  def error_message(:goal_target_required), do: "Target terukur tiap goal wajib diisi."
  def error_message(:goals_weight_must_100), do: "Jumlah bobot goals harus tepat 100%."
  def error_message(:goals_not_submitted), do: "Goals belum diajukan untuk diputuskan."
  def error_message(:goals_not_approved), do: "Goals belum disetujui."
  def error_message(:invalid_decision), do: "Keputusan goals tidak valid."
  def error_message(:invalid_stage), do: "Tahap peserta tidak memungkinkan tindakan ini."

  def error_message(:filling_locked),
    do: "Pengisian terkunci karena siklus masuk kalibrasi; HR bisa membuka pengisian susulan."

  def error_message(:scores_incomplete),
    do: "Semua aspek dan goals wajib dinilai 1-5 sebelum dikirim."

  def error_message(:official_score_invalid), do: "Nilai akhir resmi harus 1,00-5,00."
  def error_message(:recommendation_category_invalid), do: "Kategori rekomendasi tidak valid."

  def error_message(:not_ready_to_publish),
    do: "Peserta belum selesai kalibrasi; hasil belum bisa diterbitkan."

  def error_message({:participants_pending, count}),
    do:
      "Siklus belum bisa ditutup: #{count} peserta belum terbit/tidak dinilai. Selesaikan atau tandai tidak dinilai beralasan dulu."

  def error_message(%Ecto.Changeset{} = changeset),
    do: "Data belum valid: #{changeset_messages(changeset)}"

  def error_message(_reason), do: "Tindakan appraisal gagal. Coba lagi atau hubungi HR."

  def changeset_messages(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  ## Badge

  attr :status, :string, required: true

  def cycle_status_badge(assigns) do
    ~H"""
    <span class={[
      "badge badge-sm",
      @status == "berjalan" && "badge-success",
      @status == "kalibrasi" && "badge-warning",
      @status == "diterbitkan" && "badge-info",
      @status in ["draf", "ditutup"] && "badge-ghost"
    ]}>
      {Cycle.status_label(@status)}
    </span>
    """
  end

  attr :stage, :string, required: true

  def stage_badge(assigns) do
    ~H"""
    <span class={[
      "badge badge-sm h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium",
      @stage == "diterbitkan" && "badge-success",
      @stage == "tidak_dinilai" && "badge-error badge-outline",
      @stage in ["tinjauan_hr", "kalibrasi"] && "badge-warning",
      @stage in ["goals", "penilaian_diri", "penilaian_atasan"] && "badge-info badge-outline"
    ]}>
      {Participant.stage_label(@stage)}
    </span>
    """
  end

  attr :category, :string, default: nil

  def category_badge(assigns) do
    ~H"""
    <span
      :if={@category}
      class={[
        "badge badge-sm h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium",
        @category in ["Teladan", "Di atas harapan"] && "badge-success",
        @category == "Sesuai harapan" && "badge-info",
        @category in ["Di bawah harapan", "Perlu perbaikan besar"] && "badge-error"
      ]}
    >
      {@category}
    </span>
    """
  end

  ## Progres siklus (hitungan, tanpa nilai)

  attr :progress, :map, required: true
  attr :id, :string, default: "appraisal-progress"

  def progress_summary(assigns) do
    ~H"""
    <div id={@id} class="grid grid-cols-2 gap-3 text-sm sm:grid-cols-3 lg:grid-cols-6">
      <.progress_stat label="Peserta" value={@progress.total} />
      <.progress_stat
        label="Goals disetujui"
        value={@progress.goals_approved}
        percent={@progress.percent.(:goals_approved)}
      />
      <.progress_stat
        label="Diri terkirim/dilewati"
        value={@progress.self_done}
        percent={@progress.percent.(:self_done)}
      />
      <.progress_stat
        label="Atasan terkirim"
        value={@progress.supervisor_done}
        percent={@progress.percent.(:supervisor_done)}
      />
      <.progress_stat
        label="Terbit"
        value={@progress.published}
        percent={@progress.percent.(:published)}
      />
      <.progress_stat label="Tidak dinilai" value={@progress.not_rated} />
      <p :if={@progress.overdue > 0} class="col-span-full text-sm font-medium text-error">
        {@progress.overdue} peserta lewat batas tahap saat ini.
      </p>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :percent, :integer, default: nil

  defp progress_stat(assigns) do
    ~H"""
    <div class="rounded-box bg-base-200/60 p-3">
      <p class="text-2xl font-bold text-primary">
        {@value}<span :if={@percent} class="text-sm font-medium text-base-content/60"> ({@percent}%)</span>
      </p>
      <p class="text-xs text-base-content/70">{@label}</p>
    </div>
    """
  end

  ## Goals

  attr :goals, :list, required: true
  attr :id, :string, default: "appraisal-goals"

  def goals_list(assigns) do
    ~H"""
    <div id={@id}>
      <p :if={@goals == []} class="text-sm text-base-content/70">Belum ada goals.</p>
      <ol class="space-y-2">
        <li
          :for={{goal, index} <- Enum.with_index(@goals, 1)}
          id={"goal-#{goal.id}"}
          class="rounded-box bg-base-200/60 p-3 text-sm"
        >
          <p class="font-medium">
            {index}. {goal.title}
            <span class="badge badge-outline badge-sm ms-1">bobot {goal.weight}%</span>
          </p>
          <p :if={goal.target} class="mt-1 text-base-content/80">Target: {goal.target}</p>
        </li>
      </ol>
    </div>
    """
  end

  ## Pilihan nilai 1-5

  attr :aspects, :list, required: true
  attr :goals, :list, default: []
  attr :scores, :map, default: %{}, doc: "peta {:aspek, id}/{:goal, id} -> Score"
  attr :id_prefix, :string, required: true

  def score_inputs(assigns) do
    ~H"""
    <div class="space-y-4">
      <fieldset
        :for={aspect <- @aspects}
        id={"#{@id_prefix}-aspect-#{aspect.id}"}
        class="rounded-box bg-base-200/60 p-3"
      >
        <legend class="px-1 font-medium">
          {aspect.name}
          <span class="badge badge-outline badge-sm">bobot {aspect.weight}%</span>
        </legend>
        <p :if={aspect.description} class="px-1 pb-2 text-sm text-base-content/70">
          {aspect.description}
        </p>
        <.score_radios
          name={"scores[aspects][#{aspect.id}]"}
          current={score_value(@scores, {:aspek, aspect.id})}
          id_prefix={"#{@id_prefix}-aspect-#{aspect.id}"}
        />
      </fieldset>

      <fieldset
        :for={goal <- @goals}
        id={"#{@id_prefix}-goal-#{goal.id}"}
        class="rounded-box bg-base-200/60 p-3"
      >
        <legend class="px-1 font-medium">
          Goal: {goal.title}
          <span class="badge badge-outline badge-sm">bobot {goal.weight}%</span>
        </legend>
        <p :if={goal.target} class="px-1 pb-2 text-sm text-base-content/70">
          Target: {goal.target}
        </p>
        <.score_radios
          name={"scores[goals][#{goal.id}]"}
          current={score_value(@scores, {:goal, goal.id})}
          id_prefix={"#{@id_prefix}-goal-#{goal.id}"}
        />
      </fieldset>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :current, :integer, default: nil
  attr :id_prefix, :string, required: true

  defp score_radios(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-2">
      <label
        :for={value <- 1..5}
        class="flex min-h-11 cursor-pointer items-center gap-2 rounded-lg bg-base-100 px-3 py-2 ring-1 ring-base-300 has-checked:bg-primary has-checked:text-primary-content"
      >
        <input
          type="radio"
          name={@name}
          value={value}
          checked={@current == value}
          id={"#{@id_prefix}-value-#{value}"}
          class="radio radio-sm"
        />
        <span class="text-sm font-medium">{value} · {Appraisal.scale_label(value)}</span>
      </label>
    </div>
    """
  end

  defp score_value(scores, key) do
    case scores[key] do
      nil -> nil
      score -> score.value
    end
  end

  ## Tabel nilai berdampingan

  attr :detail, :map, required: true
  attr :show_self, :boolean, default: true
  attr :show_supervisor, :boolean, default: true
  attr :id, :string, default: "appraisal-scores-table"

  def scores_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table class="table table-sm" id={@id}>
        <thead>
          <tr>
            <th>Aspek / Goal</th>
            <th>Bobot</th>
            <th :if={@show_self}>Nilai diri</th>
            <th :if={@show_supervisor}>Nilai atasan</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={aspect <- @detail.aspects} id={"#{@id}-aspect-#{aspect.id}"}>
            <td>
              {aspect.name}
              <span :if={aspect.description} class="block text-xs text-base-content/60">
                {aspect.description}
              </span>
            </td>
            <td>{aspect.weight}%</td>
            <td :if={@show_self}>{score_text(@detail.self_scores, {:aspek, aspect.id})}</td>
            <td :if={@show_supervisor}>
              {score_text(@detail.supervisor_scores, {:aspek, aspect.id})}
            </td>
          </tr>
          <tr :for={goal <- @detail.goals} id={"#{@id}-goal-#{goal.id}"}>
            <td>
              Goal: {goal.title}
              <span :if={goal.target} class="block text-xs text-base-content/60">
                Target: {goal.target}
              </span>
            </td>
            <td>{goal.weight}%</td>
            <td :if={@show_self}>{score_text(@detail.self_scores, {:goal, goal.id})}</td>
            <td :if={@show_supervisor}>
              {score_text(@detail.supervisor_scores, {:goal, goal.id})}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp score_text(scores, key) do
    case scores[key] do
      nil -> "—"
      score -> "#{score.value} · #{Appraisal.scale_label(score.value)}"
    end
  end

  ## Hasil terbit

  attr :detail, :map, required: true

  def published_result(assigns) do
    participant = assigns.detail.participant
    assigns = assign(assigns, :participant, participant)

    ~H"""
    <section id="appraisal-published-result" class="space-y-4">
      <div class="flex flex-wrap items-center gap-3 rounded-box bg-base-200/60 p-4">
        <div>
          <p class="text-sm text-base-content/70">Nilai akhir resmi</p>
          <p id="official-score" class="text-4xl font-bold text-primary">
            {Appraisal.format_score(@participant.official_score)}
          </p>
        </div>
        <.category_badge category={@participant.category} />
        <span :if={@participant.calibrated} class="badge badge-warning">Dikalibrasi HR</span>
        <span :if={@participant.without_goals} class="badge badge-outline">
          Tanpa goals — nilai dari aspek saja
        </span>
        <span :if={@participant.self_skipped_without_account} class="badge badge-outline">
          Penilaian diri tidak diisi — tanpa akun
        </span>
        <dl class="ms-auto grid grid-cols-3 gap-3 text-center text-sm">
          <div>
            <dt class="text-base-content/60">Aspek</dt>
            <dd class="font-semibold">{Appraisal.format_score(@participant.aspect_score)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Goals</dt>
            <dd class="font-semibold">{Appraisal.format_score(@participant.goals_score)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Terhitung</dt>
            <dd class="font-semibold">{Appraisal.format_score(@participant.computed_score)}</dd>
          </div>
        </dl>
      </div>

      <div :if={@detail.calibrations != []} id="calibration-reasons" class="space-y-2">
        <h3 class="font-semibold">Alasan kalibrasi</h3>
        <div
          :for={calibration <- @detail.calibrations}
          class="rounded-box bg-warning/10 p-3 text-sm ring-1 ring-warning/40"
        >
          <p class="font-medium">
            {Appraisal.format_score(calibration.previous_score)} → {Appraisal.format_score(
              calibration.new_score
            )} · {Calibration.reason_category_label(calibration.reason_category)}
          </p>
          <p class="mt-1">{calibration.note}</p>
        </div>
      </div>

      <.scores_table detail={@detail} id="published-scores-table" />

      <div :if={@participant.supervisor_comment} class="text-sm">
        <h3 class="font-semibold">Komentar atasan</h3>
        <p class="mt-1 whitespace-pre-line">{@participant.supervisor_comment}</p>
      </div>
      <div :if={@participant.self_comment} class="text-sm">
        <h3 class="font-semibold">Komentar diri</h3>
        <p class="mt-1 whitespace-pre-line">{@participant.self_comment}</p>
      </div>

      <div
        :if={@participant.recommendation_category}
        id="appraisal-recommendation"
        class="rounded-box bg-base-200/60 p-3 text-sm"
      >
        <h3 class="font-semibold">Rekomendasi tindak lanjut</h3>
        <p class="mt-1">
          {Appraisal.recommendation_label(@participant.recommendation_category)}
          <span :if={@participant.recommendation_text}>— {@participant.recommendation_text}</span>
        </p>
      </div>

      <div :if={@participant.response_text} id="appraisal-response" class="text-sm">
        <h3 class="font-semibold">Tanggapan karyawan</h3>
        <p class="mt-1 whitespace-pre-line">{@participant.response_text}</p>
      </div>
    </section>
    """
  end

  ## Riwayat tahap

  attr :history, :list, required: true
  attr :show_reasons, :boolean, default: false

  def history_list(assigns) do
    ~H"""
    <ol id="appraisal-history" class="space-y-2 text-sm">
      <li :if={@history == []} class="text-base-content/70">Belum ada riwayat.</li>
      <li
        :for={entry <- @history}
        id={"history-#{entry.id}"}
        class="flex flex-wrap items-baseline gap-x-2 rounded-box bg-base-200/60 p-3"
      >
        <span class="font-medium">{StageHistory.action_label(entry.action)}</span>
        <span class="text-base-content/60">
          {Calendar.strftime(
            Hris.Attendance.to_jakarta(entry.inserted_at),
            "%d/%m/%Y %H:%M"
          )} WIB
        </span>
        <span :if={@show_reasons and entry.actor} class="text-base-content/60">
          oleh {entry.actor.email}
        </span>
        <p :if={@show_reasons and entry.reason} class="w-full text-base-content/80">
          {entry.reason}
        </p>
      </li>
    </ol>
    """
  end

  ## Form goals (dipakai Appraisal Saya / Bawahan / HR)

  attr :rows, :list, required: true, doc: "daftar peta id/title/target/weight"
  attr :id, :string, default: "goals-form"
  attr :can_submit, :boolean, default: true

  def goals_form(assigns) do
    ~H"""
    <.form for={%{}} id={@id} phx-submit="goals_form" class="space-y-3">
      <div
        :for={{row, index} <- Enum.with_index(@rows)}
        id={"#{@id}-row-#{index}"}
        class="space-y-2 rounded-box bg-base-200/60 p-3"
      >
        <input type="hidden" name={"goals[#{index}][id]"} value={row["id"]} />
        <div class="grid gap-2 sm:grid-cols-[1fr_7rem_auto]">
          <label class="form-control">
            <span class="label-text text-sm font-medium">Goal {index + 1}</span>
            <input
              type="text"
              name={"goals[#{index}][title]"}
              value={row["title"]}
              placeholder="Judul goal"
              class="input input-bordered min-h-11 w-full"
            />
          </label>
          <label class="form-control">
            <span class="label-text text-sm font-medium">Bobot %</span>
            <input
              type="number"
              name={"goals[#{index}][weight]"}
              value={row["weight"]}
              min="0"
              max="100"
              class="input input-bordered min-h-11 w-full"
            />
          </label>
          <button
            type="button"
            phx-click="remove_goal_row"
            phx-value-index={index}
            class="btn btn-ghost min-h-11 self-end"
            aria-label={"Hapus goal #{index + 1}"}
          >
            Hapus
          </button>
        </div>
        <label class="form-control">
          <span class="label-text text-sm font-medium">Target terukur</span>
          <input
            type="text"
            name={"goals[#{index}][target]"}
            value={row["target"]}
            placeholder="mis. cacat produksi < 2% per bulan"
            class="input input-bordered min-h-11 w-full"
          />
        </label>
      </div>
      <p class="text-sm text-base-content/70">
        Wajib 3-5 goals, target terukur terisi, jumlah bobot tepat 100% saat diajukan.
        Draf hanya terlihat penulisnya.
      </p>
      <div class="flex flex-wrap gap-2">
        <button type="button" phx-click="add_goal_row" class="btn btn-outline min-h-11">
          Tambah goal
        </button>
        <button type="submit" name="_action" value="draft" class="btn btn-outline min-h-11">
          Simpan draf goals
        </button>
        <button
          :if={@can_submit}
          type="submit"
          name="_action"
          value="submit"
          id={"#{@id}-submit"}
          class="btn btn-primary min-h-11"
        >
          Ajukan goals
        </button>
      </div>
    </.form>
    """
  end

  ## Form penilaian (diri/atasan)

  attr :detail, :map, required: true
  attr :scores, :map, required: true
  attr :comment, :string, default: nil
  attr :id, :string, required: true
  attr :submit_label, :string, required: true
  attr :note, :string, default: nil

  def scores_form(assigns) do
    ~H"""
    <.form for={%{}} id={@id} phx-submit="scores_form" class="space-y-4">
      <p :if={@note} class="rounded-box bg-info/10 p-3 text-sm ring-1 ring-info/40">{@note}</p>
      <.score_inputs
        aspects={@detail.aspects}
        goals={if @detail.participant.goals_status == "disetujui", do: @detail.goals, else: []}
        scores={@scores}
        id_prefix={@id}
      />
      <label class="form-control">
        <span class="label-text font-medium">Komentar</span>
        <textarea
          name="scores[comment]"
          rows="3"
          class="textarea textarea-bordered w-full"
          placeholder="Komentar keseluruhan (opsional)"
        >{@comment}</textarea>
      </label>
      <div class="flex flex-wrap gap-2">
        <button
          type="submit"
          name="_action"
          value="draft"
          id={"#{@id}-draft"}
          class="btn btn-outline min-h-11"
        >
          Simpan draf
        </button>
        <button
          type="submit"
          name="_action"
          value="submit"
          id={"#{@id}-submit"}
          class="btn btn-primary min-h-11"
        >
          {@submit_label}
        </button>
      </div>
    </.form>
    """
  end

  @doc "Label status karyawan snapshot."
  def status_label(status), do: Employee.status_label(status)
end
