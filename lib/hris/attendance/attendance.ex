defmodule Hris.Attendance.Attendance do
  @moduledoc """
  Catatan absensi satu karyawan pada satu tanggal atribusi shift
  (FR-03). Timestamp disimpan UTC (`utc_datetime`); tanggal & status
  telat dihitung di zona Asia/Jakarta oleh `Hris.Attendance`.

  `status`: `tepat_waktu` | `terlambat` (dihitung dari jam shift +
  toleransi 10 menit), atau `dikoreksi` bila catatan dibuat lewat
  koreksi yang disetujui HR dan jam shift tidak diketahui. Koreksi
  atas catatan yang sudah ada mempertahankan status telat hasil
  hitung ulang dan ditandai `corrected_by_id`/`corrected_at` (audit).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(tepat_waktu terlambat dikoreksi)
  @gps_statuses ~w(valid outside not_configured missing)

  schema "attendances" do
    field :attendance_date, :date
    field :check_in_at, :utc_datetime
    field :check_out_at, :utc_datetime
    field :status, :string
    field :gps_lat, :float
    field :gps_lng, :float
    field :gps_accuracy_m, :float
    field :gps_distance_m, :float
    field :gps_status, :string, default: "not_configured"
    field :gps_valid, :boolean
    field :selfie_key, :string
    field :selfie_content_type, :string
    field :corrected_at, :utc_datetime

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :shift_assignment, Hris.Scheduling.ShiftAssignment
    belongs_to :shift, Hris.Scheduling.Shift
    belongs_to :corrected_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def gps_statuses, do: @gps_statuses

  def status_label("tepat_waktu"), do: "Tepat Waktu"
  def status_label("terlambat"), do: "Terlambat"
  def status_label("dikoreksi"), do: "Dikoreksi"
  def status_label(other), do: other

  def gps_status_label("valid"), do: "GPS valid (dalam area pabrik)"
  def gps_status_label("outside"), do: "GPS di luar area pabrik"
  def gps_status_label("not_configured"), do: "Validasi GPS belum dikonfigurasi (OI-11)"
  def gps_status_label("missing"), do: "GPS tidak tercatat"
  def gps_status_label(other), do: other

  def changeset(attendance, attrs) do
    attendance
    |> cast(attrs, [
      :employee_id,
      :shift_assignment_id,
      :shift_id,
      :attendance_date,
      :check_in_at,
      :check_out_at,
      :status,
      :gps_lat,
      :gps_lng,
      :gps_accuracy_m,
      :gps_distance_m,
      :gps_status,
      :gps_valid,
      :selfie_key,
      :selfie_content_type,
      :corrected_by_id,
      :corrected_at
    ])
    |> validate_required([:employee_id, :attendance_date, :check_in_at, :status, :gps_status])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:gps_status, @gps_statuses)
    |> validate_number(:gps_lat, greater_than_or_equal_to: -90, less_than_or_equal_to: 90)
    |> validate_number(:gps_lng, greater_than_or_equal_to: -180, less_than_or_equal_to: 180)
    |> validate_checkout_not_before_checkin()
    |> unique_constraint([:employee_id, :attendance_date],
      name: :attendances_employee_date_unique,
      message: "sudah check-in untuk tanggal shift ini"
    )
    |> assoc_constraint(:employee)
    |> assoc_constraint(:shift_assignment)
    |> assoc_constraint(:shift)
    |> check_constraint(:status, name: :attendances_status_must_be_valid)
    |> check_constraint(:gps_status, name: :attendances_gps_status_must_be_valid)
    |> check_constraint(:check_out_at, name: :attendances_checkout_after_checkin)
  end

  defp validate_checkout_not_before_checkin(changeset) do
    check_in = get_field(changeset, :check_in_at)
    check_out = get_field(changeset, :check_out_at)

    if check_in && check_out && DateTime.compare(check_out, check_in) == :lt do
      add_error(changeset, :check_out_at, "check-out tidak boleh sebelum check-in")
    else
      changeset
    end
  end
end
