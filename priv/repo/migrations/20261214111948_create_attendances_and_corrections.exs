defmodule Hris.Repo.Migrations.CreateAttendancesAndCorrections do
  use Ecto.Migration

  def change do
    create table(:attendances) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :shift_assignment_id, references(:shift_assignments, on_delete: :nilify_all)
      add :shift_id, references(:shifts, on_delete: :nilify_all)
      # Tanggal atribusi shift (awal shift, Asia/Jakarta) — lihat
      # Hris.Attendance.attendance_date_for/2. OI-04 masih TBD.
      add :attendance_date, :date, null: false
      add :check_in_at, :utc_datetime, null: false
      add :check_out_at, :utc_datetime
      add :status, :string, null: false
      add :gps_lat, :float
      add :gps_lng, :float
      add :gps_accuracy_m, :float
      add :gps_distance_m, :float
      add :gps_status, :string, null: false, default: "not_configured"
      add :gps_valid, :boolean
      add :selfie_key, :string
      add :selfie_content_type, :string
      add :corrected_by_id, references(:users, on_delete: :nilify_all)
      add :corrected_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:attendances, [:employee_id, :attendance_date],
             name: :attendances_employee_date_unique
           )

    create index(:attendances, [:attendance_date])
    create index(:attendances, [:shift_assignment_id])

    create constraint(:attendances, :attendances_status_must_be_valid,
             check: "status IN ('tepat_waktu', 'terlambat', 'dikoreksi')"
           )

    create constraint(:attendances, :attendances_gps_status_must_be_valid,
             check: "gps_status IN ('valid', 'outside', 'not_configured', 'missing')"
           )

    create constraint(:attendances, :attendances_checkout_after_checkin,
             check: "check_out_at IS NULL OR check_out_at >= check_in_at"
           )

    create constraint(:attendances, :attendances_gps_lat_range,
             check: "gps_lat IS NULL OR (gps_lat >= -90 AND gps_lat <= 90)"
           )

    create constraint(:attendances, :attendances_gps_lng_range,
             check: "gps_lng IS NULL OR (gps_lng >= -180 AND gps_lng <= 180)"
           )

    create table(:attendance_corrections) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :attendance_id, references(:attendances, on_delete: :nilify_all)
      add :attendance_date, :date, null: false
      add :requested_check_in_at, :utc_datetime, null: false
      add :requested_check_out_at, :utc_datetime
      add :reason, :string, null: false
      add :status, :string, null: false, default: "diajukan"
      add :reviewed_by_id, references(:users, on_delete: :nilify_all)
      add :reviewed_at, :utc_datetime
      add :review_note, :string
      # Snapshot nilai sebelum koreksi disetujui (audit FR-04).
      add :previous_check_in_at, :utc_datetime
      add :previous_check_out_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:attendance_corrections, [:employee_id, :attendance_date])
    create index(:attendance_corrections, [:status])

    # Satu pengajuan menunggu per karyawan per tanggal.
    create unique_index(:attendance_corrections, [:employee_id, :attendance_date],
             name: :attendance_corrections_one_pending_per_day,
             where: "status = 'diajukan'"
           )

    create constraint(:attendance_corrections, :attendance_corrections_status_must_be_valid,
             check: "status IN ('diajukan', 'disetujui', 'ditolak')"
           )

    create constraint(:attendance_corrections, :attendance_corrections_checkout_after_checkin,
             check:
               "requested_check_out_at IS NULL OR requested_check_out_at >= requested_check_in_at"
           )
  end
end
