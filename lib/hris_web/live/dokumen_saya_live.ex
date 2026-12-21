defmodule HrisWeb.DokumenSayaLive do
  @moduledoc """
  Dokumen Saya (FR-11 Sprint 13): karyawan melihat + mengunduh
  dokumennya sendiri dan status kelengkapan wajibnya, tanpa upload
  (upload HR saja, OI-18). Hanya dokumen milik akun login,
  ditegakkan konteks; berkas lewat controller `/dokumen/:id`.
  """
  use HrisWeb, :live_view

  import HrisWeb.DocumentComponents

  alias Hris.Documents
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    socket =
      socket
      |> assign(:page_title, "Dokumen Saya")
      |> assign(:employee, employee)
      |> assign(:today, Hris.Attendance.jakarta_today())

    socket =
      if employee do
        socket
        |> assign(:completeness, Documents.completeness(employee))
        |> assign(
          :groups,
          employee.id |> Documents.list_for_employee() |> Documents.group_series()
        )
      else
        socket |> assign(:completeness, nil) |> assign(:groups, [])
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/dokumen-saya">
      <.header>
        Dokumen Saya
        <:subtitle>
          Arsip dokumen Anda di perusahaan. Upload dan perubahan lewat HR.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi dokumen belum bisa
          ditampilkan. Hubungi HR untuk menghubungkan akun ini ke data karyawan Anda.
        </p>
      </div>

      <div :if={@employee} class="space-y-4">
        <.storage_banner />
        <.completeness_summary completeness={@completeness} />

        <section id="my-document-list" class="space-y-3">
          <h2 class="text-lg font-semibold">Dokumen saya</h2>
          <p :if={@groups == []} id="my-document-list-empty" class="text-sm">
            Belum ada dokumen Anda yang terarsip. Serahkan dokumen wajib yang
            kurang ke HR.
          </p>
          <.document_groups_by_kind groups={@groups} today={@today} />
        </section>
      </div>
    </Layouts.app>
    """
  end
end
