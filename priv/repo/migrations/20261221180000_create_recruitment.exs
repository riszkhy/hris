defmodule Hris.Repo.Migrations.CreateRecruitment do
  @moduledoc """
  Sprint 14 (FR-12 rekrutmen, disetujui Riszkhy 21 Des 2026;
  OI-24 halaman publik pelamar daftar sendiri, OI-26 pipeline
  Lamar -> Screening -> Interview -> Tes -> Offer -> Diterima,
  default usulan OI-25 sumber, OI-27 nominal offer khusus
  recruitment.manage, OI-28 retensi tombstone tanpa hapus otomatis):

  - `job_openings`, `applicants`, `applications` (partial unique satu
    lamaran aktif per pelamar per lowongan; unique konversi sekali),
    `application_stage_history`, `interviews`, `application_tests`,
    `job_offers` (partial unique satu offer diajukan per lamaran),
    `recruitment_access_logs` (audit akses CV + hapus pelamar),
    `applicant_email_deliveries` (email konfirmasi pelamar, jujur
    tertunda bila mailer belum aktif).
  - Notifikasi: event type rekrutmen + kategori `rekrutmen` masuk
    check constraint (baris lama tetap valid).
  - Sisipkan permission `recruitment.view`/`recruitment.manage` ke
    role `hr`/`system_admin` live (pola Sprint 11/13).

  Rollback menghapus permission, mengembalikan check constraint
  notifikasi lama, dan men-drop tabel; berkas CV di object storage
  tidak disentuh migrasi.
  """
  use Ecto.Migration

  @old_event_types ~w(
    overtime_pending_supervisor overtime_pending_hr
    overtime_approved_supervisor overtime_rejected_supervisor
    overtime_approved_hr overtime_rejected_hr
    leave_pending_supervisor leave_pending_hr
    leave_approved_supervisor leave_rejected_supervisor
    leave_approved_hr leave_rejected_hr
    correction_submitted correction_approved correction_rejected
    payslip_published payroll_cutoff
    contract_expiring probation_expiring document_expiring
    carryover_expiring carryover_expiring_summary
    daily21_alert queue_reminder
  )

  @new_event_types ~w(
    recruitment_application_created recruitment_stage_changed
    recruitment_interview_scheduled recruitment_interview_note
    recruitment_offer_decided recruitment_converted
  )

  def up do
    create table(:job_openings) do
      add :title, :string, null: false
      add :department_id, references(:departments, on_delete: :restrict)
      add :position_id, references(:positions, on_delete: :restrict)
      add :headcount, :integer, null: false, default: 1
      add :employment_status, :string, null: false, default: "tetap"
      add :description, :text
      add :qualifications, :text
      add :opens_on, :date
      add :closes_on, :date
      add :status, :string, null: false, default: "draf"
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :published_at, :utc_datetime
      add :closed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:job_openings, [:status, :opens_on, :closes_on])

    create constraint(:job_openings, :job_openings_status_must_be_valid,
             check: "status IN ('draf', 'dibuka', 'ditutup', 'selesai')"
           )

    create constraint(:job_openings, :job_openings_employment_status_must_be_valid,
             check: "employment_status IN ('tetap', 'kontrak', 'harian')"
           )

    create constraint(:job_openings, :job_openings_headcount_positive, check: "headcount >= 1")

    create constraint(:job_openings, :job_openings_date_range_valid,
             check: "opens_on IS NULL OR closes_on IS NULL OR closes_on >= opens_on"
           )

    create table(:applicants) do
      add :name, :string, null: false
      add :email, :string, null: false
      add :phone, :string
      add :note, :text
      add :deleted_at, :utc_datetime
      add :deleted_by_id, references(:users, on_delete: :nilify_all)
      add :delete_reason, :string

      timestamps(type: :utc_datetime)
    end

    # Identitas pelamar = email ternormalisasi; sesudah tombstone
    # email dikosongkan/hash sehingga orang yang sama bisa melamar
    # lagi sebagai pelamar baru.
    create unique_index(:applicants, [:email],
             where: "deleted_at IS NULL",
             name: :applicants_email_unique_active
           )

    create constraint(:applicants, :applicants_delete_needs_reason,
             check:
               "deleted_at IS NULL OR (delete_reason IS NOT NULL AND btrim(delete_reason) <> '')"
           )

    create table(:applications) do
      add :applicant_id, references(:applicants, on_delete: :restrict), null: false
      add :job_opening_id, references(:job_openings, on_delete: :restrict), null: false
      add :stage, :string, null: false, default: "lamar"
      add :source, :string, null: false
      add :cover_note, :text
      add :cv_storage_key, :string
      add :cv_original_filename, :string
      add :cv_content_type, :string
      add :cv_byte_size, :integer
      add :consent_at, :utc_datetime
      add :consent_text_version, :string
      add :consent_source, :string
      add :consent_by_id, references(:users, on_delete: :nilify_all)
      add :rejection_category, :string
      add :rejection_note, :text
      add :converted_employee_id, references(:employees, on_delete: :nilify_all)
      add :converted_at, :utc_datetime
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:applications, [:job_opening_id, :stage])
    create index(:applications, [:applicant_id, :inserted_at])

    create unique_index(:applications, [:applicant_id, :job_opening_id],
             where: "stage <> 'ditolak'",
             name: :applications_one_active_per_applicant_opening
           )

    create unique_index(:applications, [:converted_employee_id],
             where: "converted_employee_id IS NOT NULL",
             name: :applications_converted_employee_unique
           )

    create unique_index(:applications, [:cv_storage_key],
             where: "cv_storage_key IS NOT NULL",
             name: :applications_cv_storage_key_unique
           )

    create constraint(:applications, :applications_stage_must_be_valid,
             check:
               "stage IN ('lamar', 'screening', 'interview', 'tes', 'offer', 'diterima', 'ditolak')"
           )

    create constraint(:applications, :applications_source_must_be_valid,
             check:
               "source IN ('halaman_publik', 'referensi_karyawan', 'walk_in', 'portal_lowongan', 'media_sosial', 'lainnya')"
           )

    create constraint(:applications, :applications_rejection_category_must_be_valid,
             check:
               "rejection_category IS NULL OR rejection_category IN " <>
                 "('tidak_memenuhi_kualifikasi', 'pengalaman_kurang', 'gaji_tidak_sesuai', " <>
                 "'tidak_hadir', 'mengundurkan_diri', 'posisi_terisi', 'spam', 'lainnya')"
           )

    create table(:application_stage_history) do
      add :application_id, references(:applications, on_delete: :delete_all), null: false
      add :from_stage, :string
      add :to_stage, :string, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :note, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:application_stage_history, [:application_id, :inserted_at])

    create table(:interviews) do
      add :application_id, references(:applications, on_delete: :delete_all), null: false
      add :interviewer_id, references(:users, on_delete: :nilify_all), null: false
      add :scheduled_at, :utc_datetime, null: false
      add :place, :string
      add :status, :string, null: false, default: "terjadwal"
      add :note, :text
      add :recommendation, :string
      add :submitted_at, :utc_datetime
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:interviews, [:application_id, :scheduled_at])
    create index(:interviews, [:interviewer_id, :scheduled_at])

    create constraint(:interviews, :interviews_status_must_be_valid,
             check: "status IN ('terjadwal', 'selesai', 'batal')"
           )

    create constraint(:interviews, :interviews_recommendation_must_be_valid,
             check:
               "recommendation IS NULL OR recommendation IN ('lanjut', 'ragu', 'tidak_lanjut')"
           )

    create table(:application_tests) do
      add :application_id, references(:applications, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :score, :integer
      add :result_note, :text
      add :recorded_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:application_tests, [:application_id, :inserted_at])

    create constraint(:application_tests, :application_tests_score_range,
             check: "score IS NULL OR (score >= 0 AND score <= 100)"
           )

    create table(:job_offers) do
      add :application_id, references(:applications, on_delete: :delete_all), null: false
      add :department_id, references(:departments, on_delete: :restrict)
      add :position_id, references(:positions, on_delete: :restrict)
      add :employment_status, :string, null: false, default: "tetap"
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      add :start_on, :date
      add :valid_until, :date
      # Nominal sensitif setara gaji: hanya recruitment.manage yang
      # boleh melihat (query view tidak memilih kolom ini).
      add :offered_salary, :bigint
      add :note, :text
      add :status, :string, null: false, default: "diajukan"
      add :decided_at, :utc_datetime
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:job_offers, [:application_id, :inserted_at])

    create unique_index(:job_offers, [:application_id],
             where: "status = 'diajukan'",
             name: :job_offers_one_pending_per_application
           )

    create constraint(:job_offers, :job_offers_status_must_be_valid,
             check: "status IN ('diajukan', 'diterima', 'ditolak', 'kedaluwarsa', 'digantikan')"
           )

    create constraint(:job_offers, :job_offers_employment_status_must_be_valid,
             check: "employment_status IN ('tetap', 'kontrak', 'harian')"
           )

    create constraint(:job_offers, :job_offers_salary_positive,
             check: "offered_salary IS NULL OR offered_salary > 0"
           )

    create table(:recruitment_access_logs) do
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :application_id, references(:applications, on_delete: :nilify_all)
      add :applicant_id, references(:applicants, on_delete: :nilify_all)
      add :applicant_name, :string
      add :job_title, :string
      add :action, :string, null: false
      add :reason, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:recruitment_access_logs, [:inserted_at])

    create constraint(:recruitment_access_logs, :recruitment_access_logs_action_must_be_valid,
             check: "action IN ('lihat_cv', 'unduh_cv', 'hapus_pelamar')"
           )

    create table(:applicant_email_deliveries) do
      add :application_id, references(:applications, on_delete: :delete_all), null: false
      add :email, :string, null: false
      add :status, :string, null: false, default: "menunggu"
      add :attempts, :integer, null: false, default: 0
      add :last_error, :text
      add :sent_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:applicant_email_deliveries, [:status, :inserted_at])

    create constraint(
             :applicant_email_deliveries,
             :applicant_email_deliveries_status_must_be_valid,
             check:
               "status IN ('menunggu', 'terkirim', 'gagal', 'tertunda_prasyarat', 'dilewati_basi')"
           )

    # Notifikasi: event type + kategori rekrutmen.
    event_types_sql =
      Enum.map_join(@old_event_types ++ @new_event_types, ", ", &"'#{&1}'")

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{event_types_sql}))
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_category_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen'))
    """)

    execute(
      "ALTER TABLE notification_preferences DROP CONSTRAINT notification_preferences_category_must_be_valid"
    )

    execute("""
    ALTER TABLE notification_preferences ADD CONSTRAINT notification_preferences_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen'))
    """)

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('recruitment.view'), ('recruitment.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('recruitment.view', 'recruitment.manage')
    """)

    old_event_types_sql = Enum.map_join(@old_event_types, ", ", &"'#{&1}'")

    execute(
      "ALTER TABLE notification_preferences DROP CONSTRAINT notification_preferences_category_must_be_valid"
    )

    execute("""
    ALTER TABLE notification_preferences ADD CONSTRAINT notification_preferences_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem'))
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_category_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem'))
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{old_event_types_sql}))
    """)

    drop table(:applicant_email_deliveries)
    drop table(:recruitment_access_logs)
    drop table(:job_offers)
    drop table(:application_tests)
    drop table(:interviews)
    drop table(:application_stage_history)
    drop table(:applications)
    drop table(:applicants)
    drop table(:job_openings)
  end
end
