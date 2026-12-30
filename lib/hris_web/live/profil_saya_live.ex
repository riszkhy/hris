defmodule HrisWeb.ProfilSayaLive do
  @moduledoc """
  Profil Saya (FR-08, Sprint 6): data karyawan yang login, hanya
  baca. Tidak ada field gaji (payroll Sprint 7) dan tidak ada edit
  profil sendiri — perubahan data lewat HR. Akun belum terhubung
  melihat pesan jelas, bukan data orang lain.
  """
  use HrisWeb, :live_view

  alias Hris.Employees.Employee
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Profil Saya")
     |> assign(:employee, Scheduling.employee_for_user(user.id))
     |> assign(:today, Hris.Attendance.jakarta_today())
     |> assign(:onboarding_running, Hris.Onboarding.menu_flags(user).employee)
     |> assign(:offboarding_running, Hris.Offboarding.menu_flags(user).employee)}
  end

  defp format_date(nil), do: "-"
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/profil-saya">
      <.header>
        Profil Saya
        <:subtitle>FR-08 — data Anda, hanya baca. Perubahan lewat HR.</:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi profil belum bisa
          ditampilkan. Hubungi HR untuk menghubungkan akun ini ke data karyawan Anda.
        </p>
      </div>

      <dl :if={@employee} id="my-profile" class="card bg-base-200 p-4 space-y-2">
        <div>
          <dt class="text-sm opacity-70">Nama</dt>
          <dd id="profile-name" class="font-semibold">{@employee.name}</dd>
        </div>
        <div>
          <dt class="text-sm opacity-70">Kode karyawan</dt>
          <dd id="profile-code">{@employee.employee_code}</dd>
        </div>
        <div>
          <dt class="text-sm opacity-70">Departemen</dt>
          <dd id="profile-department">
            {(@employee.department && @employee.department.name) || "-"}
          </dd>
        </div>
        <div>
          <dt class="text-sm opacity-70">Jabatan</dt>
          <dd id="profile-position">{(@employee.position && @employee.position.name) || "-"}</dd>
        </div>
        <div>
          <dt class="text-sm opacity-70">Status</dt>
          <dd id="profile-status">{Employee.status_label(@employee.status)}</dd>
        </div>
        <div>
          <dt class="text-sm opacity-70">Tanggal masuk</dt>
          <dd id="profile-hire-date">{format_date(@employee.hire_date)}</dd>
        </div>
        <div>
          <dt class="text-sm opacity-70">Atasan langsung</dt>
          <dd id="profile-supervisor">
            {(@employee.supervisor && @employee.supervisor.name) || "-"}
          </dd>
        </div>
        <div :if={@employee.probation_until}>
          <dt class="text-sm opacity-70">Probation sampai</dt>
          <dd id="profile-probation">
            {format_date(@employee.probation_until)}
            <span :if={Employee.in_probation?(@employee, @today)} class="badge badge-warning">
              Dalam probation
            </span>
          </dd>
        </div>
        <div :if={@employee.contract_until}>
          <dt class="text-sm opacity-70">Kontrak sampai</dt>
          <dd id="profile-contract">{format_date(@employee.contract_until)}</dd>
        </div>
      </dl>

      <p :if={@employee} class="mt-4 flex flex-wrap gap-2">
        <.link
          navigate={~p"/dokumen-saya"}
          id="profile-documents-link"
          class="btn btn-primary btn-soft min-h-11"
        >
          Dokumen Saya
        </.link>
        <.link
          navigate={~p"/klaim-saya"}
          id="profile-claims-link"
          class="btn btn-primary btn-soft min-h-11"
        >
          Klaim & Kasbon Saya
        </.link>
        <.link
          navigate={~p"/pelatihan-saya"}
          id="profile-training-link"
          class="btn btn-primary btn-soft min-h-11"
        >
          Pelatihan Saya
        </.link>
        <.link
          :if={@onboarding_running}
          navigate={~p"/onboarding-saya"}
          id="profile-onboarding-link"
          class="btn btn-primary btn-soft min-h-11"
        >
          Onboarding Saya
        </.link>
        <.link
          :if={@offboarding_running}
          navigate={~p"/offboarding-saya"}
          id="profile-offboarding-link"
          class="btn btn-primary btn-soft min-h-11"
        >
          Offboarding Saya
        </.link>
      </p>
    </Layouts.app>
    """
  end
end
