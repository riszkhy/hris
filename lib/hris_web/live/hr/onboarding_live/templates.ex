defmodule HrisWeb.Hr.OnboardingLive.Templates do
  @moduledoc """
  Template checklist onboarding (FR-15 Sprint 17):
  `/hr/onboarding/template`, khusus `onboarding.manage`. Tambah/
  ubah/hapus/nonaktifkan tugas; suntingan tidak mengubah
  onboarding yang sudah berjalan (snapshot saat dimulai).
  """
  use HrisWeb, :live_view

  import HrisWeb.OnboardingComponents

  alias Hris.Employees.Employee
  alias Hris.Onboarding
  alias Hris.Onboarding.TemplateTask

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    if Onboarding.can_manage?(user) do
      template = Onboarding.default_template() || hd(Onboarding.list_templates(user) ++ [nil])

      {:ok,
       socket
       |> assign(:page_title, "Template Onboarding")
       |> assign(:template, template)
       |> assign(:editing_id, parse_id(params["edit"]))
       |> load_data()}
    else
      {:ok,
       socket
       |> put_flash(:error, "Anda tidak memiliki izin mengelola template onboarding.")
       |> redirect(to: ~p"/hr/onboarding")}
    end
  end

  defp load_data(socket) do
    template =
      case socket.assigns.template do
        nil -> nil
        template -> Onboarding.get_template(template.id)
      end

    editing =
      template &&
        Enum.find(template.tasks, &(&1.id == socket.assigns.editing_id))

    socket
    |> assign(:template, template)
    |> assign(:editing, editing)
    |> assign(:template_form, to_form(template_params(template), as: :template))
    |> assign(:task_form, to_form(task_params(editing, template), as: :task))
  end

  defp template_params(nil), do: %{"name" => "", "description" => "", "active" => "true"}

  defp template_params(template) do
    %{
      "name" => template.name,
      "description" => template.description || "",
      "active" => to_string(template.active)
    }
  end

  defp task_params(nil, template) do
    %{
      "title" => "",
      "description" => "",
      "assignee_kind" => "hr",
      "assignee_label" => "",
      "due_offset_days" => "0",
      "kind" => "manual",
      "sort_order" => to_string(if(template, do: length(template.tasks) + 1, else: 1)),
      "active" => "true",
      "applies_to_statuses" => []
    }
  end

  defp task_params(task, _template) do
    %{
      "title" => task.title,
      "description" => task.description || "",
      "assignee_kind" => task.assignee_kind,
      "assignee_label" => task.assignee_label || "",
      "due_offset_days" => to_string(task.due_offset_days),
      "kind" => task.kind,
      "sort_order" => to_string(task.sort_order),
      "active" => to_string(task.active),
      "applies_to_statuses" => task.applies_to_statuses
    }
  end

  defp parse_id(value) do
    case Integer.parse(to_string(value)) do
      {id, ""} -> id
      _ -> nil
    end
  end

  @impl true
  def handle_event("save_template", %{"template" => params}, socket) do
    user = socket.assigns.current_scope.user

    case socket.assigns.template &&
           Onboarding.update_template(user, socket.assigns.template, params) do
      {:ok, _template} ->
        {:noreply, socket |> put_flash(:info, "Template diperbarui.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _ ->
        {:noreply, put_flash(socket, :error, "Template belum ada.")}
    end
  end

  def handle_event("save_task", %{"task" => params}, socket) do
    user = socket.assigns.current_scope.user
    template = socket.assigns.template

    result =
      cond do
        is_nil(template) ->
          {:error, :template_missing}

        socket.assigns.editing ->
          Onboarding.update_template_task(user, socket.assigns.editing, params)

        true ->
          Onboarding.create_template_task(user, template, params)
      end

    case result do
      {:ok, _task} ->
        {:noreply,
         socket
         |> assign(:editing_id, nil)
         |> put_flash(:info, "Tugas template disimpan.")
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("edit_task", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:editing_id, parse_id(id)) |> load_data()}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, socket |> assign(:editing_id, nil) |> load_data()}
  end

  def handle_event("toggle_task", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    task = Onboarding.get_template_task(id)

    case task && Onboarding.set_template_task_active(user, task, not task.active) do
      {:ok, _task} -> {:noreply, load_data(socket)}
      _ -> {:noreply, put_flash(socket, :error, "Tugas template tidak ditemukan.")}
    end
  end

  def handle_event("delete_task", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    task = Onboarding.get_template_task(id)

    case task && Onboarding.delete_template_task(user, task) do
      {:ok, _task} ->
        {:noreply,
         socket
         |> assign(:editing_id, nil)
         |> put_flash(:info, "Tugas template dihapus.")
         |> load_data()}

      _ ->
        {:noreply, put_flash(socket, :error, "Tugas template tidak ditemukan.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/onboarding">
      <.header>
        Template Checklist Onboarding
        <:subtitle>
          Tugas tersalin ke onboarding karyawan saat dimulai; suntingan di sini
          hanya berlaku untuk onboarding berikutnya.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/onboarding"} class="btn btn-ghost min-h-11">Kembali</.link>
        </:actions>
      </.header>

      <p
        :if={is_nil(@template)}
        id="onboarding-template-missing"
        class="rounded-box bg-warning/15 p-4 text-sm"
      >
        Template bawaan belum ter-seed. Template dibuat otomatis saat aplikasi
        boot (bootstrap); hubungi System Admin bila pesan ini menetap.
      </p>

      <section :if={@template} class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <.form
          for={@template_form}
          id="onboarding-template-form"
          phx-submit="save_template"
          class="grid gap-3 sm:grid-cols-2"
        >
          <.input field={@template_form[:name]} type="text" label="Nama template" required />
          <.input
            field={@template_form[:active]}
            type="select"
            label="Status template"
            options={[{"Aktif", "true"}, {"Nonaktif", "false"}]}
          />
          <div class="sm:col-span-2">
            <.input
              field={@template_form[:description]}
              type="textarea"
              label="Keterangan"
              rows="2"
            />
          </div>
          <div>
            <button type="submit" class="btn btn-primary min-h-11 w-full sm:w-auto">Simpan Template</button>
          </div>
        </.form>
      </section>

      <section :if={@template} class="space-y-3">
        <h2 class="text-lg font-semibold tracking-tight">
          Tugas Template ({length(@template.tasks)})
        </h2>
        <article
          :for={task <- @template.tasks}
          id={"onboarding-template-task-#{task.id}"}
          class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
        >
          <div class="flex flex-wrap items-start justify-between gap-x-3 gap-y-2">
            <div class="min-w-0 flex-1">
              <h3 class="font-semibold leading-snug break-words">
                {task.sort_order}. {task.title}
                <span :if={!task.active} class="badge badge-ghost badge-sm whitespace-nowrap">Nonaktif</span>
              </h3>
              <p class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
                {TemplateTask.assignee_kind_label(task.assignee_kind)}
                <span :if={task.assignee_label}>({task.assignee_label})</span>
                · tenggat {offset_label(task.due_offset_days)} · {TemplateTask.kind_label(task.kind)} · {statuses_label(
                  task.applies_to_statuses
                )}
              </p>
              <p
                :if={task.description}
                class="pt-1 text-sm leading-relaxed text-base-content/60 break-words"
              >
                {task.description}
              </p>
            </div>
            <div class="flex shrink-0 flex-wrap gap-1">
              <button
                type="button"
                phx-click="edit_task"
                phx-value-id={task.id}
                class="btn btn-ghost btn-sm min-h-11"
              >
                Ubah
              </button>
              <button
                type="button"
                phx-click="toggle_task"
                phx-value-id={task.id}
                class="btn btn-ghost btn-sm min-h-11"
              >
                {if task.active, do: "Nonaktifkan", else: "Aktifkan"}
              </button>
              <button
                type="button"
                phx-click="delete_task"
                phx-value-id={task.id}
                data-confirm="Hapus tugas template ini? Onboarding berjalan tidak berubah."
                class="btn btn-ghost btn-sm min-h-11 text-error"
              >
                Hapus
              </button>
            </div>
          </div>
        </article>
      </section>

      <section :if={@template} class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-3 text-lg font-semibold tracking-tight">
          {if @editing, do: "Ubah Tugas Template", else: "Tambah Tugas Template"}
        </h2>
        <.form
          for={@task_form}
          id="onboarding-template-task-form"
          phx-submit="save_task"
          class="grid gap-3 sm:grid-cols-2"
        >
          <.input field={@task_form[:title]} type="text" label="Judul tugas" required />
          <.input
            field={@task_form[:assignee_kind]}
            type="select"
            label="Penanggung jawab"
            options={
              for kind <- TemplateTask.assignee_kinds(),
                  do: {TemplateTask.assignee_kind_label(kind), kind}
            }
          />
          <.input
            field={@task_form[:assignee_label]}
            type="text"
            label="Label penanggung jawab"
            placeholder="Wajib bila label, mis. Gudang APD"
          />
          <.input
            field={@task_form[:kind]}
            type="select"
            label="Jenis tugas"
            options={for kind <- TemplateTask.kinds(), do: {TemplateTask.kind_label(kind), kind}}
          />
          <.input
            field={@task_form[:due_offset_days]}
            type="number"
            label="Tenggat relatif tanggal mulai (hari)"
            placeholder="-30 s.d. 180"
            min="-30"
            max="180"
            required
          />
          <.input
            field={@task_form[:sort_order]}
            type="number"
            label="Urutan tampil"
            required
          />
          <fieldset class="sm:col-span-2">
            <legend class="label-text pb-1 text-sm">
              Berlaku untuk status (kosong = semua status)
            </legend>
            <input type="hidden" name="task[applies_to_statuses][]" value="" />
            <div class="flex flex-wrap gap-4">
              <label
                :for={status <- Employee.statuses()}
                class="flex min-h-11 items-center gap-2 text-sm"
              >
                <input
                  type="checkbox"
                  name="task[applies_to_statuses][]"
                  value={status}
                  checked={status in (@task_form[:applies_to_statuses].value || [])}
                  class="checkbox"
                />
                {Employee.status_label(status)}
              </label>
            </div>
          </fieldset>
          <div class="sm:col-span-2">
            <.input
              field={@task_form[:description]}
              type="textarea"
              label="Penjelasan cara menyelesaikan (opsional)"
              rows="2"
            />
          </div>
          <div class="flex flex-col gap-2 sm:flex-row sm:flex-wrap">
            <button
              type="submit"
              id="onboarding-template-task-submit"
              class="btn btn-primary min-h-11 w-full sm:w-auto"
            >
              {if @editing, do: "Simpan Tugas", else: "Tambah Tugas"}
            </button>
            <button
              :if={@editing}
              type="button"
              phx-click="cancel_edit"
              class="btn btn-ghost min-h-11 w-full sm:w-auto"
            >
              Batal ubah
            </button>
          </div>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  defp offset_label(0), do: "hari pertama"
  defp offset_label(offset) when offset < 0, do: "#{-offset} hari sebelum mulai"
  defp offset_label(offset), do: "+#{offset} hari"

  defp statuses_label([]), do: "semua status"

  defp statuses_label(statuses),
    do: Enum.map_join(statuses, ", ", &Employee.status_label/1)
end
