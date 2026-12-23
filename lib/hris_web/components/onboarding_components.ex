defmodule HrisWeb.OnboardingComponents do
  @moduledoc """
  Komponen onboarding bersama (FR-15 Sprint 17): badge status,
  progres, kartu tugas mobile dengan aksi centang/lewati/buka
  kembali/tunjuk akun. Aksi dirender hanya bila konteks
  mengizinkan; server tetap memeriksa ulang di `Hris.Onboarding`.
  Catatan/alasan hanya tampil ke pemegang `onboarding.manage`.
  """
  use Phoenix.Component

  alias Hris.Onboarding
  alias Hris.Onboarding.{EmployeeOnboarding, Task}

  attr :status, :string, required: true

  def onboarding_status_badge(assigns) do
    ~H"""
    <span class={[
      "badge badge-sm shrink-0 whitespace-nowrap",
      @status == "berjalan" && "badge-info",
      @status == "selesai" && "badge-success",
      @status == "dibatalkan" && "badge-error badge-outline"
    ]}>
      {EmployeeOnboarding.status_label(@status)}
    </span>
    """
  end

  attr :entry, :map, required: true

  def progress_bar(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-x-3 gap-y-2">
      <progress
        class="progress progress-primary h-3 min-w-28 flex-1"
        value={@entry.progress_percent}
        max="100"
        aria-label={"Progres onboarding #{@entry.progress_percent} persen"}
      ></progress>
      <span class="text-sm font-medium whitespace-nowrap tabular-nums">
        {@entry.done}/{@entry.total} · {@entry.progress_percent}%
      </span>
      <span :if={@entry.overdue_count > 0} class="badge badge-error badge-sm whitespace-nowrap">
        {@entry.overdue_count} lewat tenggat
      </span>
    </div>
    """
  end

  attr :onboarding, EmployeeOnboarding, required: true
  attr :task_entry, :map, required: true
  attr :actor, :map, required: true
  attr :can_manage, :boolean, default: false
  attr :user_options, :list, default: []

  def task_card(assigns) do
    task = assigns.task_entry.task
    onboarding = assigns.onboarding

    assigns =
      assigns
      |> assign(:task, task)
      |> assign(
        :can_complete,
        onboarding.status == "berjalan" and assigns.task_entry.status == "belum" and
          task.kind == "manual" and
          Onboarding.can_complete_task?(assigns.actor, onboarding, task)
      )
      |> assign(
        :can_skip,
        assigns.can_manage and onboarding.status == "berjalan" and
          assigns.task_entry.status == "belum"
      )
      |> assign(
        :can_reopen,
        onboarding.status != "dibatalkan" and assigns.task_entry.status != "belum" and
          not (task.kind != "manual" and task.status != "dilewati") and
          (assigns.can_manage or task.completed_by_id == assigns.actor.id)
      )

    ~H"""
    <article
      id={"onboarding-task-#{@task.id}"}
      class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
    >
      <div class="flex flex-wrap items-start justify-between gap-x-3 gap-y-2">
        <h3 class="min-w-0 font-semibold leading-snug break-words">{@task.title}</h3>
        <span class={[
          "badge badge-sm shrink-0 whitespace-nowrap",
          @task_entry.status == "selesai" && "badge-success",
          @task_entry.status == "dilewati" && "badge-warning",
          @task_entry.status == "belum" && "badge-ghost"
        ]}>
          {Task.status_label(@task_entry.status)}
        </span>
      </div>

      <p :if={@task.description} class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
        {@task.description}
      </p>

      <div class="flex flex-wrap gap-1 pt-2 text-xs">
        <span class="badge badge-outline badge-sm h-auto min-h-6 max-w-full py-0.5 text-left whitespace-normal">
          Penanggung jawab: {Task.assignee_label_text(@task)}
        </span>
        <span
          :if={@task.assignee_user}
          class="badge badge-outline badge-sm h-auto min-h-6 max-w-full py-0.5 text-left break-all whitespace-normal"
        >
          Ditunjuk: {@task.assignee_user.email}
        </span>
        <span class="badge badge-outline badge-sm h-auto min-h-6 max-w-full py-0.5 text-left whitespace-normal">
          Tenggat {Onboarding.format_date(@task.due_on)}
        </span>
        <span :if={@task_entry.overdue} class="badge badge-error badge-sm whitespace-nowrap">Lewat tenggat</span>
        <span :if={@task_entry.auto} class="badge badge-info badge-outline badge-sm whitespace-nowrap">
          Otomatis dari data
        </span>
        <span
          :if={Onboarding.marker_label(@task_entry.marker)}
          class="badge badge-warning badge-sm h-auto min-h-6 max-w-full py-0.5 text-left whitespace-normal"
        >
          {Onboarding.marker_label(@task_entry.marker)}
        </span>
      </div>

      <p
        :if={@task_entry.detail}
        class="pt-2 text-sm leading-relaxed text-base-content/70 break-words"
      >
        {@task_entry.detail}
      </p>

      <p
        :if={@task.completed_at && @task.kind == "manual"}
        class="pt-1 text-xs text-base-content/60"
      >
        Dicentang {Hris.Attendance.format_jakarta_datetime(@task.completed_at)} WIB
        <span :if={@task.completed_by}>oleh {@task.completed_by.email}</span>
      </p>
      <p :if={@can_manage && @task.completion_note} class="pt-1 text-xs text-base-content/60">
        Catatan: {@task.completion_note}
      </p>
      <p :if={@can_manage && @task.skipped_reason} class="pt-1 text-xs text-base-content/60">
        Alasan dilewati: {@task.skipped_reason}
      </p>

      <form
        :if={@can_complete}
        id={"onboarding-task-complete-#{@task.id}"}
        phx-submit="complete_task"
        class="flex flex-col gap-2 pt-3 sm:flex-row sm:flex-wrap sm:items-end"
      >
        <input type="hidden" name="task_id" value={@task.id} />
        <label class="form-control min-w-0 flex-1">
          <span class="label-text pb-1 text-xs">Catatan (opsional)</span>
          <input
            type="text"
            name="note"
            class="input input-bordered min-h-11 w-full"
            placeholder="Catatan penyelesaian"
          />
        </label>
        <button type="submit" class="btn btn-success min-h-11 w-full shrink-0 sm:w-auto">Tandai selesai</button>
      </form>

      <form
        :if={@can_skip}
        id={"onboarding-task-skip-#{@task.id}"}
        phx-submit="skip_task"
        class="flex flex-col gap-2 pt-3 sm:flex-row sm:flex-wrap sm:items-end"
      >
        <input type="hidden" name="task_id" value={@task.id} />
        <label class="form-control min-w-0 flex-1">
          <span class="label-text pb-1 text-xs">Alasan melewati (wajib, khusus HR)</span>
          <input
            type="text"
            name="reason"
            required
            class="input input-bordered min-h-11 w-full"
            placeholder="Alasan tugas dilewati"
          />
        </label>
        <button type="submit" class="btn btn-warning btn-outline min-h-11 w-full shrink-0 sm:w-auto">Lewati</button>
      </form>

      <form
        :if={@can_reopen}
        id={"onboarding-task-reopen-#{@task.id}"}
        phx-submit="reopen_task"
        class="flex flex-col gap-2 pt-3 sm:flex-row sm:flex-wrap sm:items-end"
      >
        <input type="hidden" name="task_id" value={@task.id} />
        <label class="form-control min-w-0 flex-1">
          <span class="label-text pb-1 text-xs">Alasan membuka kembali (wajib)</span>
          <input
            type="text"
            name="reason"
            required
            class="input input-bordered min-h-11 w-full"
            placeholder="Alasan dibuka kembali"
          />
        </label>
        <button type="submit" class="btn btn-outline min-h-11 w-full shrink-0 sm:w-auto">Buka kembali</button>
      </form>

      <form
        :if={@can_manage && @onboarding.status == "berjalan"}
        id={"onboarding-task-assign-#{@task.id}"}
        phx-submit="assign_task"
        class="flex flex-col gap-2 pt-3 sm:flex-row sm:flex-wrap sm:items-end"
      >
        <input type="hidden" name="task_id" value={@task.id} />
        <label class="form-control min-w-0 flex-1">
          <span class="label-text pb-1 text-xs">Penunjuk akun (mis. buddy, opsional)</span>
          <select name="user_id" class="select select-bordered min-h-11 w-full">
            <option value="">— tanpa penunjuk —</option>
            <option
              :for={{email, id} <- @user_options}
              value={id}
              selected={@task.assignee_user_id == id}
            >
              {email}
            </option>
          </select>
        </label>
        <button type="submit" class="btn btn-ghost min-h-11 w-full shrink-0 sm:w-auto">Tunjuk</button>
      </form>
    </article>
    """
  end

  @doc "Pesan error konteks onboarding jadi kalimat UI."
  def error_message(:unauthorized), do: "Anda tidak memiliki izin untuk aksi ini."
  def error_message(:not_found), do: "Data onboarding tidak ditemukan."
  def error_message(:employee_not_found), do: "Karyawan tidak ditemukan."
  def error_message(:user_not_found), do: "Akun penunjuk tidak ditemukan atau tidak aktif."
  def error_message(:not_running), do: "Onboarding tidak sedang berjalan."

  def error_message(:auto_task),
    do: "Tugas otomatis tidak bisa dicentang manual; statusnya dihitung dari data."

  def error_message(:task_not_open), do: "Tugas ini sudah tuntas atau belum bisa dibuka kembali."
  def error_message(:reason_required), do: "Alasan wajib diisi."
  def error_message(:start_on_required), do: "Tanggal mulai wajib diisi."

  def error_message(:template_missing),
    do: "Template onboarding bawaan belum ada. Hubungi System Admin."

  def error_message(:template_empty),
    do: "Template onboarding kosong untuk status karyawan ini; isi tugas template dulu."

  def error_message({:already_running, onboarding}),
    do: "Karyawan ini sudah punya onboarding berjalan (##{onboarding.id})."

  def error_message(%Ecto.Changeset{} = changeset) do
    messages =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)

    "Data belum valid: #{messages}"
  end

  def error_message(_other), do: "Terjadi kesalahan. Coba lagi."
end
