defmodule HrisWeb.Atasan.DocumentLive.Index do
  @moduledoc """
  Dokumen Bawahan (FR-11 Sprint 13, OI-19): atasan langsung hanya
  melihat kontrak + sertifikat bawahan langsungnya (termasuk versi
  lama), murni baca. KTP/KK/ijazah/lainnya tidak pernah dirender di
  sini dan URL langsungnya ditolak controller. Hak kelola
  (`documents.manage`) tetap lewat halaman HR, halaman ini tidak
  berubah.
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
      |> assign(:page_title, "Dokumen Bawahan")
      |> assign(:employee, employee)
      |> assign(:today, Hris.Attendance.jakarta_today())

    socket =
      if employee do
        documents = Documents.list_for_supervisor(employee.id)

        groups_by_employee =
          documents
          |> Enum.group_by(& &1.employee_id)
          |> Enum.map(fn {_employee_id, docs} ->
            %{
              employee: hd(docs).employee,
              groups: Documents.group_series(docs)
            }
          end)
          |> Enum.sort_by(& &1.employee.name)

        socket
        |> assign(:subordinates, Documents.subordinates(employee.id))
        |> assign(:groups_by_employee, groups_by_employee)
      else
        socket |> assign(:subordinates, []) |> assign(:groups_by_employee, [])
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/atasan/dokumen">
      <.header>
        Dokumen Bawahan
        <:subtitle>
          Kontrak dan sertifikat bawahan langsung Anda, hanya baca.
          Dokumen identitas (KTP/KK/ijazah) hanya untuk HR dan pemiliknya.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi dokumen bawahan
          tidak bisa ditampilkan. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee}>
        <p :if={@subordinates == []} id="no-subordinates" class="text-sm">
          Anda belum punya bawahan langsung, jadi tidak ada dokumen bawahan
          yang ditampilkan.
        </p>
        <p
          :if={@subordinates != [] && @groups_by_employee == []}
          id="subordinate-documents-empty"
          class="text-sm"
        >
          Belum ada kontrak/sertifikat bawahan langsung Anda yang terarsip.
        </p>

        <section
          :for={entry <- @groups_by_employee}
          id={"subordinate-documents-#{entry.employee.id}"}
          class="mt-4 space-y-3"
        >
          <h2 class="text-lg font-semibold">
            {entry.employee.name} ({entry.employee.employee_code})
          </h2>
          <.document_series_card :for={group <- entry.groups} group={group} today={@today} />
        </section>
      </div>
    </Layouts.app>
    """
  end
end
