defmodule HrisWeb.Hr.EmployeeLive.Show do
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Employees.Employee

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
     )}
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
