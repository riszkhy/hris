defmodule HrisWeb.Hr.AppraisalLive.Templates do
  @moduledoc """
  Template penilaian appraisal HR (FR-13 Sprint 15, OI-30):
  `/hr/appraisal/template`. CRUD hanya appraisal.manage; template
  terpakai siklus tidak bisa dihapus, hanya dinonaktifkan.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents

  alias Hris.Appraisal

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Template Appraisal")
     |> assign(:can_manage, Appraisal.can_manage?(user))
     |> assign(:editing, nil)
     |> assign(:aspect_rows, default_rows(socket))
     |> assign_form()
     |> load_templates()}
  end

  defp load_templates(socket) do
    assign(socket, :templates, Appraisal.list_templates(socket.assigns.current_scope.user))
  end

  # Baris awal form meniru template bawaan yang ter-seed bootstrap.
  defp default_rows(socket) do
    templates = Appraisal.list_templates(socket.assigns.current_scope.user)

    case Enum.find(templates, &(&1.name == Appraisal.default_template_name())) do
      nil ->
        [%{"name" => "", "description" => "", "weight" => ""}]

      template ->
        Enum.map(template.aspects, fn aspect ->
          %{
            "name" => aspect.name,
            "description" => aspect.description || "",
            "weight" => to_string(aspect.weight)
          }
        end)
    end
  end

  defp assign_form(socket, params \\ %{}) do
    defaults = %{"name" => "", "description" => "", "active" => "true"}
    assign(socket, :form, to_form(Map.merge(defaults, params), as: :template))
  end

  @impl true
  def handle_event("validate", %{"template" => params} = all, socket) do
    rows = rows_from_params(all["aspects"]) || socket.assigns.aspect_rows
    {:noreply, socket |> assign_form(params) |> assign(:aspect_rows, rows)}
  end

  def handle_event("add_aspect_row", _params, socket) do
    rows = socket.assigns.aspect_rows ++ [%{"name" => "", "description" => "", "weight" => ""}]
    {:noreply, assign(socket, :aspect_rows, rows)}
  end

  def handle_event("remove_aspect_row", %{"index" => index}, socket) do
    rows = List.delete_at(socket.assigns.aspect_rows, String.to_integer(index))
    {:noreply, assign(socket, :aspect_rows, rows)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.get_template(user, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Template tidak ditemukan.")}

      template ->
        rows =
          Enum.map(template.aspects, fn aspect ->
            %{
              "name" => aspect.name,
              "description" => aspect.description || "",
              "weight" => to_string(aspect.weight)
            }
          end)

        {:noreply,
         socket
         |> assign(:editing, template)
         |> assign(:aspect_rows, rows)
         |> assign_form(%{
           "name" => template.name,
           "description" => template.description || "",
           "active" => to_string(template.active)
         })}
    end
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign(:aspect_rows, default_rows(socket))
     |> assign_form()}
  end

  def handle_event("save", %{"template" => params} = all, socket) do
    user = socket.assigns.current_scope.user
    attrs = Map.put(params, "aspects", rows_from_params(all["aspects"]) || [])

    result =
      case socket.assigns.editing do
        nil -> Appraisal.create_template(user, attrs)
        template -> Appraisal.update_template(user, template, attrs)
      end

    case result do
      {:ok, template} ->
        {:noreply,
         socket
         |> put_flash(:info, "Template #{template.name} tersimpan.")
         |> assign(:editing, nil)
         |> assign(:aspect_rows, default_rows(socket))
         |> assign_form()
         |> load_templates()}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message(reason))
         |> assign_form(params)
         |> assign(:aspect_rows, attrs["aspects"])}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with template when not is_nil(template) <- Appraisal.get_template(user, id),
         {:ok, _template} <- Appraisal.delete_template(user, template) do
      {:noreply, socket |> put_flash(:info, "Template dihapus.") |> load_templates()}
    else
      nil -> {:noreply, put_flash(socket, :error, "Template tidak ditemukan.")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp rows_from_params(nil), do: nil

  defp rows_from_params(aspects) when is_map(aspects) do
    aspects
    |> Enum.sort_by(fn {key, _} -> String.to_integer(key) end)
    |> Enum.map(fn {_key, row} ->
      %{
        "name" => row["name"] || "",
        "description" => row["description"] || "",
        "weight" => row["weight"] || ""
      }
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/appraisal">
      <.header>
        Template Penilaian
        <:subtitle>
          Satu template per siklus untuk semua peserta; skala 1-5 berlabel, jumlah bobot aspek 100%.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/appraisal"} class="btn btn-ghost min-h-11">Kembali</.link>
        </:actions>
      </.header>

      <section :if={@can_manage} id="template-form-section" class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">
          {if @editing, do: "Ubah Template", else: "Buat Template"}
        </h2>
        <.form
          for={@form}
          id="template-form"
          phx-change="validate"
          phx-submit="save"
          class="space-y-3"
        >
          <div class="grid gap-3 sm:grid-cols-2">
            <.input field={@form[:name]} label="Nama template" required />
            <.input
              field={@form[:active]}
              type="select"
              label="Status"
              options={[{"Aktif", "true"}, {"Nonaktif (arsip)", "false"}]}
            />
          </div>
          <.input field={@form[:description]} type="textarea" label="Deskripsi" />

          <div class="space-y-2">
            <h3 class="font-medium">Aspek penilaian</h3>
            <div
              :for={{row, index} <- Enum.with_index(@aspect_rows)}
              id={"aspect-row-#{index}"}
              class="grid gap-2 rounded-box bg-base-100 p-3 sm:grid-cols-[1fr_1fr_7rem_auto]"
            >
              <label class="form-control">
                <span class="label-text text-sm font-medium">Aspek {index + 1}</span>
                <input
                  type="text"
                  name={"aspects[#{index}][name]"}
                  value={row["name"]}
                  class="input input-bordered min-h-11 w-full"
                />
              </label>
              <label class="form-control">
                <span class="label-text text-sm font-medium">Deskripsi penilai</span>
                <input
                  type="text"
                  name={"aspects[#{index}][description]"}
                  value={row["description"]}
                  class="input input-bordered min-h-11 w-full"
                />
              </label>
              <label class="form-control">
                <span class="label-text text-sm font-medium">Bobot %</span>
                <input
                  type="number"
                  name={"aspects[#{index}][weight]"}
                  value={row["weight"]}
                  min="0"
                  max="100"
                  class="input input-bordered min-h-11 w-full"
                />
              </label>
              <button
                type="button"
                phx-click="remove_aspect_row"
                phx-value-index={index}
                class="btn btn-ghost min-h-11 self-end"
              >
                Hapus
              </button>
            </div>
            <p class="text-sm text-base-content/70">
              Total bobot saat ini: {Enum.sum(
                Enum.map(@aspect_rows, fn row ->
                  case Integer.parse(row["weight"] || "") do
                    {weight, ""} -> weight
                    _ -> 0
                  end
                end)
              )}% (wajib 100%).
            </p>
            <button type="button" phx-click="add_aspect_row" class="btn btn-outline min-h-11">
              Tambah aspek
            </button>
          </div>

          <div class="flex flex-wrap gap-2">
            <button type="submit" class="btn btn-primary min-h-11">Simpan Template</button>
            <button
              :if={@editing}
              type="button"
              phx-click="cancel_edit"
              class="btn btn-ghost min-h-11"
            >
              Batal ubah
            </button>
          </div>
        </.form>
      </section>

      <section id="template-list" class="space-y-3">
        <article
          :for={template <- @templates}
          id={"template-#{template.id}"}
          class="space-y-2 rounded-box bg-base-200/60 p-4"
        >
          <div class="flex flex-wrap items-center gap-2">
            <h3 class="font-semibold">{template.name}</h3>
            <span :if={template.active} class="badge badge-success badge-sm">Aktif</span>
            <span :if={not template.active} class="badge badge-ghost badge-sm">Nonaktif</span>
            <span class="ms-auto flex gap-2">
              <button
                :if={@can_manage}
                type="button"
                phx-click="edit"
                phx-value-id={template.id}
                id={"edit-template-#{template.id}"}
                class="btn btn-outline btn-sm min-h-11"
              >
                Ubah
              </button>
              <button
                :if={@can_manage}
                type="button"
                phx-click="delete"
                phx-value-id={template.id}
                id={"delete-template-#{template.id}"}
                data-confirm="Hapus template ini?"
                class="btn btn-outline btn-error btn-sm min-h-11"
              >
                Hapus
              </button>
            </span>
          </div>
          <p :if={template.description} class="text-sm text-base-content/70">
            {template.description}
          </p>
          <ul class="text-sm">
            <li :for={aspect <- template.aspects} class="flex flex-wrap gap-2 py-0.5">
              <span class="font-medium">{aspect.name}</span>
              <span class="badge badge-outline badge-sm">{aspect.weight}%</span>
              <span :if={aspect.description} class="text-base-content/70">{aspect.description}</span>
            </li>
          </ul>
        </article>
      </section>
    </Layouts.app>
    """
  end
end
