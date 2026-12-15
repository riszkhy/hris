defmodule Hris.Attendance.Correction do
  @moduledoc """
  Pengajuan koreksi absensi (FR-04): karyawan yang lupa/tidak
  check-in mengajukan tanggal, jam check-in/out yang benar, dan
  alasan. HR menyetujui (absensi diubah/dibuat, audit tercatat) atau
  menolak dengan alasan. Status: `diajukan` → `disetujui`/`ditolak`.
  Lupa check-in tidak pernah otomatis menjadi alpha.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(diajukan disetujui ditolak)

  schema "attendance_corrections" do
    field :attendance_date, :date
    field :requested_check_in_at, :utc_datetime
    field :requested_check_out_at, :utc_datetime
    field :reason, :string
    field :status, :string, default: "diajukan"
    field :reviewed_at, :utc_datetime
    field :review_note, :string
    field :previous_check_in_at, :utc_datetime
    field :previous_check_out_at, :utc_datetime

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :attendance, Hris.Attendance.Attendance
    belongs_to :reviewed_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("diajukan"), do: "Menunggu HR"
  def status_label("disetujui"), do: "Disetujui"
  def status_label("ditolak"), do: "Ditolak"
  def status_label(other), do: other

  def changeset(correction, attrs) do
    correction
    |> cast(attrs, [
      :employee_id,
      :attendance_id,
      :attendance_date,
      :requested_check_in_at,
      :requested_check_out_at,
      :reason,
      :status,
      :reviewed_by_id,
      :reviewed_at,
      :review_note,
      :previous_check_in_at,
      :previous_check_out_at
    ])
    |> validate_required([
      :employee_id,
      :attendance_date,
      :requested_check_in_at,
      :reason,
      :status
    ])
    |> validate_length(:reason, min: 3, max: 500)
    |> validate_length(:review_note, max: 500)
    |> validate_inclusion(:status, @statuses)
    |> validate_checkout_not_before_checkin()
    |> unique_constraint([:employee_id, :attendance_date],
      name: :attendance_corrections_one_pending_per_day,
      message: "sudah ada pengajuan koreksi yang menunggu untuk tanggal ini"
    )
    |> assoc_constraint(:employee)
    |> assoc_constraint(:attendance)
    |> check_constraint(:status, name: :attendance_corrections_status_must_be_valid)
    |> check_constraint(:requested_check_out_at,
      name: :attendance_corrections_checkout_after_checkin
    )
  end

  defp validate_checkout_not_before_checkin(changeset) do
    check_in = get_field(changeset, :requested_check_in_at)
    check_out = get_field(changeset, :requested_check_out_at)

    if check_in && check_out && DateTime.compare(check_out, check_in) == :lt do
      add_error(changeset, :requested_check_out_at, "jam check-out tidak boleh sebelum check-in")
    else
      changeset
    end
  end
end
