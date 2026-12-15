defmodule Hris.Repo.Migrations.CreateLeaveRequestsAndBalances do
  use Ecto.Migration

  def up do
    # Dibutuhkan exclusion constraint tumpang tindih (employee_id WITH =).
    execute("CREATE EXTENSION IF NOT EXISTS btree_gist")

    create table(:leave_balances) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      add :year, :integer, null: false
      # Jatah tahunan 12 hari (BRD/SRS v0.3). Syarat selain probation
      # masih TBD (OI-10), jadi tidak ada pro-rata yang dikarang.
      add :entitlement_days, :integer, null: false, default: 12
      # Sisa tahun sebelumnya yang dibawa, maks 12 hari, hangus lewat
      # 6 bulan tahun ini (30 Juni). carryover_expires_on kosong bila
      # tidak ada bawaan.
      add :carryover_days, :integer, null: false, default: 0
      add :carryover_expires_on, :date
      add :carryover_used_days, :integer, null: false, default: 0
      add :used_days, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:leave_balances, [:employee_id, :year])

    create constraint(:leave_balances, :leave_balances_days_must_be_valid,
             check:
               "entitlement_days >= 0 AND carryover_days BETWEEN 0 AND 12 AND " <>
                 "carryover_used_days BETWEEN 0 AND carryover_days AND " <>
                 "used_days BETWEEN 0 AND entitlement_days"
           )

    create table(:leave_requests) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      # Snapshot atasan saat pengajuan; kosong = tanpa atasan langsung,
      # pengajuan langsung masuk antrean HR dengan penanda.
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      # tahunan | sakit | izin_mendadak
      add :leave_type, :string, null: false
      add :start_date, :date, null: false
      add :end_date, :date, null: false
      # Durasi hari kalender (hari kerja OI-04 masih TBD).
      add :days, :integer, null: false
      add :reason, :string, null: false
      # Lampiran surat dokter (wajib untuk sakit), kunci objek storage
      # yang sama dengan selfie (OI-13); hanya HR/pemilik yang membuka.
      add :attachment_key, :string
      add :attachment_content_type, :string
      # menunggu_atasan | menunggu_hr | disetujui | ditolak
      add :status, :string, null: false
      add :supervisor_decided_by_id, references(:users, on_delete: :nilify_all)
      add :supervisor_decided_at, :utc_datetime
      add :hr_decided_by_id, references(:users, on_delete: :nilify_all)
      add :hr_decided_at, :utc_datetime
      add :rejection_reason, :string
      # Rincian pemotongan saldo saat approval final cuti tahunan:
      # berapa hari dari bawaan, berapa dari jatah tahun berjalan.
      add :carryover_days_used, :integer, null: false, default: 0
      add :entitlement_days_used, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create index(:leave_requests, [:employee_id])
    create index(:leave_requests, [:supervisor_id])
    create index(:leave_requests, [:status])
    create index(:leave_requests, [:start_date])

    create constraint(:leave_requests, :leave_requests_type_must_be_valid,
             check: "leave_type IN ('tahunan', 'sakit', 'izin_mendadak')"
           )

    create constraint(:leave_requests, :leave_requests_status_must_be_valid,
             check: "status IN ('menunggu_atasan', 'menunggu_hr', 'disetujui', 'ditolak')"
           )

    create constraint(:leave_requests, :leave_requests_end_not_before_start,
             check: "end_date >= start_date AND days > 0"
           )

    create constraint(:leave_requests, :leave_requests_rejection_reason_required,
             check:
               "status <> 'ditolak' OR (rejection_reason IS NOT NULL AND btrim(rejection_reason) <> '')"
           )

    create constraint(:leave_requests, :leave_requests_sick_note_required,
             check: "leave_type <> 'sakit' OR attachment_key IS NOT NULL"
           )

    # Satu karyawan tidak boleh punya dua pengajuan cuti/izin yang
    # tanggalnya tumpang tindih, kecuali yang sudah ditolak.
    execute("""
    ALTER TABLE leave_requests
    ADD CONSTRAINT leave_requests_no_overlap
    EXCLUDE USING gist (
      employee_id WITH =,
      daterange(start_date, end_date, '[]') WITH &&
    )
    WHERE (status <> 'ditolak')
    """)
  end

  def down do
    drop table(:leave_requests)
    drop table(:leave_balances)
    # Extension btree_gist sengaja tidak di-drop: bisa dipakai objek lain.
  end
end
