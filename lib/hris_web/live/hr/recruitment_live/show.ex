defmodule HrisWeb.Hr.RecruitmentLive.Show do
  @moduledoc """
  Pipeline pelamar satu lowongan (FR-12 Sprint 14): kanban per
  tahap di desktop, daftar terfilter di mobile, lamaran manual HR.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Authorization
  alias Hris.Recruitment

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Recruitment.get_opening(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Lowongan tidak ditemukan.")
         |> redirect(to: ~p"/hr/rekrutmen")}

      opening ->
        user = socket.assigns.current_scope.user

        {:ok,
         socket
         |> assign(:page_title, "Pipeline #{opening.title}")
         |> assign(:opening, opening)
         |> assign(:can_manage, Recruitment.can_manage?(user))
         |> assign(:can_export, can_export?(user))
         |> assign(:filters, %{"stage" => "", "source" => "", "search" => ""})
         |> assign_manual_form()
         |> allow_upload(:manual_cv,
           accept: ~w(.jpg .jpeg .png .webp .pdf),
           max_entries: 1,
           max_file_size: Hris.Documents.max_bytes()
         )
         |> load_applications()}
    end
  end

  defp can_export?(user) do
    Authorization.can?(user, "reports.export") and
      Authorization.can?(user, "recruitment.view")
  end

  defp load_applications(socket) do
    filters = socket.assigns.filters

    applications =
      Recruitment.list_applications(socket.assigns.opening.id,
        stage: filters["stage"],
        source: filters["source"],
        search: filters["search"]
      )

    socket
    |> assign(:applications, applications)
    |> assign(:by_stage, Enum.group_by(applications, & &1.stage))
  end

  defp assign_manual_form(socket, params \\ %{}) do
    defaults = %{
      "name" => "",
      "email" => "",
      "phone" => "",
      "source" => "walk_in",
      "cover_note" => "",
      "consent" => ""
    }

    assign(socket, :manual_form, to_form(Map.merge(defaults, params), as: :manual))
  end

  @impl true
  def handle_event("filter", %{"filters" => filters}, socket) do
    {:noreply, socket |> assign(:filters, filters) |> load_applications()}
  end

  def handle_event("validate_manual", %{"manual" => params}, socket) do
    {:noreply, assign_manual_form(socket, params)}
  end

  def handle_event("apply_manual", %{"manual" => params}, socket) do
    user = socket.assigns.current_scope.user

    with {:ok, file, socket} <- consume_cv(socket) do
      case Recruitment.apply_manual(user, socket.assigns.opening, params, file) do
        {:ok, application} ->
          {:noreply,
           socket
           |> put_flash(
             :info,
             "Pelamar #{application.applicant.name} masuk pipeline tahap Lamar."
           )
           |> assign_manual_form()
           |> load_applications()}

        {:error, reason} ->
          {:noreply,
           socket
           |> put_flash(:error, error_message(reason))
           |> assign_manual_form(params)}
      end
    else
      {:error, message, socket} ->
        {:noreply, socket |> put_flash(:error, message) |> assign_manual_form(params)}
    end
  end

  defp consume_cv(socket) do
    upload = socket.assigns.uploads.manual_cv

    cond do
      upload.entries == [] ->
        {:ok, nil, socket}

      Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
        {:error, "CV tidak valid: PDF/JPG/PNG/WebP, maks 10 MB.", socket}

      true ->
        [file] =
          consume_uploaded_entries(socket, :manual_cv, fn %{path: path}, entry ->
            {:ok,
             %{
               binary: File.read!(path),
               content_type: entry.client_type,
               filename: entry.client_name
             }}
          end)

        {:ok, file, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path="/hr/rekrutmen"
    >
      <.header>
        {@opening.title}
        <:subtitle>
          {[
            @opening.department && @opening.department.name,
            @opening.position && @opening.position.name,
            Hris.Employees.Employee.status_label(@opening.employment_status),
            Recruitment.opening_status_label(@opening.status)
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" · ")}
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-rekrutmen-lowongan"
            report="rekrutmen"
            params={
              %{
                "job_opening_id" => @opening.id,
                "stage" => @filters["stage"],
                "source" => @filters["source"]
              }
            }
            pdf_note="PDF ringkas; tanpa kontak pelamar, nominal offer, dan catatan interview."
          />
          <.link navigate={~p"/hr/rekrutmen"} class="btn btn-ghost min-h-11">
            Semua lowongan
          </.link>
        </:actions>
      </.header>

      <.form
        :let={_f}
        for={%{}}
        as={:filters}
        id="pipeline-filter-form"
        phx-change="filter"
        class="grid gap-3 sm:grid-cols-3"
      >
        <div>
          <label for="pipeline-search" class="label"><span>Cari nama/email</span></label>
          <input
            id="pipeline-search"
            type="text"
            name="filters[search]"
            value={@filters["search"]}
            phx-debounce="300"
            class="input w-full"
          />
        </div>
        <div>
          <label for="pipeline-stage" class="label"><span>Tahap</span></label>
          <select id="pipeline-stage" name="filters[stage]" class="select w-full">
            <option value="" selected={@filters["stage"] == ""}>Semua tahap</option>
            <option
              :for={stage <- Recruitment.stages()}
              value={stage}
              selected={@filters["stage"] == stage}
            >
              {Recruitment.stage_label(stage)}
            </option>
          </select>
        </div>
        <div>
          <label for="pipeline-source" class="label"><span>Sumber</span></label>
          <select id="pipeline-source" name="filters[source]" class="select w-full">
            <option value="" selected={@filters["source"] == ""}>Semua sumber</option>
            <option
              :for={source <- Recruitment.sources()}
              value={source}
              selected={@filters["source"] == source}
            >
              {Recruitment.source_label(source)}
            </option>
          </select>
        </div>
      </.form>

      <%!-- Desktop: kanban per tahap --%>
      <div id="pipeline-kanban" class="hidden gap-3 overflow-x-auto pb-2 lg:grid lg:grid-cols-7">
        <section
          :for={stage <- Recruitment.stages()}
          id={"pipeline-column-#{stage}"}
          class="min-w-44 rounded-box bg-base-200/60 p-2"
        >
          <h2 class="px-1 pb-2 text-sm font-semibold">
            {Recruitment.stage_label(stage)}
            <span class="badge badge-ghost badge-sm">{length(Map.get(@by_stage, stage, []))}</span>
          </h2>
          <div class="space-y-2">
            <.application_card
              :for={application <- Map.get(@by_stage, stage, [])}
              application={application}
              id_prefix="kanban"
            />
          </div>
        </section>
      </div>

      <%!-- Mobile: daftar satu kolom terfilter --%>
      <div id="pipeline-list" class="space-y-2 lg:hidden">
        <p
          :if={@applications == []}
          id="pipeline-empty"
          class="rounded-box bg-base-200/60 p-6 text-center"
        >
          Belum ada pelamar yang cocok dengan filter.
        </p>
        <.application_card
          :for={application <- @applications}
          application={application}
          id_prefix="list"
        />
      </div>

      <p
        :if={@applications == []}
        id="pipeline-empty-desktop"
        class="hidden rounded-box bg-base-200/60 p-6 text-center lg:block"
      >
        Belum ada pelamar yang cocok dengan filter.
      </p>

      <section
        :if={@can_manage and @opening.status in ["draf", "dibuka"]}
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="font-semibold">Masukkan Pelamar Manual</h2>
        <p class="pt-1 text-sm text-base-content/70">
          Untuk pelamar walk-in/referensi/portal luar. CV opsional.
        </p>
        <.form
          for={@manual_form}
          id="manual-application-form"
          phx-change="validate_manual"
          phx-submit="apply_manual"
          class="mt-3 grid gap-3 sm:grid-cols-2"
        >
          <.input field={@manual_form[:name]} type="text" label="Nama lengkap" required />
          <.input field={@manual_form[:email]} type="email" label="Email" required />
          <.input field={@manual_form[:phone]} type="tel" label="Telepon / WhatsApp" required />
          <.input
            field={@manual_form[:source]}
            type="select"
            label="Sumber lamaran"
            options={
              Enum.map(
                Recruitment.sources() -- ["halaman_publik"],
                &{Recruitment.source_label(&1), &1}
              )
            }
          />
          <.input
            field={@manual_form[:cover_note]}
            type="textarea"
            label="Catatan / surat lamaran (opsional)"
            rows="3"
          />
          <div>
            <label class="label"><span>CV (opsional, PDF/JPG/PNG/WebP maks 10 MB)</span></label>
            <.live_file_input upload={@uploads.manual_cv} class="file-input min-h-11 w-full" />
            <p :for={entry <- @uploads.manual_cv.entries} class="pt-1 text-xs">
              {entry.client_name}
            </p>
          </div>
          <label class="flex min-h-11 cursor-pointer items-start gap-3 text-sm leading-6 sm:col-span-2">
            <input
              id="manual-consent"
              type="checkbox"
              name="manual[consent]"
              value="true"
              required
              class="checkbox mt-1"
            />
            <span>Pelamar menyetujui data dan CV-nya diproses untuk keperluan rekrutmen.</span>
          </label>
          <div class="sm:col-span-2">
            <button type="submit" id="manual-application-submit" class="btn btn-primary min-h-11">
              Masukkan ke Pipeline
            </button>
          </div>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  attr :application, :map, required: true
  attr :id_prefix, :string, default: "card"

  defp application_card(assigns) do
    ~H"""
    <.link
      id={"application-card-#{@id_prefix}-#{@application.id}"}
      navigate={~p"/hr/rekrutmen/lamaran/#{@application.id}"}
      class="card bg-base-100 shadow-none ring-1 ring-base-300/60 transition hover:ring-primary/40"
    >
      <div class="card-body gap-1 p-3">
        <p class="font-medium">{@application.applicant.name}</p>
        <p class="text-xs text-base-content/70">
          {Recruitment.stage_label(@application.stage)} · {Recruitment.source_label(
            @application.source
          )} · {Calendar.strftime(
            Hris.Attendance.to_jakarta(@application.inserted_at),
            "%d/%m/%Y"
          )}
        </p>
        <p :if={latest_score(@application)} class="text-xs">
          Skor tes terakhir: {latest_score(@application)}
        </p>
        <p :if={next_interview(@application)} class="text-xs">
          Interview: {Hris.Attendance.format_jakarta_datetime(
            next_interview(@application).scheduled_at
          )} WIB
        </p>
      </div>
    </.link>
    """
  end

  defp latest_score(application) do
    application.tests
    |> Enum.sort_by(& &1.id)
    |> List.last()
    |> case do
      nil -> nil
      test -> test.score
    end
  end

  defp next_interview(application) do
    now = Hris.Attendance.utc_now()

    application.interviews
    |> Enum.filter(&(&1.status == "terjadwal" and DateTime.compare(&1.scheduled_at, now) != :lt))
    |> Enum.sort_by(& &1.scheduled_at, DateTime)
    |> List.first()
  end

  defp error_message(:unauthorized), do: "Anda tidak memiliki izin mengelola rekrutmen."

  defp error_message(:opening_closed),
    do: "Lowongan sudah ditutup/selesai, lamaran manual berhenti."

  defp error_message(:consent_required), do: "Pernyataan persetujuan pelamar wajib dicentang."
  defp error_message(:duplicate_application), do: "Pelamar ini sudah melamar posisi ini."
  defp error_message(:invalid_source), do: "Sumber lamaran tidak valid."

  defp error_message(:storage_not_configured),
    do: "Storage belum terkonfigurasi S3, unggahan CV diblokir di produksi."

  defp error_message(:document_too_large), do: "CV melebihi batas 10 MB."

  defp error_message(reason) when reason in [:document_invalid_type, :document_content_mismatch],
    do: "CV harus berformat PDF, JPG, PNG, atau WebP yang valid."

  defp error_message(%Ecto.Changeset{} = changeset) do
    messages =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)

    "Data pelamar belum valid: #{messages}"
  end

  defp error_message(_other), do: "Lamaran manual gagal disimpan. Coba lagi."
end
