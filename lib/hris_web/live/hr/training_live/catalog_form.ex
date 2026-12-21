defmodule HrisWeb.Hr.TrainingLive.CatalogForm do
  @moduledoc """
  Form katalog pelatihan HR (FR-14 Sprint 16 §3, §7.1): kategori
  tetap 6, penyelenggara internal/eksternal, bersertifikat + masa
  berlaku, penanda wajib + cakupan departemen/jabatan (kosong =
  semua karyawan aktif), aktif/nonaktif. Judul sama persis dengan
  katalog aktif lain diperingatkan, tidak diblokir. Mutasi hanya
  `training.manage` (ditegakkan konteks).
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.{Employees, Training}
  alias Hris.Training.Catalog

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    if Training.can_manage?(user) do
      case socket.assigns.live_action do
        :new ->
          {:ok,
           socket
           |> assign(:page_title, "Buat Katalog Pelatihan")
           |> assign(:catalog, %Catalog{})
           |> assign_common()
           |> assign_form(%{})}

        :edit ->
          case Training.get_catalog(params["id"]) do
            nil ->
              {:ok,
               socket
               |> put_flash(:error, "Katalog pelatihan tidak ditemukan.")
               |> redirect(to: ~p"/hr/pelatihan")}

            catalog ->
              {:ok,
               socket
               |> assign(:page_title, "Ubah Katalog Pelatihan")
               |> assign(:catalog, catalog)
               |> assign_common()
               |> assign_form(catalog_params(catalog))}
          end
      end
    else
      {:ok,
       socket
       |> put_flash(:error, error_message(:unauthorized))
       |> redirect(to: ~p"/hr/pelatihan")}
    end
  end

  defp assign_common(socket) do
    assign(socket,
      departments: Employees.list_departments(),
      positions: Employees.list_positions()
    )
  end

  defp catalog_params(catalog) do
    {department_ids, position_ids} = Training.scope_ids(catalog)

    %{
      "title" => catalog.title,
      "category" => catalog.category,
      "provider_kind" => catalog.provider_kind,
      "provider_name" => catalog.provider_name || "",
      "description" => catalog.description || "",
      "has_certificate" => to_string(catalog.has_certificate),
      "certificate_validity_months" =>
        catalog.certificate_validity_months && to_string(catalog.certificate_validity_months),
      "is_mandatory" => to_string(catalog.is_mandatory),
      "active" => to_string(catalog.active),
      "mandatory_department_ids" => Enum.map(department_ids, &to_string/1),
      "mandatory_position_ids" => Enum.map(position_ids, &to_string/1)
    }
  end

  defp assign_form(socket, params) do
    defaults = %{
      "title" => "",
      "category" => "keselamatan_k3",
      "provider_kind" => "internal",
      "provider_name" => "",
      "description" => "",
      "has_certificate" => "false",
      "certificate_validity_months" => "",
      "is_mandatory" => "false",
      "active" => "true",
      "mandatory_department_ids" => [],
      "mandatory_position_ids" => []
    }

    params = Map.merge(defaults, params)

    duplicate? =
      params["title"] not in [nil, ""] and
        Training.duplicate_active_title?(params["title"], socket.assigns.catalog.id)

    socket
    |> assign(:form, to_form(params, as: :catalog))
    |> assign(:params, params)
    |> assign(:duplicate_title, duplicate?)
  end

  @impl true
  def handle_event("validate", %{"catalog" => params}, socket) do
    {:noreply, assign_form(socket, normalize_checkboxes(params))}
  end

  def handle_event("save", %{"catalog" => params}, socket) do
    user = socket.assigns.current_scope.user
    params = normalize_checkboxes(params)

    result =
      case socket.assigns.live_action do
        :new -> Training.create_catalog(user, params)
        :edit -> Training.update_catalog(user, socket.assigns.catalog, params)
      end

    case result do
      {:ok, catalog} ->
        {:noreply,
         socket
         |> put_flash(:info, "Katalog pelatihan #{catalog.title} disimpan.")
         |> push_navigate(to: ~p"/hr/pelatihan/katalog/#{catalog.id}")}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message(reason))
         |> assign_form(params)}
    end
  end

  # Checkbox grup tanpa pilihan tidak terkirim; bedakan "tidak ada
  # pilihan" (daftar kosong) dari kunci tidak ada.
  defp normalize_checkboxes(params) do
    params
    |> Map.put_new("mandatory_department_ids", [])
    |> Map.put_new("mandatory_position_ids", [])
    |> Map.update!("mandatory_department_ids", &List.wrap/1)
    |> Map.update!("mandatory_position_ids", &List.wrap/1)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path="/hr/pelatihan"
    >
      <.header>
        {@page_title}
        <:subtitle>
          Katalog menentukan kategori, penyelenggara, sertifikat, dan kewajiban pelatihan.
          Mengubah masa berlaku hanya memengaruhi sertifikat berikutnya.
        </:subtitle>
      </.header>

      <.form
        for={@form}
        id="training-catalog-form"
        phx-change="validate"
        phx-submit="save"
        class="space-y-4 rounded-box bg-base-200/60 p-4"
      >
        <div class="grid gap-3 sm:grid-cols-2">
          <.input field={@form[:title]} label="Judul pelatihan" required />
          <.input
            field={@form[:category]}
            type="select"
            label="Kategori"
            options={Catalog.category_options()}
            required
          />
          <.input
            field={@form[:provider_kind]}
            type="select"
            label="Penyelenggara"
            options={[{"Internal", "internal"}, {"Eksternal", "eksternal"}]}
            required
          />
          <.input
            :if={@params["provider_kind"] == "eksternal"}
            field={@form[:provider_name]}
            label="Nama lembaga penyelenggara"
            required
          />
        </div>

        <p
          :if={@duplicate_title}
          id="training-duplicate-title-warning"
          class="rounded-box bg-warning/15 p-3 text-sm"
        >
          Peringatan: sudah ada katalog aktif berjudul sama persis. Lanjutkan hanya bila
          memang pelatihan berbeda (mis. penyelenggara lain).
        </p>

        <.input
          field={@form[:description]}
          type="textarea"
          label="Deskripsi (tujuan, materi ringkas, syarat peserta)"
        />

        <div class="grid gap-3 sm:grid-cols-2">
          <.input
            field={@form[:has_certificate]}
            type="checkbox"
            label="Bersertifikat (peserta selesai menerima sertifikat)"
          />
          <.input
            field={@form[:certificate_validity_months]}
            type="number"
            min="1"
            label={
              if @params["has_certificate"] == "true",
                do: "Masa berlaku sertifikat (bulan, kosong = tanpa kedaluwarsa)",
                else: "Masa berlaku kepatuhan (bulan, kosong = sekali selesai patuh selamanya)"
            }
          />
          <.input
            field={@form[:is_mandatory]}
            type="checkbox"
            label="Pelatihan wajib (dipantau kepatuhannya)"
          />
          <.input field={@form[:active]} type="checkbox" label="Katalog aktif" />
        </div>

        <fieldset :if={@params["is_mandatory"] == "true"} class="space-y-3">
          <legend class="font-semibold">Cakupan wajib</legend>
          <p class="text-sm opacity-80">
            Kosongkan keduanya untuk semua karyawan aktif. Bila diisi, karyawan masuk
            cakupan bila departemennya ATAU jabatannya terpilih.
          </p>
          <div class="grid gap-3 sm:grid-cols-2">
            <div>
              <p class="pb-1 text-sm font-medium">Departemen</p>
              <label
                :for={department <- @departments}
                class="flex min-h-11 items-center gap-2 text-sm"
              >
                <input
                  type="checkbox"
                  name="catalog[mandatory_department_ids][]"
                  value={department.id}
                  checked={to_string(department.id) in @params["mandatory_department_ids"]}
                  class="checkbox checkbox-primary"
                />
                {department.name}
              </label>
              <p :if={@departments == []} class="text-sm opacity-70">Belum ada departemen.</p>
            </div>
            <div>
              <p class="pb-1 text-sm font-medium">Jabatan</p>
              <label :for={position <- @positions} class="flex min-h-11 items-center gap-2 text-sm">
                <input
                  type="checkbox"
                  name="catalog[mandatory_position_ids][]"
                  value={position.id}
                  checked={to_string(position.id) in @params["mandatory_position_ids"]}
                  class="checkbox checkbox-primary"
                />
                {position.name}
                <span :if={position.department} class="opacity-60">
                  ({position.department.name})
                </span>
              </label>
              <p :if={@positions == []} class="text-sm opacity-70">Belum ada jabatan.</p>
            </div>
          </div>
        </fieldset>

        <div class="flex flex-wrap gap-2">
          <button type="submit" id="training-catalog-save" class="btn btn-primary min-h-11">
            Simpan katalog
          </button>
          <.link navigate={~p"/hr/pelatihan"} class="btn btn-outline min-h-11">Batal</.link>
        </div>
      </.form>
    </Layouts.app>
    """
  end
end
