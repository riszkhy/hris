defmodule HrisWeb.Hr.RecruitmentLive.Index do
  @moduledoc """
  Daftar lowongan HR (FR-12 Sprint 14): `/hr/rekrutmen`,
  live_session recruitment.view/manage. Buat/edit/buka/tutup/
  selesai/salin tautan publik hanya recruitment.manage.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Authorization
  alias Hris.Employees
  alias Hris.Recruitment
  alias Hris.Recruitment.JobOpening

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Rekrutmen")
     |> assign(:can_manage, Recruitment.can_manage?(user))
     |> assign(:can_export, can_export?(user))
     |> assign(:departments, Employees.list_departments())
     |> assign(:positions, Employees.list_positions())
     |> assign(:filters, %{"status" => "", "department_id" => "", "search" => ""})
     |> assign(:editing, nil)
     |> assign_form()
     |> load_openings()}
  end

  defp can_export?(user) do
    Authorization.can?(user, "reports.export") and
      Authorization.can?(user, "recruitment.view")
  end

  defp load_openings(socket) do
    filters = socket.assigns.filters

    assign(
      socket,
      :openings,
      Recruitment.list_openings(
        status: filters["status"],
        department_id: parse_int(filters["department_id"]),
        search: filters["search"]
      )
    )
  end

  defp assign_form(socket, params \\ %{}) do
    defaults = %{
      "title" => "",
      "department_id" => "",
      "position_id" => "",
      "headcount" => "1",
      "employment_status" => "tetap",
      "description" => "",
      "qualifications" => "",
      "opens_on" => "",
      "closes_on" => ""
    }

    assign(socket, :form, to_form(Map.merge(defaults, params), as: :opening))
  end

  @impl true
  def handle_event("filter", %{"filters" => filters}, socket) do
    {:noreply, socket |> assign(:filters, filters) |> load_openings()}
  end

  def handle_event("validate", %{"opening" => params}, socket) do
    {:noreply, assign_form(socket, params)}
  end

  def handle_event("save", %{"opening" => params}, socket) do
    user = socket.assigns.current_scope.user

    result =
      case socket.assigns.editing do
        nil -> Recruitment.create_opening(user, params)
        opening -> Recruitment.update_opening(user, opening, params)
      end

    case result do
      {:ok, opening} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Lowongan #{opening.title} tersimpan (#{Recruitment.opening_status_label(opening.status)})."
         )
         |> assign(:editing, nil)
         |> assign_form()
         |> load_openings()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Lowongan belum valid: #{changeset_messages(changeset)}")
         |> assign_form(params)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Recruitment.get_opening(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Lowongan tidak ditemukan.")}

      opening ->
        {:noreply,
         socket
         |> assign(:editing, opening)
         |> assign_form(%{
           "title" => opening.title,
           "department_id" => opening.department_id && to_string(opening.department_id),
           "position_id" => opening.position_id && to_string(opening.position_id),
           "headcount" => to_string(opening.headcount),
           "employment_status" => opening.employment_status,
           "description" => opening.description || "",
           "qualifications" => opening.qualifications || "",
           "opens_on" => opening.opens_on && Date.to_iso8601(opening.opens_on),
           "closes_on" => opening.closes_on && Date.to_iso8601(opening.closes_on)
         })}
    end
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, socket |> assign(:editing, nil) |> assign_form()}
  end

  def handle_event("transition", %{"id" => id, "to" => to_status}, socket) do
    user = socket.assigns.current_scope.user

    with %JobOpening{} = opening <- Recruitment.get_opening(id),
         {:ok, updated} <- Recruitment.transition_opening(user, opening, to_status) do
      {:noreply,
       socket
       |> put_flash(
         :info,
         "Lowongan #{updated.title} sekarang #{Recruitment.opening_status_label(updated.status)}."
       )
       |> load_openings()}
    else
      nil -> {:noreply, put_flash(socket, :error, "Lowongan tidak ditemukan.")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with %JobOpening{} = opening <- Recruitment.get_opening(id),
         {:ok, _deleted} <- Recruitment.delete_opening(user, opening) do
      {:noreply,
       socket
       |> put_flash(:info, "Lowongan draf dihapus.")
       |> assign(:editing, nil)
       |> assign_form()
       |> load_openings()}
    else
      nil -> {:noreply, put_flash(socket, :error, "Lowongan tidak ditemukan.")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/rekrutmen">
      <.header>
        Rekrutmen
        <:subtitle>
          Lowongan, pipeline pelamar, interview, tes, offer, dan konversi jadi karyawan.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-rekrutmen"
            report="rekrutmen"
            params={%{"department_id" => @filters["department_id"]}}
            pdf_note="PDF ringkas; tanpa kontak pelamar, nominal offer, dan catatan interview."
          />
        </:actions>
      </.header>

      <section :if={@can_manage} class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">
          {if @editing, do: "Edit Lowongan", else: "Buat Lowongan"}
        </h2>
        <.form
          for={@form}
          id="opening-form"
          phx-change="validate"
          phx-submit="save"
          class="mt-3 grid gap-3 sm:grid-cols-2"
        >
          <.input field={@form[:title]} type="text" label="Judul lowongan" required />
          <.input
            field={@form[:employment_status]}
            type="select"
            label="Status dicari"
            options={[{"Tetap", "tetap"}, {"Kontrak", "kontrak"}, {"Harian", "harian"}]}
          />
          <.input
            field={@form[:department_id]}
            type="select"
            label="Departemen"
            prompt="— tanpa departemen —"
            options={Enum.map(@departments, &{&1.name, &1.id})}
          />
          <.input
            field={@form[:position_id]}
            type="select"
            label="Jabatan"
            prompt="— tanpa jabatan —"
            options={Enum.map(@positions, &{&1.name, &1.id})}
          />
          <.input field={@form[:headcount]} type="number" label="Jumlah kebutuhan" min="1" required />
          <div class="grid grid-cols-2 gap-3">
            <.input field={@form[:opens_on]} type="date" label="Tanggal buka" />
            <.input field={@form[:closes_on]} type="date" label="Tanggal tutup" />
          </div>
          <.input
            field={@form[:description]}
            type="textarea"
            label="Deskripsi pekerjaan (tampil publik)"
            rows="4"
          />
          <.input
            field={@form[:qualifications]}
            type="textarea"
            label="Kualifikasi (tampil publik)"
            rows="4"
          />
          <div class="flex flex-wrap gap-2 sm:col-span-2">
            <button type="submit" id="opening-save" class="btn btn-primary min-h-11">
              {if @editing, do: "Simpan Perubahan", else: "Buat Lowongan (Draf)"}
            </button>
            <button
              :if={@editing}
              type="button"
              phx-click="cancel_edit"
              class="btn btn-ghost min-h-11"
            >
              Batal edit
            </button>
          </div>
        </.form>
      </section>

      <.form
        :let={_f}
        for={%{}}
        as={:filters}
        id="opening-filter-form"
        phx-change="filter"
        class="grid gap-3 sm:grid-cols-3"
      >
        <div>
          <label for="filter-search" class="label"><span>Cari judul</span></label>
          <input
            id="filter-search"
            type="text"
            name="filters[search]"
            value={@filters["search"]}
            phx-debounce="300"
            class="input w-full"
          />
        </div>
        <div>
          <label for="filter-status" class="label"><span>Status lowongan</span></label>
          <select id="filter-status" name="filters[status]" class="select w-full">
            <option value="" selected={@filters["status"] == ""}>Semua status</option>
            <option
              :for={status <- JobOpening.statuses()}
              value={status}
              selected={@filters["status"] == status}
            >
              {Recruitment.opening_status_label(status)}
            </option>
          </select>
        </div>
        <div>
          <label for="filter-department" class="label"><span>Departemen</span></label>
          <select id="filter-department" name="filters[department_id]" class="select w-full">
            <option value="" selected={@filters["department_id"] == ""}>Semua departemen</option>
            <option
              :for={department <- @departments}
              value={department.id}
              selected={@filters["department_id"] == to_string(department.id)}
            >
              {department.name}
            </option>
          </select>
        </div>
      </.form>

      <p :if={@openings == []} id="openings-empty" class="rounded-box bg-base-200/60 p-6 text-center">
        Belum ada lowongan. {if @can_manage, do: "Buat lowongan pertama di formulir di atas."}
      </p>

      <div class="space-y-3">
        <article
          :for={entry <- @openings}
          id={"opening-#{entry.opening.id}"}
          class="rounded-box bg-base-200/60 p-4"
        >
          <div class="flex flex-wrap items-start gap-2">
            <div class="min-w-0 flex-1">
              <.link
                navigate={~p"/hr/rekrutmen/#{entry.opening.id}"}
                class="text-lg font-semibold hover:underline"
              >
                {entry.opening.title}
              </.link>
              <p class="text-sm text-base-content/70">
                {[
                  entry.opening.department && entry.opening.department.name,
                  entry.opening.position && entry.opening.position.name,
                  Hris.Employees.Employee.status_label(entry.opening.employment_status)
                ]
                |> Enum.reject(&is_nil/1)
                |> Enum.join(" · ")}
              </p>
              <p class="text-sm text-base-content/70">
                Kebutuhan {entry.converted_count}/{entry.opening.headcount} terpenuhi · {entry.total} pelamar
                <span
                  :if={entry.converted_count >= entry.opening.headcount}
                  class="badge badge-success h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >
                  Kebutuhan terpenuhi
                </span>
              </p>
            </div>
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Recruitment.opening_status_label(entry.opening.status)}
            </span>
            <span
              :if={Recruitment.past_close_date?(entry.opening, Hris.Attendance.jakarta_today())}
              class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
            >
              Lewat tanggal tutup
            </span>
          </div>

          <p class="flex flex-wrap gap-1.5 pt-3 text-xs">
            <span
              :for={stage <- Recruitment.stages()}
              class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 font-medium"
            >
              {Recruitment.stage_label(stage)}: {Map.get(entry.stage_counts, stage, 0)}
            </span>
          </p>

          <div class="flex flex-wrap gap-2 pt-3">
            <.link
              navigate={~p"/hr/rekrutmen/#{entry.opening.id}"}
              class="btn btn-primary btn-soft min-h-11"
            >
              Pipeline
            </.link>
            <a
              :if={entry.opening.status == "dibuka"}
              href={~p"/lowongan/#{entry.opening.id}"}
              target="_blank"
              rel="noopener"
              class="btn btn-ghost min-h-11"
            >
              Tautan publik
            </a>
            <button
              :if={@can_manage and entry.opening.status != "selesai"}
              type="button"
              phx-click="edit"
              phx-value-id={entry.opening.id}
              class="btn btn-ghost min-h-11"
            >
              Edit
            </button>
            <button
              :if={@can_manage and entry.opening.status in ["draf", "ditutup"]}
              type="button"
              id={"opening-open-#{entry.opening.id}"}
              phx-click="transition"
              phx-value-id={entry.opening.id}
              phx-value-to="dibuka"
              class="btn btn-success btn-soft min-h-11"
            >
              Buka
            </button>
            <button
              :if={@can_manage and entry.opening.status == "dibuka"}
              type="button"
              id={"opening-close-#{entry.opening.id}"}
              phx-click="transition"
              phx-value-id={entry.opening.id}
              phx-value-to="ditutup"
              class="btn btn-warning btn-soft min-h-11"
            >
              Tutup
            </button>
            <button
              :if={@can_manage and entry.opening.status != "selesai"}
              type="button"
              phx-click="transition"
              phx-value-id={entry.opening.id}
              phx-value-to="selesai"
              data-confirm="Selesaikan lowongan ini? Pipeline menjadi baca-saja dan tidak bisa dibuka kembali."
              class="btn btn-ghost min-h-11"
            >
              Selesai
            </button>
            <button
              :if={@can_manage and entry.opening.status == "draf" and entry.total == 0}
              type="button"
              phx-click="delete"
              phx-value-id={entry.opening.id}
              data-confirm="Hapus lowongan draf ini?"
              class="btn btn-error btn-ghost min-h-11"
            >
              Hapus
            </button>
          </div>
        </article>
      </div>
    </Layouts.app>
    """
  end

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_int(_value), do: nil

  defp changeset_messages(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp error_message(:unauthorized), do: "Anda tidak memiliki izin mengelola rekrutmen."
  defp error_message(:opening_not_draft), do: "Hanya lowongan draf yang bisa dihapus."

  defp error_message(:opening_has_applications),
    do: "Lowongan sudah punya lamaran, hanya bisa ditutup/diselesaikan."

  defp error_message(:opening_finished), do: "Lowongan sudah selesai dan tidak bisa diubah."

  defp error_message(:invalid_opening_transition),
    do: "Perubahan status lowongan itu tidak diizinkan."

  defp error_message(_other), do: "Terjadi kesalahan. Coba lagi."
end
