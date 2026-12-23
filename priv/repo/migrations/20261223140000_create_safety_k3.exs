defmodule Hris.Repo.Migrations.CreateSafetyK3 do
  @moduledoc """
  Sprint 21 (FR-19 K3 insiden, disetujui Riszkhy 23 Des 2026
  termasuk semua default usulan spesifikasi Sprint 21 OI-59..OI-66:
  pelapor anonim terhadap atasan tercatat sistem, kabar langsung,
  eskalasi semua k3.view, target triase 1x24 jam + tenggat
  investigasi 7/14 hari, bagian tubuh kategori kasar, hari kerja
  hilang manual HR, tanpa role ahli K3 bawaan, statistik hanya
  HR/atasan):

  - `k3_reports`: laporan insiden/near-miss/kondisi/tindakan tidak
    aman, alur baru -> triase -> investigasi -> tindakan_korektif
    -> verifikasi -> ditutup (+ ditolak/duplikat beralasan),
    keparahan triase, penanda lapor eksternal (tanpa tenggat hukum
    karangan), snapshot shift, klasifikasi ulang tercatat.
  - `k3_report_victims`: korban kategori kasar saja, TANPA
    diagnosis/rekam medis.
  - `k3_report_people`: saksi/terlibat/penolong.
  - `k3_investigations`: kronologi, akar masalah kategori + utama,
    faktor penyumbang, kesimpulan, perlu pelatihan ulang.
  - `k3_corrective_actions`: CAPA penanggung jawab + tenggat +
    bukti + verifikasi pihak bukan pelaksana.
  - `k3_attachments` + `k3_attachment_access_logs`: foto/dokumen
    IS3 private jalur FR-11, akses teraudit.
  - `k3_history`: riwayat status/klasifikasi/CAPA.
  - `k3_training_recommendations`: usulan pelatihan ulang K3,
    tidak otomatis mendaftarkan peserta (OI-32 tetap).
  - `k3_severity_definitions`: definisi keparahan teks konfigurasi
    HR; bawaan hanya label + contoh berlabel contoh, sistem tidak
    mengarang definisi medis.
  - Notifikasi kategori `k3` + event type baru.
  - Permission `k3.report` ke semua role bawaan,
    `k3.view`/`k3.manage` ke HR + System Admin live (pola Sprint
    11-20). Permission 38 -> 41. Role custom tidak berubah.

  Rollback membuang tabel baru, permission, dan notifikasi kategori
  k3 tanpa menyentuh data modul lain.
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
    training_registered training_waitlisted training_promoted
    training_registration_cancelled training_session_changed
    training_session_cancelled training_session_reminder
    training_completion_recorded training_certificate_archived
    training_compliance_summary
    onboarding_started onboarding_start_failed
    onboarding_task_completed onboarding_task_skipped
    onboarding_task_reopened onboarding_auto_task_completed
    onboarding_completed onboarding_cancelled onboarding_reopened
    onboarding_task_reminder onboarding_overdue_summary
    offboarding_started offboarding_task_completed
    offboarding_task_skipped offboarding_task_reopened
    offboarding_auto_task_completed offboarding_completed
    offboarding_cancelled offboarding_reopened
    offboarding_task_reminder offboarding_overdue_summary
    offboarding_account_deactivated offboarding_employee_deactivated
    shift_swap_requested shift_swap_offer_claimed
    shift_swap_counterpart_approved shift_swap_counterpart_rejected
    shift_swap_pending_approval shift_swap_approved
    shift_swap_rejected shift_swap_cancelled shift_swap_expired
    shift_swap_reminder
  )

  @new_event_types ~w(
    k3_report_created k3_escalation k3_report_triaged
    k3_report_closed k3_report_rejected k3_capa_assigned
    k3_capa_verification_rejected k3_reminder
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding', 'tukar_shift')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding', 'tukar_shift', 'k3')"

  @kinds "'insiden_cedera', 'insiden_kerusakan', 'near_miss', 'kondisi_tidak_aman', 'tindakan_tidak_aman'"
  @statuses "'baru', 'triase', 'investigasi', 'tindakan_korektif', 'verifikasi', 'ditutup', 'ditolak'"
  @severities "'ringan', 'sedang', 'berat', 'fatal', 'potensial_ringan', 'potensial_berat'"

  def up do
    create table(:k3_reports) do
      add :kind, :string, null: false
      add :status, :string, null: false, default: "baru"
      add :severity, :string
      add :occurred_at, :utc_datetime, null: false
      add :area, :string, null: false
      add :department_id, references(:departments, on_delete: :nilify_all)
      add :description, :text, null: false
      add :has_victim, :boolean, null: false, default: false

      # Pelapor tercatat sistem, anonim terhadap atasan (OI-59).
      add :reporter_user_id, references(:users, on_delete: :nilify_all)
      add :reporter_employee_id, references(:employees, on_delete: :nilify_all)
      add :field_reporter_name, :string
      add :shift_name, :string

      add :classification_changed_from, :string
      add :classification_changed_by_id, references(:users, on_delete: :nilify_all)
      add :classification_change_reason, :text

      add :triaged_at, :utc_datetime
      add :triaged_by_id, references(:users, on_delete: :nilify_all)
      add :investigator_user_id, references(:users, on_delete: :nilify_all)
      add :investigation_due_on, :date
      add :fast_track_reason, :text

      # Penanda pelaporan eksternal (BPJS/Disnaker): status diisi HR,
      # sistem tidak menyatakan tenggat hukum.
      add :external_report_status, :string, null: false, default: "tidak_perlu"
      add :external_flagged_at, :utc_datetime
      add :external_reported_on, :date
      add :external_note, :text

      add :duplicate_of_id, references(:k3_reports, on_delete: :nilify_all)
      add :rejection_reason, :text
      add :no_action_statement, :text
      add :closed_at, :utc_datetime
      add :closed_by_id, references(:users, on_delete: :nilify_all)
      add :reopened_at, :utc_datetime
      add :reopened_by_id, references(:users, on_delete: :nilify_all)
      add :reopen_reason, :text

      timestamps(type: :utc_datetime)
    end

    create index(:k3_reports, [:status, :occurred_at])
    create index(:k3_reports, [:kind, :occurred_at])
    create index(:k3_reports, [:department_id, :status])
    create index(:k3_reports, [:reporter_user_id, :inserted_at])
    create index(:k3_reports, [:severity, :status])
    create index(:k3_reports, [:external_report_status, :external_flagged_at])

    create constraint(:k3_reports, :k3_reports_kind_valid, check: "kind IN (#{@kinds})")
    create constraint(:k3_reports, :k3_reports_status_valid, check: "status IN (#{@statuses})")

    create constraint(:k3_reports, :k3_reports_severity_valid,
             check: "severity IS NULL OR severity IN (#{@severities})"
           )

    create constraint(:k3_reports, :k3_reports_external_valid,
             check: "external_report_status IN ('tidak_perlu', 'perlu_belum', 'sudah')"
           )

    create constraint(:k3_reports, :k3_reports_duplicate_not_self,
             check: "duplicate_of_id IS NULL OR duplicate_of_id <> id"
           )

    create table(:k3_report_victims) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :nilify_all)
      add :external_name, :string
      add :external_note, :string
      # Kategori kasar saja (OI-63); diagnosis tidak pernah dicatat.
      add :body_part, :string
      add :first_action, :string
      add :lost_workdays, :integer
      add :return_status, :string, null: false, default: "belum_kembali"

      timestamps(type: :utc_datetime)
    end

    create index(:k3_report_victims, [:report_id])
    create index(:k3_report_victims, [:employee_id])

    create constraint(:k3_report_victims, :k3_victims_identity_present,
             check: "employee_id IS NOT NULL OR external_name IS NOT NULL"
           )

    create constraint(:k3_report_victims, :k3_victims_body_part_valid,
             check:
               "body_part IS NULL OR body_part IN ('kepala', 'mata', 'tangan_lengan', 'kaki', 'badan', 'lainnya')"
           )

    create constraint(:k3_report_victims, :k3_victims_first_action_valid,
             check:
               "first_action IS NULL OR first_action IN ('p3k', 'rujuk_rs', 'pulang', 'lainnya')"
           )

    create constraint(:k3_report_victims, :k3_victims_return_valid,
             check: "return_status IN ('belum_kembali', 'kembali_terbatas', 'kembali_penuh')"
           )

    create constraint(:k3_report_victims, :k3_victims_lost_workdays_valid,
             check: "lost_workdays IS NULL OR lost_workdays >= 0"
           )

    create table(:k3_report_people) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :nilify_all)
      add :name, :string
      add :role, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:k3_report_people, [:report_id])

    create constraint(:k3_report_people, :k3_people_role_valid,
             check: "role IN ('saksi', 'terlibat', 'penolong')"
           )

    create constraint(:k3_report_people, :k3_people_identity_present,
             check: "employee_id IS NOT NULL OR name IS NOT NULL"
           )

    create table(:k3_investigations) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :investigator_user_id, references(:users, on_delete: :nilify_all)
      add :chronology, :text
      add :root_causes, {:array, :string}, null: false, default: []
      add :primary_root_cause, :string
      add :contributing_factors, :text
      add :conclusion, :text
      add :needs_retraining, :boolean, null: false, default: false
      add :completed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:k3_investigations, [:report_id])

    create constraint(:k3_investigations, :k3_investigations_primary_valid,
             check:
               "primary_root_cause IS NULL OR primary_root_cause IN " <>
                 "('manusia', 'mesin_alat', 'material', 'metode_prosedur', 'lingkungan_area', 'manajemen_sistem', 'belum_diketahui')"
           )

    create table(:k3_corrective_actions) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :description, :text, null: false
      add :kind, :string, null: false, default: "korektif"
      add :assignee_user_id, references(:users, on_delete: :nilify_all)
      add :assignee_employee_id, references(:employees, on_delete: :nilify_all)
      add :assignee_label, :string
      add :due_on, :date, null: false
      add :status, :string, null: false, default: "terbuka"
      add :evidence_note, :text
      add :completed_at, :utc_datetime
      add :completed_by_id, references(:users, on_delete: :nilify_all)
      add :verified_at, :utc_datetime
      add :verified_by_id, references(:users, on_delete: :nilify_all)
      add :verification_rejection_reason, :text
      add :cancelled_at, :utc_datetime
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancellation_reason, :text

      timestamps(type: :utc_datetime)
    end

    create index(:k3_corrective_actions, [:report_id, :status])
    create index(:k3_corrective_actions, [:status, :due_on])
    create index(:k3_corrective_actions, [:assignee_user_id, :status])
    create index(:k3_corrective_actions, [:assignee_employee_id, :status])

    create constraint(:k3_corrective_actions, :k3_capa_kind_valid,
             check: "kind IN ('korektif', 'preventif')"
           )

    create constraint(:k3_corrective_actions, :k3_capa_status_valid,
             check:
               "status IN ('terbuka', 'selesai_menunggu_verifikasi', 'terverifikasi', 'dibatalkan')"
           )

    create constraint(:k3_corrective_actions, :k3_capa_assignee_present,
             check:
               "assignee_user_id IS NOT NULL OR assignee_employee_id IS NOT NULL OR assignee_label IS NOT NULL"
           )

    create table(:k3_attachments) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :corrective_action_id, references(:k3_corrective_actions, on_delete: :nilify_all)
      add :context, :string, null: false, default: "laporan"
      add :storage_key, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :original_filename, :string
      add :uploaded_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:k3_attachments, [:storage_key])
    create index(:k3_attachments, [:report_id, :context])

    create constraint(:k3_attachments, :k3_attachments_context_valid,
             check: "context IN ('laporan', 'investigasi', 'capa')"
           )

    create table(:k3_attachment_access_logs) do
      add :attachment_id, references(:k3_attachments, on_delete: :delete_all), null: false
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:k3_attachment_access_logs, [:report_id, :inserted_at])

    create table(:k3_history) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      add :actor_user_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :reason, :text
      add :detail, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:k3_history, [:report_id, :inserted_at])

    create table(:k3_training_recommendations) do
      add :report_id, references(:k3_reports, on_delete: :delete_all), null: false
      # Tanpa FK ke training_catalogs: rollback migrasi pelatihan
      # lama tidak boleh terhalang tabel K3; katalog divalidasi
      # kategori keselamatan_k3 di konteks Safety.
      add :catalog_id, :integer, null: false
      add :employee_id, references(:employees, on_delete: :nilify_all)
      add :department_id, references(:departments, on_delete: :nilify_all)
      add :status, :string, null: false, default: "diusulkan"
      add :note, :text
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :followed_up_at, :utc_datetime
      add :followed_up_by_id, references(:users, on_delete: :nilify_all)
      add :follow_up_reason, :text

      timestamps(type: :utc_datetime)
    end

    create index(:k3_training_recommendations, [:report_id, :status])
    create index(:k3_training_recommendations, [:employee_id, :status])

    create constraint(:k3_training_recommendations, :k3_training_rec_status_valid,
             check: "status IN ('diusulkan', 'sudah_ditindaklanjuti')"
           )

    create constraint(:k3_training_recommendations, :k3_training_rec_target_present,
             check: "employee_id IS NOT NULL OR department_id IS NOT NULL"
           )

    create table(:k3_severity_definitions) do
      add :severity, :string, null: false
      add :definition, :text, null: false
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:k3_severity_definitions, [:severity])

    create constraint(:k3_severity_definitions, :k3_severity_def_valid,
             check: "severity IN (#{@severities})"
           )

    # Bawaan hanya label + contoh berlabel contoh (HR menyunting di
    # layar statistik); bukan definisi medis.
    execute("""
    INSERT INTO k3_severity_definitions (severity, definition, inserted_at, updated_at) VALUES
      ('ringan', 'Contoh: cedera ringan, P3K di tempat, karyawan kembali bekerja hari yang sama. (Contoh — sesuaikan dengan standar perusahaan.)', now(), now()),
      ('sedang', 'Contoh: cedera perlu perawatan medis lanjutan atau hari kerja hilang. (Contoh — sesuaikan dengan standar perusahaan.)', now(), now()),
      ('berat', 'Contoh: cedera berat, rawat inap, atau cacat tetap. (Contoh — sesuaikan dengan standar perusahaan.)', now(), now()),
      ('fatal', 'Contoh: kecelakaan mengakibatkan kematian. (Contoh — sesuaikan dengan standar perusahaan.)', now(), now()),
      ('potensial_ringan', 'Contoh: seandainya terjadi, dampaknya diperkirakan ringan. (Contoh — sesuaikan dengan standar perusahaan.)', now(), now()),
      ('potensial_berat', 'Contoh: seandainya terjadi, dampaknya diperkirakan berat/fatal. (Contoh — sesuaikan dengan standar perusahaan.)', now(), now())
    """)

    event_types_sql =
      Enum.map_join(@old_event_types ++ @new_event_types, ", ", &("'" <> &1 <> "'"))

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

    # k3.report semua role bawaan; k3.view/manage HR + System Admin.
    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, 'k3.report', now(), now()
    FROM roles r
    WHERE r.slug IN ('system_admin', 'hr', 'atasan', 'karyawan')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('k3.view'), ('k3.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute(
      "DELETE FROM role_permissions WHERE permission IN ('k3.report', 'k3.view', 'k3.manage')"
    )

    execute("DELETE FROM notifications WHERE category = 'k3'")
    execute("DELETE FROM notification_preferences WHERE category = 'k3'")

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

    old_event_types_sql = Enum.map_join(@old_event_types, ", ", &("'" <> &1 <> "'"))

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{old_event_types_sql}))
    """)

    drop table(:k3_severity_definitions)
    drop table(:k3_training_recommendations)
    drop table(:k3_history)
    drop table(:k3_attachment_access_logs)
    drop table(:k3_attachments)
    drop table(:k3_corrective_actions)
    drop table(:k3_investigations)
    drop table(:k3_report_people)
    drop table(:k3_report_victims)
    drop table(:k3_reports)
  end
end
