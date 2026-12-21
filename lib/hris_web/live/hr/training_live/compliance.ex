defmodule HrisWeb.Hr.TrainingLive.Compliance do
  @moduledoc """
  Panel Kepatuhan Pelatihan Wajib HR (FR-14 Sprint 16, OI-31
  §7.3): per katalog wajib jumlah cakupan/patuh/segera
  kedaluwarsa/belum patuh, daftar karyawan belum patuh dengan
  departemen/jabatan/atasan, tombol daftarkan ke sesi terjadwal
  terdekat katalog itu. Gate `training.view`/`manage` dari
  live_session; mendaftarkan hanya `training.manage`.
  Kepatuhan tidak memblokir proses lain.
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.Training

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Kepatuhan Pelatihan Wajib")
     |> assign(:can_manage, Training.can_manage?(socket.assigns.current_scope.user))
     |> assign(:pending_conflicts, nil)
     |> load_data()}
  end

  defp load_data(socket) do
    assign(socket, :compliance, Training.compliance())
  end

  @impl true
  def handle_event(
        "register_next",
        %{"catalog-id" => catalog_id, "employee-id" => employee_id},
        socket
      ) do
    register(socket, catalog_id, employee_id, confirm_conflicts: false)
  end

  def handle_event("confirm_conflicts", _params, socket) do
    case socket.assigns.pending_conflicts do
      nil ->
        {:noreply, socket}

      %{catalog_id: catalog_id, employee_id: employee_id} ->
        register(socket, catalog_id, employee_id, confirm_conflicts: true)
    end
  end

  def handle_event("dismiss_conflicts", _params, socket) do
    {:noreply, assign(socket, :pending_conflicts, nil)}
  end

  defp register(socket, catalog_id, employee_id, opts) do
    user = socket.assigns.current_scope.user

    case Training.next_session_for_catalog(catalog_id) do
      nil ->
        {:noreply,
         put_flash(socket, :error, "Belum ada sesi terjadwal terdekat untuk katalog ini.")}

      session ->
        case Training.register_participant(user, session, employee_id, opts) do
          {:ok, participant} ->
            {:noreply,
             socket
             |> assign(:pending_conflicts, nil)
             |> put_flash(
               :info,
               "#{participant.employee.name} didaftarkan ke sesi #{session.catalog.title} " <>
                 "(#{Training.session_when_label(session)}): " <>
                 Hris.Training.Participant.status_label(participant.status) <> "."
             )
             |> load_data()}

          {:error, {:conflicts, conflicts}} ->
            employee = Hris.Employees.get_employee!(employee_id)

            {:noreply,
             assign(socket, :pending_conflicts, %{
               catalog_id: catalog_id,
               employee_id: employee_id,
               employee_name: employee.name,
               messages: Enum.map(conflicts, & &1.message)
             })}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, error_message(reason))}
        end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path="/hr/pelatihan/kepatuhan"
    >
      <.header>
        Kepatuhan Pelatihan Wajib
        <:subtitle>
          Patuh berarti selesai dan sertifikatnya terarsip belum kedaluwarsa
          (atau penyelesaian dalam masa berlaku kepatuhan). Pemantauan saja,
          tidak memblokir absensi, lembur, cuti, payroll, atau appraisal.
        </:subtitle>
      </.header>

      <div
        :if={@pending_conflicts}
        id="training-compliance-conflicts"
        class="rounded-box bg-warning/15 p-3"
      >
        <h2 class="font-semibold">
          Peringatan bentrok untuk {@pending_conflicts.employee_name}
        </h2>
        <ul class="mt-2 list-disc ps-5 text-sm">
          <li :for={message <- @pending_conflicts.messages}>{message}</li>
        </ul>
        <div class="mt-3 flex flex-wrap gap-2">
          <button
            type="button"
            phx-click="confirm_conflicts"
            id="training-compliance-confirm"
            class="btn btn-warning min-h-11"
          >
            Tetap daftarkan
          </button>
          <button type="button" phx-click="dismiss_conflicts" class="btn btn-ghost min-h-11">
            Batalkan
          </button>
        </div>
      </div>

      <p :if={@compliance == []} id="training-compliance-empty" class="text-sm">
        Belum ada katalog pelatihan wajib yang aktif. Tandai katalog sebagai wajib
        beserta cakupannya untuk memantau kepatuhan di sini.
      </p>

      <section
        :for={entry <- @compliance}
        id={"training-compliance-#{entry.catalog.id}"}
        class="rounded-box bg-base-200/60 p-4"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h2 class="font-semibold">
            <.link navigate={~p"/hr/pelatihan/katalog/#{entry.catalog.id}"} class="hover:underline">
              {entry.catalog.title}
            </.link>
          </h2>
          <div class="flex flex-wrap gap-1">
            <.catalog_badges catalog={entry.catalog} />
          </div>
        </div>
        <p class="mt-1 text-sm opacity-80">Cakupan: {Training.scope_label(entry.catalog)}</p>

        <div class="mt-3 grid grid-cols-2 gap-3 text-sm lg:grid-cols-4">
          <div class="rounded-box bg-base-100 p-3">
            <p class="opacity-70">Cakupan</p>
            <p class="text-2xl font-bold">{entry.scope_count}</p>
          </div>
          <div class="rounded-box bg-base-100 p-3">
            <p class="opacity-70">Patuh</p>
            <p class="text-2xl font-bold text-success">{entry.compliant_count}</p>
          </div>
          <div class="rounded-box bg-base-100 p-3">
            <p class="opacity-70">Segera kedaluwarsa</p>
            <p class="text-2xl font-bold text-warning">{entry.expiring_soon_count}</p>
          </div>
          <div class="rounded-box bg-base-100 p-3">
            <p class="opacity-70">Belum patuh</p>
            <p class="text-2xl font-bold text-error">{entry.non_compliant_count}</p>
          </div>
        </div>

        <h3 class="mt-4 pb-2 text-sm font-semibold">Belum patuh</h3>
        <p :if={entry.non_compliant == []} class="text-sm">
          Semua karyawan cakupan sudah patuh.
        </p>
        <ul class="space-y-2">
          <li
            :for={row <- entry.non_compliant}
            id={"training-noncompliant-#{entry.catalog.id}-#{row.employee.id}"}
            class="flex flex-wrap items-center justify-between gap-2 rounded-box bg-base-100 p-3 text-sm"
          >
            <div>
              <span class="font-medium">{row.employee.name}</span>
              <span class="opacity-70">
                ({row.employee.employee_code}
                <span :if={row.employee.department}>· {row.employee.department.name}</span>
                <span :if={row.employee.position}>· {row.employee.position.name}</span>
                <span :if={row.employee.supervisor}>
                  · atasan {row.employee.supervisor.name}
                </span>)
              </span>
              <p :if={row.last_completion} class="opacity-70">
                Penyelesaian terakhir {Calendar.strftime(row.last_completion, "%d/%m/%Y")}
                <span :if={row.certificate_expires_on}>
                  · sertifikat kedaluwarsa {Calendar.strftime(row.certificate_expires_on, "%d/%m/%Y")}
                </span>
              </p>
            </div>
            <div class="flex flex-wrap items-center gap-2">
              <.compliance_badge status={row.status} />
              <button
                :if={@can_manage and entry.next_session}
                type="button"
                phx-click="register_next"
                phx-value-catalog-id={entry.catalog.id}
                phx-value-employee-id={row.employee.id}
                id={"training-register-next-#{entry.catalog.id}-#{row.employee.id}"}
                class="btn btn-primary btn-outline btn-sm min-h-11"
              >
                Daftarkan ke sesi terdekat
              </button>
              <span :if={is_nil(entry.next_session)} class="opacity-70">
                Belum ada sesi terjadwal
              </span>
            </div>
          </li>
        </ul>

        <div :if={entry.expiring_soon != []}>
          <h3 class="mt-4 pb-2 text-sm font-semibold">Segera kedaluwarsa (≤30 hari)</h3>
          <ul class="space-y-1 text-sm">
            <li
              :for={row <- entry.expiring_soon}
              class="flex min-h-11 flex-wrap items-center gap-2"
            >
              <span class="font-medium">{row.employee.name}</span>
              <.compliance_badge status={row.status} />
              <span :if={row.certificate_expires_on} class="opacity-70">
                kedaluwarsa {Calendar.strftime(row.certificate_expires_on, "%d/%m/%Y")}
              </span>
            </li>
          </ul>
        </div>
      </section>

      <.link navigate={~p"/hr/pelatihan"} class="btn btn-ghost min-h-11">
        ← Kembali ke Pelatihan
      </.link>
    </Layouts.app>
    """
  end
end
