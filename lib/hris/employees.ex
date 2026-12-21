defmodule Hris.Employees do
  @moduledoc """
  Context data karyawan (FR-01): departemen, jabatan, dan karyawan.

  Aturan status (BRD §4.5): Tetap/Kontrak/Harian; probation 3 bulan hanya
  calon Tetap/PKWTT; Kontrak/PKWT 1 tahun tanpa probation. Aturan yang
  masih TBD (cuti harian, BPJS probation/kontrak, dsb.) tidak dimodelkan
  di sini.
  """

  import Ecto.Query, warn: false

  alias Hris.Repo
  alias Hris.Employees.{Department, Employee, Position}

  ## Departemen

  def list_departments do
    Repo.all(from d in Department, order_by: [asc: d.name])
  end

  def get_department!(id), do: Repo.get!(Department, id)

  def create_department(attrs) do
    %Department{} |> Department.changeset(attrs) |> Repo.insert()
  end

  def update_department(%Department{} = department, attrs) do
    department |> Department.changeset(attrs) |> Repo.update()
  end

  def delete_department(%Department{} = department), do: Repo.delete(department)

  def change_department(%Department{} = department, attrs \\ %{}) do
    Department.changeset(department, attrs)
  end

  ## Jabatan

  def list_positions do
    Position
    |> order_by([p], asc: p.name)
    |> preload([:department])
    |> Repo.all()
  end

  def get_position!(id) do
    Position |> Repo.get!(id) |> Repo.preload(:department)
  end

  def create_position(attrs) do
    %Position{} |> Position.changeset(attrs) |> Repo.insert()
  end

  def update_position(%Position{} = position, attrs) do
    position |> Position.changeset(attrs) |> Repo.update()
  end

  def delete_position(%Position{} = position), do: Repo.delete(position)

  def change_position(%Position{} = position, attrs \\ %{}) do
    Position.changeset(position, attrs)
  end

  ## Karyawan

  @doc """
  Daftar karyawan dengan pencarian dan filter opsional.

  Opsi: `:search` (nama atau kode/NIK, case-insensitive), `:status`
  (`"tetap" | "kontrak" | "harian"`), `:department_id`, `:active`
  (`true`/`false`; kosong = semua, Sprint 11 export).
  """
  def list_employees(opts \\ []) do
    Employee
    |> filter_search(Keyword.get(opts, :search))
    |> filter_status(Keyword.get(opts, :status))
    |> filter_department(Keyword.get(opts, :department_id))
    |> filter_active(Keyword.get(opts, :active))
    |> order_by([e], asc: e.name)
    |> preload([:department, :position, :supervisor, :user])
    |> Repo.all()
  end

  defp filter_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" ->
        query

      term ->
        pattern = "%#{String.replace(term, ["%", "_"], "")}%"
        where(query, [e], ilike(e.name, ^pattern) or ilike(e.employee_code, ^pattern))
    end
  end

  defp filter_search(query, _), do: query

  defp filter_status(query, status) when status in ["tetap", "kontrak", "harian"] do
    where(query, [e], e.status == ^status)
  end

  defp filter_status(query, _), do: query

  defp filter_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_department(query, _), do: query

  defp filter_active(query, active) when is_boolean(active),
    do: where(query, [e], e.active == ^active)

  defp filter_active(query, _active), do: query

  def get_employee!(id) do
    Employee
    |> Repo.get!(id)
    |> Repo.preload([:department, :position, :supervisor, :user])
  end

  def create_employee(attrs) do
    %Employee{} |> Employee.changeset(attrs) |> Repo.insert()
  end

  def update_employee(%Employee{} = employee, attrs) do
    employee |> Employee.changeset(attrs) |> Repo.update()
  end

  @doc """
  Hapus karyawan permanen. Karyawan yang punya dokumen (FR-11
  Sprint 13, FK `restrict`) ditolak dengan `{:error, :has_documents}`
  — jalan resminya nonaktifkan karyawan, arsip dokumen dipertahankan.
  """
  def delete_employee(%Employee{} = employee) do
    if Repo.exists?(
         from d in Hris.Documents.EmployeeDocument, where: d.employee_id == ^employee.id
       ) do
      {:error, :has_documents}
    else
      Repo.delete(employee)
    end
  end

  def change_employee(%Employee{} = employee, attrs \\ %{}) do
    Employee.changeset(employee, attrs)
  end

  @doc "Pilihan atasan langsung: semua karyawan aktif selain `exclude_id`."
  def supervisor_options(exclude_id \\ nil) do
    query =
      from e in Employee,
        where: e.active == true,
        order_by: [asc: e.name],
        select: {e.name, e.id}

    query = if exclude_id, do: where(query, [e], e.id != ^exclude_id), else: query
    Repo.all(query)
  end
end
