defmodule Hris.Repo.Migrations.CreateTraining do
  @moduledoc """
  Sprint 16 (FR-14 pelatihan, disetujui Riszkhy 21 Des 2026 termasuk
  semua default usulan: OI-31 pelatihan wajib + panel kepatuhan,
  kategori tetap 6, sertifikat unggah berkas penyelenggara masuk
  dokumen karyawan FR-11, nilai opsional 0-100, pengingat H-3/H-1,
  atasan menerima kabar pendaftaran/pembatalan + ringkasan bawahan
  belum patuh, biaya opsional hanya HR, export
  `reports.export` + `training.view`):

  - `training_catalogs` (kategori tetap, penyelenggara
    internal/eksternal, bersertifikat + masa berlaku bulan, penanda
    wajib, aktif/nonaktif; tanpa seed katalog karangan),
    `training_mandatory_departments`/`training_mandatory_positions`
    (cakupan wajib; kosong = semua karyawan aktif),
    `training_sessions` (jadwal UTC ditampilkan Jakarta, kapasitas
    wajib, biaya opsional, status terjadwal/berjalan/selesai/
    dibatalkan beralasan), `training_participants` (terdaftar/
    daftar tunggu berurutan/batal beralasan, kehadiran, nilai,
    penyelesaian, tautan dokumen sertifikat; partial unique satu
    baris aktif per sesi+karyawan),
    `training_participant_history` (riwayat perubahan beralasan).
  - Notifikasi: event type pelatihan + kategori `pelatihan` masuk
    check constraint (baris lama tetap valid).
  - Sisipkan permission `training.view`/`training.manage` ke role
    `hr`/`system_admin` live (pola Sprint 11/13/14/15;
    seed_builtin tidak menyentuh role lama). Permission 29 -> 31.

  Rollback menghapus permission, notifikasi/preferensi kategori
  pelatihan, mengembalikan check constraint notifikasi lama, dan
  men-drop tabel pelatihan.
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
    recruitment_application_created recruitment_stage_changed
    recruitment_interview_scheduled recruitment_interview_note
    recruitment_offer_decided recruitment_converted
    appraisal_cycle_opened appraisal_participant_added
    appraisal_goals_submitted appraisal_goals_decided
    appraisal_goals_reopened appraisal_self_submitted
    appraisal_supervisor_submitted appraisal_returned_to_supervisor
    appraisal_rater_replaced appraisal_published appraisal_reopened
    appraisal_deadline_reminder appraisal_late_filling appraisal_not_rated
    appraisal_cycle_closed
  )

  @new_event_types ~w(
    training_registered training_waitlisted training_promoted
    training_registration_cancelled training_session_changed
    training_session_cancelled training_session_reminder
    training_completion_recorded training_certificate_archived
    training_compliance_summary
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan')"

  def up do
    create table(:training_catalogs) do
      add :title, :string, null: false
      add :category, :string, null: false
      add :provider_kind, :string, null: false
      add :provider_name, :string
      add :description, :text
      add :has_certificate, :boolean, null: false, default: false
      add :certificate_validity_months, :integer
      add :is_mandatory, :boolean, null: false, default: false
      add :active, :boolean, null: false, default: true
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create constraint(:training_catalogs, :training_catalogs_category_valid,
             check:
               "category IN ('keselamatan_k3', 'teknis_produksi', 'kualitas', 'kepemimpinan', 'administrasi', 'lainnya')"
           )

    create constraint(:training_catalogs, :training_catalogs_provider_kind_valid,
             check: "provider_kind IN ('internal', 'eksternal')"
           )

    create constraint(:training_catalogs, :training_catalogs_provider_name_valid,
             check:
               "(provider_kind = 'eksternal' AND provider_name IS NOT NULL AND btrim(provider_name) <> '') OR (provider_kind = 'internal' AND provider_name IS NULL)"
           )

    create constraint(:training_catalogs, :training_catalogs_validity_positive,
             check: "certificate_validity_months IS NULL OR certificate_validity_months > 0"
           )

    create index(:training_catalogs, [:active, :category])
    create index(:training_catalogs, [:is_mandatory, :active])

    create table(:training_mandatory_departments) do
      add :catalog_id, references(:training_catalogs, on_delete: :delete_all), null: false
      add :department_id, references(:departments, on_delete: :restrict), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:training_mandatory_departments, [:catalog_id, :department_id],
             name: :training_mandatory_departments_pair_unique
           )

    create index(:training_mandatory_departments, [:department_id])

    create table(:training_mandatory_positions) do
      add :catalog_id, references(:training_catalogs, on_delete: :delete_all), null: false
      add :position_id, references(:positions, on_delete: :restrict), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:training_mandatory_positions, [:catalog_id, :position_id],
             name: :training_mandatory_positions_pair_unique
           )

    create index(:training_mandatory_positions, [:position_id])

    create table(:training_sessions) do
      add :catalog_id, references(:training_catalogs, on_delete: :restrict), null: false
      add :starts_at, :utc_datetime, null: false
      add :ends_at, :utc_datetime, null: false
      add :location, :string, null: false
      add :trainer_employee_id, references(:employees, on_delete: :nilify_all)
      add :trainer_name, :string
      add :capacity, :integer, null: false
      add :cost_per_participant, :bigint
      add :total_cost, :bigint
      add :status, :string, null: false, default: "terjadwal"
      add :cancelled_reason, :text
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_at, :utc_datetime
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create constraint(:training_sessions, :training_sessions_ends_after_starts,
             check: "ends_at > starts_at"
           )

    create constraint(:training_sessions, :training_sessions_capacity_positive,
             check: "capacity > 0"
           )

    create constraint(:training_sessions, :training_sessions_costs_non_negative,
             check:
               "(cost_per_participant IS NULL OR cost_per_participant >= 0) AND (total_cost IS NULL OR total_cost >= 0)"
           )

    create constraint(:training_sessions, :training_sessions_status_valid,
             check: "status IN ('terjadwal', 'berjalan', 'selesai', 'dibatalkan')"
           )

    create constraint(:training_sessions, :training_sessions_cancelled_needs_reason,
             check:
               "status <> 'dibatalkan' OR (cancelled_reason IS NOT NULL AND btrim(cancelled_reason) <> '' AND cancelled_at IS NOT NULL)"
           )

    create index(:training_sessions, [:catalog_id, :starts_at])
    create index(:training_sessions, [:status, :starts_at])

    create table(:training_participants) do
      add :session_id, references(:training_sessions, on_delete: :restrict), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :status, :string, null: false
      add :registered_by_id, references(:users, on_delete: :nilify_all)
      add :registered_at, :utc_datetime, null: false
      add :waitlist_position, :integer
      add :conflict_note, :text
      add :note, :text
      add :attendance, :string
      add :score, :integer
      add :completion, :string
      add :completion_reason, :text
      add :certificate_document_id, references(:employee_documents, on_delete: :nilify_all)
      add :cancelled_reason, :text
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create constraint(:training_participants, :training_participants_status_valid,
             check:
               "status IN ('daftar_tunggu', 'terdaftar', 'hadir', 'tidak_hadir', 'selesai', 'tidak_selesai', 'batal', 'dibatalkan_sesi')"
           )

    create constraint(:training_participants, :training_participants_attendance_valid,
             check: "attendance IS NULL OR attendance IN ('hadir', 'tidak_hadir')"
           )

    create constraint(:training_participants, :training_participants_completion_valid,
             check: "completion IS NULL OR completion IN ('selesai', 'tidak_selesai')"
           )

    create constraint(:training_participants, :training_participants_score_range,
             check: "score IS NULL OR (score >= 0 AND score <= 100)"
           )

    create constraint(:training_participants, :training_participants_completion_needs_attendance,
             check: "completion IS NULL OR attendance = 'hadir'"
           )

    create constraint(:training_participants, :training_participants_score_needs_attendance,
             check: "score IS NULL OR attendance = 'hadir'"
           )

    create constraint(:training_participants, :training_participants_cancelled_needs_reason,
             check:
               "status NOT IN ('batal', 'dibatalkan_sesi') OR (cancelled_reason IS NOT NULL AND btrim(cancelled_reason) <> '' AND cancelled_at IS NOT NULL)"
           )

    create unique_index(:training_participants, [:session_id, :employee_id],
             where: "status NOT IN ('batal', 'dibatalkan_sesi')",
             name: :training_participants_one_active_per_session
           )

    create index(:training_participants, [:employee_id])
    create index(:training_participants, [:session_id, :status])
    create index(:training_participants, [:certificate_document_id])

    create table(:training_participant_history) do
      add :participant_id, references(:training_participants, on_delete: :delete_all), null: false

      add :action, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :detail, :text
      add :reason, :text
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:training_participant_history, [:participant_id, :inserted_at])

    # Notifikasi: event type + kategori pelatihan.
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
    CHECK (category IN #{@new_categories})
    """)

    execute(
      "ALTER TABLE notification_preferences DROP CONSTRAINT notification_preferences_category_must_be_valid"
    )

    execute("""
    ALTER TABLE notification_preferences ADD CONSTRAINT notification_preferences_category_must_be_valid
    CHECK (category IN #{@new_categories})
    """)

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('training.view'), ('training.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('training.view', 'training.manage')
    """)

    drop table(:training_participant_history)
    drop table(:training_participants)
    drop table(:training_sessions)
    drop table(:training_mandatory_positions)
    drop table(:training_mandatory_departments)
    drop table(:training_catalogs)

    execute("DELETE FROM notifications WHERE category = 'pelatihan'")
    execute("DELETE FROM notification_preferences WHERE category = 'pelatihan'")

    old_event_types_sql = Enum.map_join(@old_event_types, ", ", &"'#{&1}'")

    execute(
      "ALTER TABLE notification_preferences DROP CONSTRAINT notification_preferences_category_must_be_valid"
    )

    execute("""
    ALTER TABLE notification_preferences ADD CONSTRAINT notification_preferences_category_must_be_valid
    CHECK (category IN #{@old_categories})
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_category_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_category_must_be_valid
    CHECK (category IN #{@old_categories})
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{old_event_types_sql}))
    """)
  end
end
