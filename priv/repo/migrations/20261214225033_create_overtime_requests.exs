defmodule Hris.Repo.Migrations.CreateOvertimeRequests do
  use Ecto.Migration

  def up do
    # Dibutuhkan exclusion constraint tumpang tindih (employee_id WITH =).
    execute("CREATE EXTENSION IF NOT EXISTS btree_gist")

    create table(:overtime_requests) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      # Snapshot atasan saat pengajuan; kosong = tanpa atasan langsung,
      # pengajuan langsung masuk antrean HR dengan penanda.
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      add :planned_start_at, :utc_datetime, null: false
      add :planned_end_at, :utc_datetime, null: false
      add :reason, :string, null: false
      # per_jam | flat (Harian dipaksa flat di context). Angka tarif
      # masih TBD (OI-06/OI-09), dihitung Sprint 7 dari konfigurasi.
      add :rate_mode, :string, null: false, default: "per_jam"
      # biasa | libur, dipilih pengaju, diverifikasi HR (kalender
      # libur menunggu OI-04).
      add :day_type, :string, null: false, default: "biasa"
      # menunggu_atasan | menunggu_hr | disetujui | ditolak
      add :status, :string, null: false
      add :supervisor_decided_by_id, references(:users, on_delete: :nilify_all)
      add :supervisor_decided_at, :utc_datetime
      add :hr_decided_by_id, references(:users, on_delete: :nilify_all)
      add :hr_decided_at, :utc_datetime
      add :rejection_reason, :string

      timestamps(type: :utc_datetime)
    end

    create index(:overtime_requests, [:employee_id])
    create index(:overtime_requests, [:supervisor_id])
    create index(:overtime_requests, [:status])
    create index(:overtime_requests, [:planned_start_at])

    create constraint(:overtime_requests, :overtime_requests_status_must_be_valid,
             check: "status IN ('menunggu_atasan', 'menunggu_hr', 'disetujui', 'ditolak')"
           )

    create constraint(:overtime_requests, :overtime_requests_rate_mode_must_be_valid,
             check: "rate_mode IN ('per_jam', 'flat')"
           )

    create constraint(:overtime_requests, :overtime_requests_day_type_must_be_valid,
             check: "day_type IN ('biasa', 'libur')"
           )

    create constraint(:overtime_requests, :overtime_requests_end_after_start,
             check: "planned_end_at > planned_start_at"
           )

    create constraint(:overtime_requests, :overtime_requests_rejection_reason_required,
             check:
               "status <> 'ditolak' OR (rejection_reason IS NOT NULL AND btrim(rejection_reason) <> '')"
           )

    # Satu karyawan tidak boleh punya dua pengajuan lembur yang waktunya
    # tumpang tindih, kecuali yang sudah ditolak. Kolom utc_datetime
    # tersimpan sebagai timestamp UTC, jadi tsrange langsung immutable.
    execute("""
    ALTER TABLE overtime_requests
    ADD CONSTRAINT overtime_requests_no_overlap
    EXCLUDE USING gist (
      employee_id WITH =,
      tsrange(planned_start_at, planned_end_at, '[)') WITH &&
    )
    WHERE (status <> 'ditolak')
    """)
  end

  def down do
    drop table(:overtime_requests)
    # Extension btree_gist sengaja tidak di-drop: bisa dipakai objek lain.
  end
end
