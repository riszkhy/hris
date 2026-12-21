defmodule HrisWeb.Hr.TrainingLive.SessionForm do
  @moduledoc """
  Form sesi pelatihan HR (FR-14 Sprint 16 §4): katalog aktif,
  tanggal+jam mulai/selesai Asia/Jakarta (tersimpan UTC),
  tempat/media, pemateri internal dan/atau eksternal, kapasitas
  wajib, biaya opsional hanya HR. Kapasitas tidak boleh turun di
  bawah terdaftar (ditegakkan konteks). Mutasi `training.manage`.
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.{Attendance, Scheduling, Training}
  alias Hris.Training.Session

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user

    if Training.can_manage?(user) do
      case socket.assigns.live_action do
        :new ->
          {:ok,
           socket
           |> assign(:page_title, "Buat Sesi Pelatihan")
           |> assign(:session, %Session{})
           |> assign_common()
           |> assign_form(%{"catalog_id" => params["catalog_id"] || ""})}

        :edit ->
          case Training.get_session(params["id"]) do
            nil ->
              {:ok,
               socket
               |> put_flash(:error, "Sesi pelatihan tidak ditemukan.")
               |> redirect(to: ~p"/hr/pelatihan")}

            session ->
              {:ok,
               socket
               |> assign(:page_title, "Ubah Sesi Pelatihan")
               |> assign(:session, session)
               |> assign_common()
               |> assign_form(session_params(session))}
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
      catalogs: Training.list_catalogs(active: true),
      trainer_options: Scheduling.employee_options()
    )
  end

  defp session_params(session) do
    %{
      "catalog_id" => to_string(session.catalog_id),
      "starts_at" => jakarta_input(session.starts_at),
      "ends_at" => jakarta_input(session.ends_at),
      "location" => session.location,
      "trainer_employee_id" =>
        session.trainer_employee_id && to_string(session.trainer_employee_id),
      "trainer_name" => session.trainer_name || "",
      "capacity" => to_string(session.capacity),
      "cost_per_participant" =>
        session.cost_per_participant && to_string(session.cost_per_participant),
      "total_cost" => session.total_cost && to_string(session.total_cost)
    }
  end

  defp jakarta_input(utc) do
    utc
    |> Attendance.to_jakarta()
    |> NaiveDateTime.to_iso8601()
    |> String.slice(0, 16)
  end

  defp assign_form(socket, params) do
    defaults = %{
      "catalog_id" => "",
      "starts_at" => "",
      "ends_at" => "",
      "location" => "",
      "trainer_employee_id" => "",
      "trainer_name" => "",
      "capacity" => "",
      "cost_per_participant" => "",
      "total_cost" => ""
    }

    params = Map.merge(defaults, params)
    assign(socket, form: to_form(params, as: :session), params: params)
  end

  @impl true
  def handle_event("validate", %{"session" => params}, socket) do
    {:noreply, assign_form(socket, params)}
  end

  def handle_event("save", %{"session" => params}, socket) do
    user = socket.assigns.current_scope.user

    with {:ok, starts_at} <- parse_jakarta(params["starts_at"], "Jam mulai"),
         {:ok, ends_at} <- parse_jakarta(params["ends_at"], "Jam selesai") do
      attrs =
        params
        |> Map.put("starts_at", starts_at)
        |> Map.put("ends_at", ends_at)

      result =
        case socket.assigns.live_action do
          :new -> Training.create_session(user, attrs)
          :edit -> Training.update_session(user, socket.assigns.session, attrs)
        end

      case result do
        {:ok, session} ->
          {:noreply,
           socket
           |> put_flash(:info, "Sesi pelatihan #{session.catalog.title} disimpan.")
           |> push_navigate(to: ~p"/hr/pelatihan/sesi/#{session.id}")}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, error_message(reason)) |> assign_form(params)}
      end
    else
      {:error, message} ->
        {:noreply, socket |> put_flash(:error, message) |> assign_form(params)}
    end
  end

  # Input datetime-local adalah jam dinding Asia/Jakarta.
  defp parse_jakarta(value, label) do
    value = to_string(value)

    parsed =
      case NaiveDateTime.from_iso8601(value) do
        {:ok, naive} -> {:ok, naive}
        _ -> NaiveDateTime.from_iso8601(value <> ":00")
      end

    case parsed do
      {:ok, naive} -> {:ok, Attendance.jakarta_to_utc(naive)}
      _ -> {:error, "#{label} wajib diisi dengan tanggal dan jam yang valid (WIB)."}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/pelatihan">
      <.header>
        {@page_title}
        <:subtitle>
          Jam ditampilkan dan diisi dalam WIB (Asia/Jakarta). Sesi boleh lintas hari.
          Kapasitas wajib diisi supaya daftar tunggu bekerja; sesi tanpa batas diisi angka besar.
        </:subtitle>
      </.header>

      <.form
        for={@form}
        id="training-session-form"
        phx-change="validate"
        phx-submit="save"
        class="space-y-4 rounded-box bg-base-200/60 p-4"
      >
        <div class="grid gap-3 sm:grid-cols-2">
          <.input
            :if={@live_action == :new}
            field={@form[:catalog_id]}
            type="select"
            label="Katalog pelatihan (aktif)"
            prompt="Pilih katalog"
            options={for catalog <- @catalogs, do: {catalog.title, catalog.id}}
            required
          />
          <div :if={@live_action == :edit}>
            <p class="text-sm font-medium">Katalog pelatihan</p>
            <p class="flex min-h-11 items-center">{@session.catalog.title}</p>
          </div>
          <.input
            field={@form[:location]}
            label="Tempat / media (ruang, alamat, tautan daring)"
            required
          />
          <.input field={@form[:starts_at]} type="datetime-local" label="Mulai (WIB)" required />
          <.input field={@form[:ends_at]} type="datetime-local" label="Selesai (WIB)" required />
          <.input
            field={@form[:trainer_employee_id]}
            type="select"
            label="Pemateri internal (karyawan, opsional)"
            prompt="Tidak ada / eksternal saja"
            options={@trainer_options}
          />
          <.input
            field={@form[:trainer_name]}
            label="Pemateri eksternal (nama bebas, opsional)"
          />
          <.input field={@form[:capacity]} type="number" min="1" label="Kapasitas peserta" required />
          <.input
            field={@form[:cost_per_participant]}
            type="number"
            min="0"
            label="Biaya per peserta (Rp, opsional, hanya HR)"
          />
          <.input
            field={@form[:total_cost]}
            type="number"
            min="0"
            label="Total biaya sesi (Rp, opsional, hanya HR)"
          />
        </div>

        <p :if={@live_action == :new and @catalogs == []} class="text-sm">
          Belum ada katalog aktif.
          <.link navigate={~p"/hr/pelatihan/katalog/baru"} class="link link-primary">
            Buat katalog dulu
          </.link>
          sebelum membuat sesi.
        </p>

        <div class="flex flex-wrap gap-2">
          <button type="submit" id="training-session-save" class="btn btn-primary min-h-11">
            Simpan sesi
          </button>
          <.link navigate={~p"/hr/pelatihan"} class="btn btn-outline min-h-11">Batal</.link>
        </div>
      </.form>
    </Layouts.app>
    """
  end
end
