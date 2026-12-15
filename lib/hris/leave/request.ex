defmodule Hris.Leave.Request do
  @moduledoc """
  Pengajuan cuti & izin (FR-06, SRS §4.3).

  Jenis: `tahunan` (approval atasan → HR, memotong saldo), `sakit`
  (approval atasan → HR, wajib lampiran surat dokter, tidak memotong
  saldo tahunan), `izin_mendadak` (cukup atasan; tanpa atasan langsung
  diputuskan HR dengan penanda). Status:
  `menunggu_atasan → menunggu_hr → disetujui | ditolak`; penolakan di
  tahap mana pun mengakhiri pengajuan dengan `rejection_reason` wajib.

  Durasi `days` dihitung hari kalender karena hari kerja masih TBD
  (OI-04); penghitungannya terpusat di `Hris.Leave.leave_days/2`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(menunggu_atasan menunggu_hr disetujui ditolak)
  @leave_types ~w(tahunan sakit izin_mendadak)

  schema "leave_requests" do
    field :leave_type, :string
    field :start_date, :date
    field :end_date, :date
    field :days, :integer
    field :reason, :string
    field :attachment_key, :string
    field :attachment_content_type, :string
    field :status, :string
    field :supervisor_decided_at, :utc_datetime
    field :hr_decided_at, :utc_datetime
    field :rejection_reason, :string
    field :carryover_days_used, :integer, default: 0
    field :entitlement_days_used, :integer, default: 0

    belongs_to :employee, Hris.Employees.Employee
    # Snapshot atasan saat pengajuan dibuat, sama seperti lembur.
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :supervisor_decided_by, Hris.Accounts.User
    belongs_to :hr_decided_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def leave_types, do: @leave_types

  def status_label("menunggu_atasan"), do: "Menunggu Atasan"
  def status_label("menunggu_hr"), do: "Menunggu HR"
  def status_label("disetujui"), do: "Disetujui"
  def status_label("ditolak"), do: "Ditolak"
  def status_label(other), do: other

  def leave_type_label("tahunan"), do: "Cuti tahunan"
  def leave_type_label("sakit"), do: "Cuti sakit"
  def leave_type_label("izin_mendadak"), do: "Izin mendadak"
  def leave_type_label(other), do: other

  @doc "True bila pengajuan masuk antrean HR tanpa tahap atasan (karyawan tanpa atasan langsung)."
  def without_supervisor?(%__MODULE__{supervisor_id: nil}), do: true
  def without_supervisor?(%__MODULE__{}), do: false

  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :employee_id,
      :supervisor_id,
      :leave_type,
      :start_date,
      :end_date,
      :days,
      :reason,
      :attachment_key,
      :attachment_content_type,
      :status,
      :supervisor_decided_by_id,
      :supervisor_decided_at,
      :hr_decided_by_id,
      :hr_decided_at,
      :rejection_reason,
      :carryover_days_used,
      :entitlement_days_used
    ])
    |> validate_required([
      :employee_id,
      :leave_type,
      :start_date,
      :end_date,
      :days,
      :reason,
      :status
    ])
    |> validate_length(:reason, max: 500)
    |> validate_length(:rejection_reason, max: 500)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:leave_type, @leave_types)
    |> validate_number(:days, greater_than: 0)
    |> validate_end_not_before_start()
    |> validate_sick_note()
    |> validate_rejection_reason_when_rejected()
    |> assoc_constraint(:employee)
    |> assoc_constraint(:supervisor)
    |> check_constraint(:leave_type, name: :leave_requests_type_must_be_valid)
    |> check_constraint(:status, name: :leave_requests_status_must_be_valid)
    |> check_constraint(:end_date, name: :leave_requests_end_not_before_start)
    |> check_constraint(:rejection_reason, name: :leave_requests_rejection_reason_required)
    |> check_constraint(:attachment_key, name: :leave_requests_sick_note_required)
    |> exclusion_constraint(:start_date,
      name: :leave_requests_no_overlap,
      message: "pengajuan cuti/izin tumpang tindih dengan pengajuan lain"
    )
  end

  defp validate_end_not_before_start(changeset) do
    start_date = get_field(changeset, :start_date)
    end_date = get_field(changeset, :end_date)

    if start_date && end_date && Date.compare(end_date, start_date) == :lt do
      add_error(changeset, :end_date, "tanggal selesai tidak boleh sebelum tanggal mulai")
    else
      changeset
    end
  end

  defp validate_sick_note(changeset) do
    if get_field(changeset, :leave_type) == "sakit" and
         is_nil(get_field(changeset, :attachment_key)) do
      add_error(changeset, :attachment_key, "surat dokter wajib dilampirkan untuk cuti sakit")
    else
      changeset
    end
  end

  defp validate_rejection_reason_when_rejected(changeset) do
    reason = get_field(changeset, :rejection_reason)

    if get_field(changeset, :status) == "ditolak" and
         (is_nil(reason) or String.trim(reason) == "") do
      add_error(changeset, :rejection_reason, "alasan penolakan wajib diisi")
    else
      changeset
    end
  end
end
