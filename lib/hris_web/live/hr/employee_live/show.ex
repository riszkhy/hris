defmodule HrisWeb.Hr.EmployeeLive.Show do
  use HrisWeb, :live_view

  import HrisWeb.OffboardingComponents, only: [offboarding_status_badge: 1]
  import HrisWeb.OnboardingComponents

  alias Hris.Employees
  alias Hris.Employees.Employee
  alias Hris.Offboarding
  alias Hris.Onboarding

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    employee = Employees.get_employee!(id)
    user = socket.assigns.current_scope.user

    # Tautan + badge dokumen hanya pemegang izin dokumen (Sprint 13).
    can_documents =
      Hris.Authorization.can?(user, "documents.view") or
        Hris.Authorization.can?(user, "documents.manage")

    # Riwayat appraisal (Sprint 15) hanya pemegang appraisal.view/
    # manage; nilai tidak tampil ke pemegang employees.view saja.
    can_appraisal = Hris.Appraisal.can_view?(user)

    # Panel onboarding (Sprint 17) gate onboarding.view/manage.
    can_onboarding = Onboarding.can_view?(user)
    onboarding = if can_onboarding, do: Onboarding.latest_for_employee(employee.id)

    # Panel offboarding (Sprint 18) gate offboarding.view/manage;
    # jenis keluar tampil di panel HR ini, rincian alasan tidak.
    can_offboarding = Offboarding.can_view?(user)
    offboarding = if can_offboarding, do: Offboarding.latest_for_employee(employee.id)

    {:ok,
     socket
     |> assign(:page_title, employee.name)
     |> assign(:employee, employee)
     |> assign(:can_documents, can_documents)
     |> assign(:can_appraisal, can_appraisal)
     |> assign(
       :appraisal_history,
       if(can_appraisal, do: Hris.Appraisal.history_for_employee(user, employee.id), else: [])
     )
     |> assign(
       :document_completeness,
       if(can_documents, do: Hris.Documents.completeness(employee))
     )
     |> assign(:can_onboarding, can_onboarding)
     |> assign(:can_onboarding_manage, Onboarding.can_manage?(user))
     |> assign(:onboarding, onboarding)
     |> assign(
       :onboarding_entry,
       onboarding && Onboarding.decorate(onboarding, Hris.Attendance.jakarta_today(), user)
     )
     |> assign(:onboarding_start_form, to_form(%{"start_on" => ""}, as: :onboarding_start))
     |> assign(:can_offboarding, can_offboarding)
     |> assign(:can_offboarding_manage, Offboarding.can_manage?(user))
     |> assign(:offboarding, offboarding)
     |> assign(
       :offboarding_entry,
       offboarding && Offboarding.decorate(offboarding, Hris.Attendance.jakarta_today(), user)
     )}
  end

  @impl true
  def handle_event("start_onboarding", %{"onboarding_start" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Onboarding.start_onboarding(user, socket.assigns.employee.id, params) do
      {:ok, onboarding} ->
        {:noreply,
         socket
         |> put_flash(:info, "Onboarding #{onboarding.snapshot_name} dimulai.")
         |> push_navigate(to: ~p"/hr/onboarding/#{onboarding.id}")}

      {:error, {:already_running, onboarding}} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message({:already_running, onboarding}))
         |> push_navigate(to: ~p"/hr/onboarding/#{onboarding.id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp fmt_date(nil), do: "—"
  defp fmt_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/karyawan">
      <.header>
        {@employee.name}
        <:subtitle>
          {Employee.status_label(@employee.status)}
          <span :if={Employee.in_probation?(@employee)} class="badge badge-warning">
            Dalam probation
          </span>
        </:subtitle>
        <:actions>
          <.link
            :if={@can_documents}
            navigate={~p"/hr/karyawan/#{@employee.id}/dokumen"}
            id="employee-documents-link"
            class="btn btn-primary btn-soft min-h-11"
          >
            Dokumen
          </.link>
          <.link navigate={~p"/hr/karyawan/#{@employee}/edit"} class="btn btn-primary">
            Edit
          </.link>
          <.link navigate={~p"/hr/karyawan"} class="btn btn-ghost">Kembali</.link>
        </:actions>
      </.header>

      <.list>
        <:item title="Kode / NIK">{@employee.employee_code}</:item>
        <:item title="Status">{Employee.status_label(@employee.status)}</:item>
        <:item title="Departemen">{(@employee.department && @employee.department.name) || "—"}</:item>
        <:item title="Jabatan">{(@employee.position && @employee.position.name) || "—"}</:item>
        <:item title="Atasan langsung">
          {(@employee.supervisor && @employee.supervisor.name) || "—"}
        </:item>
        <:item title="Tanggal masuk">{fmt_date(@employee.hire_date)}</:item>
        <:item :if={@employee.status == "tetap"} title="Probation sampai">
          {fmt_date(@employee.probation_until)}
        </:item>
        <:item :if={@employee.status == "kontrak"} title="Kontrak sampai">
          {fmt_date(@employee.contract_until)}
        </:item>
        <:item title="Akun login">{(@employee.user && @employee.user.email) || "—"}</:item>
        <:item title="Aktif">{if @employee.active, do: "Ya", else: "Tidak"}</:item>
        <:item :if={@can_documents} title="Dokumen wajib">
          <span id="employee-documents-completeness">
            {length(@document_completeness.fulfilled)}/{length(@document_completeness.required)} terpenuhi
            <span :if={@document_completeness.missing != []}>
              , kurang {Enum.map_join(
                @document_completeness.missing,
                ", ",
                &Hris.Documents.kind_label/1
              )}
            </span>
          </span>
        </:item>
      </.list>

      <section :if={@can_onboarding} id="employee-onboarding" class="mt-6 space-y-2">
        <h2 class="text-lg font-semibold">Onboarding</h2>
        <div :if={@onboarding_entry} class="space-y-2 rounded-box bg-base-200/60 p-4">
          <div class="flex flex-wrap items-center gap-2">
            <.onboarding_status_badge status={@onboarding.status} />
            <span class="text-sm">
              mulai kerja {Onboarding.format_date(@onboarding.start_on)} · {Hris.Onboarding.EmployeeOnboarding.source_label(
                @onboarding.source
              )}
            </span>
            <.link
              navigate={~p"/hr/onboarding/#{@onboarding.id}"}
              id="employee-onboarding-link"
              class="btn btn-primary btn-soft btn-sm min-h-11"
            >
              Lihat checklist
            </.link>
          </div>
          <.progress_bar entry={@onboarding_entry} />
        </div>
        <div :if={is_nil(@onboarding_entry)} class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm">Karyawan ini belum pernah onboarding.</p>
          <.form
            :if={@can_onboarding_manage}
            for={@onboarding_start_form}
            id="employee-onboarding-start-form"
            phx-submit="start_onboarding"
            class="mt-3 flex flex-wrap items-end gap-2"
          >
            <.input
              field={@onboarding_start_form[:start_on]}
              type="date"
              label="Tanggal mulai kerja (kosong = tanggal masuk)"
            />
            <button type="submit" class="btn btn-primary min-h-11">Mulai Onboarding</button>
          </.form>
        </div>
        <.form
          :if={@onboarding_entry && @onboarding.status != "berjalan" && @can_onboarding_manage}
          for={@onboarding_start_form}
          id="employee-onboarding-restart-form"
          phx-submit="start_onboarding"
          class="flex flex-wrap items-end gap-2"
        >
          <.input
            field={@onboarding_start_form[:start_on]}
            type="date"
            label="Mulai onboarding lagi (transfer/kembali bekerja)"
          />
          <button type="submit" class="btn btn-outline min-h-11">Mulai Lagi</button>
        </.form>
      </section>

      <section :if={@can_offboarding} id="employee-offboarding" class="mt-6 space-y-2">
        <h2 class="text-lg font-semibold">Offboarding</h2>
        <div :if={@offboarding_entry} class="space-y-2 rounded-box bg-base-200/60 p-4">
          <div class="flex flex-wrap items-center gap-2">
            <.offboarding_status_badge status={@offboarding.status} />
            <span class="text-sm break-words">
              {Hris.Offboarding.EmployeeOffboarding.exit_type_label(@offboarding.exit_type)} · hari terakhir {Offboarding.format_date(
                @offboarding.effective_on
              )}
            </span>
            <.link
              navigate={~p"/hr/offboarding/#{@offboarding.id}"}
              id="employee-offboarding-link"
              class="btn btn-primary btn-soft btn-sm min-h-11"
            >
              Lihat checklist
            </.link>
          </div>
          <HrisWeb.OffboardingComponents.progress_bar entry={@offboarding_entry} />
        </div>
        <div :if={is_nil(@offboarding_entry)} class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm">Karyawan ini belum pernah offboarding.</p>
          <.link
            :if={@can_offboarding_manage}
            navigate={~p"/hr/offboarding?employee_id=#{@employee.id}"}
            id="employee-offboarding-start-link"
            class="btn btn-primary mt-3 min-h-11"
          >
            Mulai Offboarding
          </.link>
        </div>
        <.link
          :if={@offboarding_entry && @offboarding.status != "berjalan" && @can_offboarding_manage}
          navigate={~p"/hr/offboarding?employee_id=#{@employee.id}"}
          id="employee-offboarding-restart-link"
          class="btn btn-outline min-h-11"
        >
          Mulai Offboarding Lagi
        </.link>
      </section>

      <section :if={@can_appraisal} id="employee-appraisal-history" class="mt-6 space-y-2">
        <h2 class="text-lg font-semibold">Riwayat Appraisal</h2>
        <p :if={@appraisal_history == []} class="text-sm text-base-content/70">
          Belum ada hasil appraisal terbit untuk karyawan ini.
        </p>
        <ul class="space-y-2 text-sm">
          <li
            :for={participant <- @appraisal_history}
            id={"appraisal-history-#{participant.id}"}
            class="flex flex-wrap items-center gap-2 rounded-box bg-base-200/60 p-3"
          >
            <.link
              navigate={~p"/hr/appraisal/#{participant.cycle_id}/peserta/#{participant.id}"}
              class="font-medium hover:underline"
            >
              {participant.cycle.name} ({participant.cycle.year})
            </.link>
            <%= if participant.stage == "diterbitkan" do %>
              <span>Nilai resmi {Hris.Appraisal.format_score(participant.official_score)}</span>
              <span class="badge badge-sm">{participant.category}</span>
            <% else %>
              <span class="badge badge-error badge-outline badge-sm">Tidak dinilai</span>
            <% end %>
            <span :if={participant.rater_employee} class="text-base-content/60">
              penilai {participant.rater_employee.name}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
