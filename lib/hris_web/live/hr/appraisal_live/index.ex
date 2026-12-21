defmodule HrisWeb.Hr.AppraisalLive.Index do
  @moduledoc """
  Daftar siklus appraisal HR (FR-13 Sprint 15): `/hr/appraisal`,
  live_session appraisal.view/manage. Buat siklus draf dari
  template hanya appraisal.manage; progres hitungan tanpa nilai.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents

  alias Hris.Appraisal

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Appraisal")
     |> assign(:can_manage, Appraisal.can_manage?(user))
     |> assign(:templates, Appraisal.list_templates(user))
     |> assign_form()
     |> load_cycles()}
  end

  defp load_cycles(socket) do
    cycles = Appraisal.list_cycles(socket.assigns.current_scope.user)

    assign(socket,
      cycles: cycles,
      progress: Map.new(cycles, &{&1.id, Appraisal.progress(&1)})
    )
  end

  defp assign_form(socket, params \\ %{}) do
    year = Hris.Attendance.jakarta_today().year

    defaults = %{
      "name" => "Appraisal #{year}",
      "year" => to_string(year),
      "template_id" => "",
      "goals_weight" => "40",
      "aspects_weight" => "60",
      "period_start" => "",
      "period_end" => "",
      "goals_deadline" => "",
      "self_deadline" => "",
      "supervisor_deadline" => "",
      "calibration_deadline" => ""
    }

    assign(socket, :form, to_form(Map.merge(defaults, params), as: :cycle))
  end

  @impl true
  def handle_event("validate", %{"cycle" => params}, socket) do
    {:noreply, assign_form(socket, params)}
  end

  def handle_event("create", %{"cycle" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.create_cycle(user, params) do
      {:ok, cycle} ->
        {:noreply,
         socket
         |> put_flash(:info, "Siklus draf #{cycle.name} dibuat; aspek template tersalin.")
         |> assign_form()
         |> load_cycles()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> assign_form(params)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/appraisal">
      <.header>
        Appraisal
        <:subtitle>
          Siklus penilaian kinerja tahunan semua karyawan (Tetap/Kontrak/Harian, termasuk probation).
        </:subtitle>
        <:actions>
          <.link
            navigate={~p"/hr/appraisal/template"}
            id="appraisal-templates-link"
            class="btn btn-outline min-h-11"
          >
            Template Penilaian
          </.link>
        </:actions>
      </.header>

      <section :if={@can_manage} id="create-cycle" class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Buat Siklus Draf</h2>
        <.form for={@form} id="cycle-form" phx-change="validate" phx-submit="create" class="space-y-3">
          <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
            <.input field={@form[:name]} label="Nama siklus" required />
            <.input field={@form[:year]} type="number" label="Tahun" required />
            <.input
              field={@form[:template_id]}
              type="select"
              label="Template"
              prompt="Pilih template"
              options={
                for template <- Enum.filter(@templates, & &1.active),
                    do: {template.name, template.id}
              }
              required
            />
            <.input
              field={@form[:goals_weight]}
              type="number"
              label="Bobot goals %"
              min="0"
              max="100"
            />
            <.input
              field={@form[:aspects_weight]}
              type="number"
              label="Bobot aspek %"
              min="0"
              max="100"
            />
            <.input field={@form[:period_start]} type="date" label="Periode mulai" />
            <.input field={@form[:period_end]} type="date" label="Periode selesai" />
            <.input field={@form[:goals_deadline]} type="date" label="Batas goals" />
            <.input field={@form[:self_deadline]} type="date" label="Batas penilaian diri" />
            <.input field={@form[:supervisor_deadline]} type="date" label="Batas penilaian atasan" />
            <.input field={@form[:calibration_deadline]} type="date" label="Batas kalibrasi" />
          </div>
          <p class="text-sm text-base-content/70">
            Aspek template disalin ke siklus dan terkunci sesudah siklus dibuka.
            Bobot goals + aspek wajib 100 (bawaan 40/60).
          </p>
          <button type="submit" class="btn btn-primary min-h-11">Buat Siklus Draf</button>
        </.form>
      </section>

      <section id="cycle-list" class="space-y-3">
        <h2 class="text-lg font-semibold">Siklus</h2>
        <p :if={@cycles == []} id="cycle-list-empty" class="text-sm text-base-content/70">
          Belum ada siklus appraisal. Buat siklus draf dari template bawaan manufaktur.
        </p>
        <article
          :for={cycle <- @cycles}
          id={"cycle-#{cycle.id}"}
          class="space-y-3 rounded-box bg-base-200/60 p-4"
        >
          <div class="flex flex-wrap items-center gap-2">
            <.link
              navigate={~p"/hr/appraisal/#{cycle.id}"}
              class="text-lg font-semibold hover:underline"
            >
              {cycle.name}
            </.link>
            <.cycle_status_badge status={cycle.status} />
            <span class="text-sm text-base-content/70">
              {cycle.year} · template {(cycle.template && cycle.template.name) || "-"} ·
              goals {cycle.goals_weight}% / aspek {cycle.aspects_weight}%
            </span>
          </div>
          <.progress_summary
            :if={cycle.status != "draf"}
            progress={@progress[cycle.id]}
            id={"cycle-progress-#{cycle.id}"}
          />
          <p :if={cycle.status == "draf"} class="text-sm text-base-content/70">
            Draf: peserta di-snapshot saat siklus dibuka.
          </p>
        </article>
      </section>
    </Layouts.app>
    """
  end
end
