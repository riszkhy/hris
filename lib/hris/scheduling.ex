defmodule Hris.Scheduling do
  @moduledoc """
  Context shift & jadwal (FR-02): definisi shift dan penugasan shift
  per karyawan per periode tanggal.

  Aturan yang sudah diputuskan (BRD/SRS v0.3): 3 shift produksi
  Pagi 07.00–15.00, Sore 15.00–23.00, Malam 23.00–07.00, istirahat
  1 jam di tengah shift (kerja efektif 7 jam/shift); penugasan manual
  per periode tanggal (disetujui Riszkhy 14 Des 2026), tanpa rotasi
  otomatis.

  Yang tetap TBD dan tidak dimodelkan sebagai aturan: jam non-shift
  (OI-02), pola rotasi (OI-03), hari kerja & atribusi tanggal shift
  malam (OI-04, diputuskan bersama check-in di Sprint 3).
  """

  import Ecto.Query, warn: false

  alias Hris.Repo
  alias Hris.Employees.Employee
  alias Hris.Scheduling.{Shift, ShiftAssignment}

  @production_shifts [
    %{name: "Pagi", kind: "produksi", start_time: ~T[07:00:00], end_time: ~T[15:00:00]},
    %{name: "Sore", kind: "produksi", start_time: ~T[15:00:00], end_time: ~T[23:00:00]},
    %{name: "Malam", kind: "produksi", start_time: ~T[23:00:00], end_time: ~T[07:00:00]}
  ]

  ## Shift

  def list_shifts(opts \\ []) do
    query = from s in Shift, order_by: [asc: s.start_time, asc: s.name]

    query =
      if Keyword.get(opts, :active_only) do
        where(query, [s], s.active == true)
      else
        query
      end

    Repo.all(query)
  end

  def get_shift!(id), do: Repo.get!(Shift, id)

  def create_shift(attrs) do
    %Shift{} |> Shift.changeset(attrs) |> Repo.insert()
  end

  def update_shift(%Shift{} = shift, attrs) do
    shift |> Shift.changeset(attrs) |> Repo.update()
  end

  def deactivate_shift(%Shift{} = shift), do: update_shift(shift, %{active: false})
  def reactivate_shift(%Shift{} = shift), do: update_shift(shift, %{active: true})

  @doc """
  Hapus shift. Shift yang sudah dipakai penugasan tidak boleh dihapus
  (hanya dinonaktifkan) supaya riwayat jadwal tetap terbaca.
  """
  def delete_shift(%Shift{} = shift) do
    if Repo.exists?(from a in ShiftAssignment, where: a.shift_id == ^shift.id) do
      {:error, :shift_in_use}
    else
      Repo.delete(shift)
    end
  end

  def change_shift(%Shift{} = shift, attrs \\ %{}) do
    Shift.changeset(shift, attrs)
  end

  @doc """
  Seed idempoten 3 shift produksi terkonfirmasi (istirahat 60 menit).
  Aman dijalankan berulang: shift yang namanya sudah ada tidak diubah
  dan tidak diduplikat. Tidak membuat entri non-shift (jamnya TBD,
  OI-02) dan tidak membuat data karyawan demo.
  """
  def seed_production_shifts! do
    Enum.map(@production_shifts, fn attrs ->
      attrs = Map.merge(attrs, %{break_minutes: 60, active: true})

      %Shift{}
      |> Shift.changeset(attrs)
      |> Repo.insert!(on_conflict: :nothing, conflict_target: :name)

      Repo.get_by!(Shift, name: attrs.name)
    end)
  end

  ## Penugasan shift

  @doc """
  Penugasan yang belum berakhir (berjalan hari ini atau mulai di masa
  depan), terbaru dulu. Opsi: `:search` (nama/kode karyawan),
  `:department_id`, `:shift_id`, `:today` (untuk test).
  """
  def list_current_assignments(opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())

    ShiftAssignment
    |> join(:inner, [a], e in assoc(a, :employee))
    |> where([a], is_nil(a.effective_until) or a.effective_until >= ^today)
    |> filter_assignment_search(Keyword.get(opts, :search))
    |> filter_assignment_department(Keyword.get(opts, :department_id))
    |> filter_assignment_shift(Keyword.get(opts, :shift_id))
    |> order_by([a, e], asc: e.name, asc: a.effective_from)
    |> preload([:shift, :swap_request, employee: [:department]])
    |> Repo.all()
  end

  @doc "Riwayat penugasan yang sudah berakhir, terbaru dulu (maks `limit`)."
  def list_past_assignments(opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    limit = Keyword.get(opts, :limit, 20)

    ShiftAssignment
    |> join(:inner, [a], e in assoc(a, :employee))
    |> where([a], not is_nil(a.effective_until) and a.effective_until < ^today)
    |> filter_assignment_search(Keyword.get(opts, :search))
    |> filter_assignment_department(Keyword.get(opts, :department_id))
    |> filter_assignment_shift(Keyword.get(opts, :shift_id))
    |> order_by([a], desc: a.effective_until, desc: a.effective_from)
    |> limit(^limit)
    |> preload([:shift, :swap_request, employee: [:department]])
    |> Repo.all()
  end

  defp filter_assignment_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" ->
        query

      term ->
        pattern = "%#{String.replace(term, ["%", "_"], "")}%"
        where(query, [a, e], ilike(e.name, ^pattern) or ilike(e.employee_code, ^pattern))
    end
  end

  defp filter_assignment_search(query, _), do: query

  defp filter_assignment_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [a, e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_assignment_department(query, _), do: query

  defp filter_assignment_shift(query, shift_id)
       when is_integer(shift_id) or is_binary(shift_id) do
    case Integer.parse(to_string(shift_id)) do
      {id, ""} -> where(query, [a], a.shift_id == ^id)
      _ -> query
    end
  end

  defp filter_assignment_shift(query, _), do: query

  @doc """
  Karyawan aktif yang hari ini belum punya penugasan mencakup hari
  ini — keadaan sah (mis. non-shift yang jamnya belum diputuskan),
  ditampilkan eksplisit sebagai peringatan "Belum ada shift".
  Opsi `:search`, `:department_id`, `:today`.
  """
  def list_employees_without_active_shift(opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())

    covered_ids =
      from a in ShiftAssignment,
        where: a.effective_from <= ^today,
        where: is_nil(a.effective_until) or a.effective_until >= ^today,
        select: a.employee_id

    Employee
    |> where([e], e.active == true)
    |> where([e], e.id not in subquery(covered_ids))
    |> filter_employee_search(Keyword.get(opts, :search))
    |> filter_employee_department(Keyword.get(opts, :department_id))
    |> order_by([e], asc: e.name)
    |> preload([:department])
    |> Repo.all()
  end

  defp filter_employee_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" ->
        query

      term ->
        pattern = "%#{String.replace(term, ["%", "_"], "")}%"
        where(query, [e], ilike(e.name, ^pattern) or ilike(e.employee_code, ^pattern))
    end
  end

  defp filter_employee_search(query, _), do: query

  defp filter_employee_department(query, department_id)
       when is_integer(department_id) or is_binary(department_id) do
    case Integer.parse(to_string(department_id)) do
      {id, ""} -> where(query, [e], e.department_id == ^id)
      _ -> query
    end
  end

  defp filter_employee_department(query, _), do: query

  def get_assignment!(id) do
    ShiftAssignment
    |> Repo.get!(id)
    |> Repo.preload([:shift, :swap_request, employee: [:department]])
  end

  def create_assignment(attrs) do
    %ShiftAssignment{}
    |> ShiftAssignment.changeset(attrs)
    |> Repo.insert()
    |> preload_assignment()
  end

  def update_assignment(%ShiftAssignment{} = assignment, attrs) do
    assignment
    |> ShiftAssignment.changeset(attrs)
    |> Repo.update()
    |> preload_assignment()
  end

  defp preload_assignment({:ok, assignment}),
    do: {:ok, Repo.preload(assignment, [:shift, :swap_request, employee: [:department]])}

  defp preload_assignment(other), do: other

  @doc """
  Tutup penugasan pada `until_date` (hari terakhir berlaku). Riwayat
  tetap ada; penugasan yang sudah lewat tidak diedit diam-diam —
  menutup dengan tanggal sebelum `effective_from` ditolak changeset.
  """
  def close_assignment(%ShiftAssignment{} = assignment, %Date{} = until_date) do
    update_assignment(assignment, %{effective_until: until_date})
  end

  @doc """
  Ganti shift karyawan mulai `attrs.effective_from`: penugasan lama
  yang masih terbuka/berjalan ditutup sehari sebelum tanggal mulai
  baru, lalu penugasan baru dibuat — dalam satu transaksi, riwayat
  tetap terbaca. Ditolak bila ada penugasan lain yang mulai pada/
  setelah tanggal mulai baru (tumpang tindih).
  """
  def change_employee_shift(attrs) do
    # Cek overlap dilewati di sini: penugasan lama yang berjalan memang
    # akan ditutup dulu di dalam transaksi, baru penugasan baru dicek.
    changeset = ShiftAssignment.changeset(%ShiftAssignment{}, attrs, skip_overlap_check: true)

    if changeset.valid? do
      employee_id = Ecto.Changeset.get_field(changeset, :employee_id)
      from = Ecto.Changeset.get_field(changeset, :effective_from)

      Repo.transaction(fn ->
        overlapping =
          Repo.all(
            from a in ShiftAssignment,
              where: a.employee_id == ^employee_id,
              where: is_nil(a.effective_until) or a.effective_until >= ^from,
              order_by: [asc: a.effective_from]
          )

        cond do
          Enum.any?(overlapping, &(Date.compare(&1.effective_from, from) != :lt)) ->
            Repo.rollback(add_overlap_error(changeset))

          true ->
            Enum.each(overlapping, fn old ->
              {:ok, _} =
                old
                |> ShiftAssignment.changeset(%{effective_until: Date.add(from, -1)})
                |> Repo.update()
            end)

            case %ShiftAssignment{} |> ShiftAssignment.changeset(attrs) |> Repo.insert() do
              {:ok, assignment} ->
                Repo.preload(assignment, [:shift, :swap_request, employee: [:department]])

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
        end
      end)
    else
      {:error, changeset}
    end
  end

  defp add_overlap_error(changeset) do
    Ecto.Changeset.add_error(
      changeset,
      :effective_from,
      "periode penugasan tumpang tindih dengan penugasan lain karyawan ini"
    )
  end

  def delete_assignment(%ShiftAssignment{} = assignment), do: Repo.delete(assignment)

  def change_assignment(%ShiftAssignment{} = assignment, attrs \\ %{}) do
    ShiftAssignment.changeset(assignment, attrs)
  end

  @doc "Penugasan karyawan yang mencakup `date` (default hari ini), atau nil."
  def assignment_for_employee_on(employee_id, date \\ Date.utc_today()) do
    ShiftAssignment
    |> where([a], a.employee_id == ^employee_id)
    |> where([a], a.effective_from <= ^date)
    |> where([a], is_nil(a.effective_until) or a.effective_until >= ^date)
    |> preload([:shift, swap_request: [:requester, :counterpart]])
    |> Repo.one()
  end

  @doc "Penugasan karyawan berikutnya setelah `date`, atau nil."
  def next_assignment_for_employee(employee_id, date \\ Date.utc_today()) do
    ShiftAssignment
    |> where([a], a.employee_id == ^employee_id)
    |> where([a], a.effective_from > ^date)
    |> order_by([a], asc: a.effective_from)
    |> limit(1)
    |> preload([:shift, swap_request: [:requester, :counterpart]])
    |> Repo.one()
  end

  @doc "Riwayat penugasan seorang karyawan, terbaru dulu."
  def list_assignments_for_employee(employee_id) do
    ShiftAssignment
    |> where([a], a.employee_id == ^employee_id)
    |> order_by([a], desc: a.effective_from)
    |> preload([:shift, swap_request: [:requester, :counterpart]])
    |> Repo.all()
  end

  @doc "Data karyawan yang terhubung ke akun login `user_id`, atau nil."
  def employee_for_user(user_id) do
    Employee
    |> where([e], e.user_id == ^user_id)
    |> preload([:department, :position, :supervisor])
    |> Repo.one()
  end

  @doc "Pilihan karyawan aktif untuk form penugasan: `{nama (kode), id}`."
  def employee_options do
    Repo.all(
      from e in Employee,
        where: e.active == true,
        order_by: [asc: e.name],
        select: {fragment("? || ' (' || ? || ')'", e.name, e.employee_code), e.id}
    )
  end

  @doc "Pilihan shift aktif untuk form penugasan: `{nama, id}`."
  def shift_options do
    Enum.map(list_shifts(active_only: true), &{&1.name, &1.id})
  end
end
