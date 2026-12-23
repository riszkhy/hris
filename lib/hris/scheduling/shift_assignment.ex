defmodule Hris.Scheduling.ShiftAssignment do
  @moduledoc """
  Penugasan shift per karyawan per periode tanggal (FR-02).

  Model per periode tanggal (disetujui Riszkhy 14 Des 2026), bukan per
  minggu kalender, karena pola hari kerja masih TBD (OI-04). Tidak ada
  rotasi otomatis (OI-03 TBD): penugasan dibuat manual oleh HR.
  `effective_until` kosong berarti berlaku sampai diganti/ditutup.
  Mengganti shift menutup penugasan lama lalu membuat yang baru,
  supaya riwayat jadwal tetap terbaca.

  Satu karyawan tidak boleh punya dua penugasan yang periodenya
  tumpang tindih — ditegakkan di changeset (query) dan exclusion
  constraint database `shift_assignments_no_overlap`.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Hris.Repo

  schema "shift_assignments" do
    field :effective_from, :date
    field :effective_until, :date
    field :note, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :shift, Hris.Scheduling.Shift
    # Penanda segmen satu hari hasil tukar shift (FR-18 Sprint 20).
    belongs_to :swap_request, Hris.ShiftSwaps.Request

    timestamps(type: :utc_datetime)
  end

  @doc "True bila penugasan mencakup `date`."
  def covers?(%__MODULE__{} = assignment, %Date{} = date) do
    Date.compare(assignment.effective_from, date) != :gt and
      (is_nil(assignment.effective_until) or
         Date.compare(assignment.effective_until, date) != :lt)
  end

  def changeset(assignment, attrs, opts \\ []) do
    assignment
    |> cast(attrs, [:employee_id, :shift_id, :effective_from, :effective_until, :note])
    |> validate_required([:employee_id, :shift_id, :effective_from])
    |> validate_length(:note, max: 255)
    |> validate_until_not_before_from()
    |> validate_no_overlap(opts)
    |> assoc_constraint(:employee)
    |> assoc_constraint(:shift)
    |> check_constraint(:effective_until, name: :shift_assignments_until_not_before_from)
    |> exclusion_constraint(:effective_from,
      name: :shift_assignments_no_overlap,
      message: "periode penugasan tumpang tindih dengan penugasan lain karyawan ini"
    )
  end

  defp validate_until_not_before_from(changeset) do
    from = get_field(changeset, :effective_from)
    until = get_field(changeset, :effective_until)

    if from && until && Date.compare(until, from) == :lt do
      add_error(changeset, :effective_until, "tanggal selesai tidak boleh sebelum tanggal mulai")
    else
      changeset
    end
  end

  # Cek tumpang tindih di context/changeset; exclusion constraint DB
  # adalah pagar terakhir (mis. dua request bersamaan).
  defp validate_no_overlap(changeset, opts) do
    if Keyword.get(opts, :skip_overlap_check), do: changeset, else: check_overlap(changeset)
  end

  defp check_overlap(changeset) do
    employee_id = get_field(changeset, :employee_id)
    from = get_field(changeset, :effective_from)
    until = get_field(changeset, :effective_until)
    id = get_field(changeset, :id)

    if employee_id && from && changeset.valid? do
      query =
        from a in __MODULE__,
          where: a.employee_id == ^employee_id,
          where: is_nil(a.effective_until) or a.effective_until >= ^from

      query =
        if until do
          where(query, [a], a.effective_from <= ^until)
        else
          query
        end

      query = if id, do: where(query, [a], a.id != ^id), else: query

      if Repo.exists?(query) do
        add_error(
          changeset,
          :effective_from,
          "periode penugasan tumpang tindih dengan penugasan lain karyawan ini"
        )
      else
        changeset
      end
    else
      changeset
    end
  end
end
