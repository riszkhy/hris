defmodule Hris.Repo.Migrations.CreateOffboarding do
  @moduledoc """
  Sprint 18 (FR-16 offboarding karyawan, disetujui Riszkhy 23 Des
  2026 termasuk semua default usulan spesifikasi Sprint 18
  OI-41..OI-46):

  - `offboarding_templates` + `offboarding_template_tasks`
    (checklist disunting HR, saring status karyawan + jenis
    keluar, penanda tugas sensitif), `employee_offboardings`
    (satu berjalan per karyawan partial unique index, jenis
    keluar, rincian alasan hanya offboarding.manage, snapshot
    identitas + snapshot sisa cuti), `offboarding_tasks`
    (snapshot tugas, enam jenis otomatis dari data nyata),
    `offboarding_history`.
  - Dokumen karyawan: jenis baru `paklaring` (OI-45) di check
    constraint; bukan jenis yang terlihat atasan, tidak wajib.
  - Notifikasi: event type + kategori `offboarding`, kolom
    `email_body` opsional (isi email netral tanpa nama karyawan;
    isi in-app boleh memuat nama untuk HR/atasan, spesifikasi §9).
  - Sisipkan permission `offboarding.view`/`offboarding.manage`
    ke role `hr`/`system_admin` live (pola Sprint 11-17).
    Permission 33 -> 35.

  Rollback menghapus permission, notifikasi/preferensi kategori
  offboarding, kolom email_body, mengembalikan check constraint
  notifikasi + jenis dokumen lama (baris paklaring dihapus dulu
  supaya constraint lama bisa dipasang), dan men-drop tabel
  offboarding.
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
  )

  @new_event_types ~w(
    offboarding_started offboarding_task_completed
    offboarding_task_skipped offboarding_task_reopened
    offboarding_auto_task_completed offboarding_completed
    offboarding_cancelled offboarding_reopened
    offboarding_task_reminder offboarding_overdue_summary
    offboarding_account_deactivated offboarding_employee_deactivated
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding')"

  @task_kinds "'manual', 'account_deactivated', 'employee_deactivated', 'shift_ended', 'leave_balance_recorded', 'final_payslip_published', 'paklaring_archived'"

  @exit_types "'resign', 'kontrak_selesai', 'pensiun', 'phk', 'meninggal'"

  def up do
    create table(:offboarding_templates) do
      add :name, :string, null: false
      add :description, :text
      add :is_default, :boolean, null: false, default: false
      add :active, :boolean, null: false, default: true
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:offboarding_templates, [:is_default],
             where: "is_default = true",
             name: :offboarding_templates_one_default
           )

    create table(:offboarding_template_tasks) do
      add :template_id, references(:offboarding_templates, on_delete: :delete_all), null: false
      add :title, :string, null: false
      add :description, :text
      add :assignee_kind, :string, null: false, default: "hr"
      add :assignee_label, :string
      add :due_offset_days, :integer, null: false, default: 0
      add :kind, :string, null: false, default: "manual"
      add :applies_to_statuses, {:array, :string}, null: false, default: []
      add :applies_to_exit_types, {:array, :string}, null: false, default: []
      add :sensitive, :boolean, null: false, default: false
      add :sort_order, :integer, null: false, default: 0
      add :active, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create constraint(:offboarding_template_tasks, :offboarding_template_tasks_assignee_valid,
             check:
               "assignee_kind IN ('hr', 'atasan', 'karyawan', 'label') AND " <>
                 "((assignee_kind = 'label' AND assignee_label IS NOT NULL AND btrim(assignee_label) <> '') " <>
                 "OR (assignee_kind <> 'label' AND assignee_label IS NULL))"
           )

    create constraint(:offboarding_template_tasks, :offboarding_template_tasks_kind_valid,
             check: "kind IN (#{@task_kinds})"
           )

    create constraint(:offboarding_template_tasks, :offboarding_template_tasks_offset_range,
             check: "due_offset_days >= -90 AND due_offset_days <= 90"
           )

    create constraint(:offboarding_template_tasks, :offboarding_template_tasks_statuses_valid,
             check: "applies_to_statuses <@ ARRAY['tetap', 'kontrak', 'harian']::varchar[]"
           )

    create constraint(
             :offboarding_template_tasks,
             :offboarding_template_tasks_exit_types_valid,
             check:
               "applies_to_exit_types <@ ARRAY['resign', 'kontrak_selesai', 'pensiun', 'phk', 'meninggal']::varchar[]"
           )

    # Tugas sensitif hanya dicentang HR (penanggung jawab hr/label
    # yang dicentang HR), tidak pernah atasan/karyawan.
    create constraint(:offboarding_template_tasks, :offboarding_template_tasks_sensitive_hr,
             check: "sensitive = false OR assignee_kind IN ('hr', 'label')"
           )

    create index(:offboarding_template_tasks, [:template_id, :sort_order])

    create table(:employee_offboardings) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :template_id, references(:offboarding_templates, on_delete: :nilify_all)
      add :exit_type, :string, null: false
      add :notice_on, :date
      add :effective_on, :date, null: false
      add :exit_reason_detail, :text
      add :notify_employee, :boolean, null: false, default: true
      add :status, :string, null: false, default: "berjalan"
      add :snapshot_name, :string, null: false
      add :snapshot_code, :string
      add :snapshot_department, :string
      add :snapshot_position, :string
      add :snapshot_status, :string
      add :snapshot_supervisor_name, :string
      add :snapshot_hire_date, :date
      add :department_id, references(:departments, on_delete: :nilify_all)
      add :position_id, references(:positions, on_delete: :nilify_all)
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      add :leave_snapshot_year, :integer
      add :leave_entitlement_days, :integer
      add :leave_carryover_days, :integer
      add :leave_carryover_expires_on, :date
      add :leave_used_days, :integer
      add :leave_remaining_days, :integer
      add :leave_daily_tbd, :boolean, null: false, default: false
      add :leave_snapshot_at, :utc_datetime
      add :leave_snapshot_by_id, references(:users, on_delete: :nilify_all)
      add :started_by_id, references(:users, on_delete: :nilify_all)
      add :completed_at, :utc_datetime
      add :completed_by_id, references(:users, on_delete: :nilify_all)
      add :completed_reason, :text
      add :cancelled_at, :utc_datetime
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_reason, :text

      timestamps(type: :utc_datetime)
    end

    create constraint(:employee_offboardings, :employee_offboardings_status_valid,
             check: "status IN ('berjalan', 'selesai', 'dibatalkan')"
           )

    create constraint(:employee_offboardings, :employee_offboardings_exit_type_valid,
             check: "exit_type IN (#{@exit_types})"
           )

    # Meninggal tidak pernah mengabari karyawan (OI-46).
    create constraint(:employee_offboardings, :employee_offboardings_meninggal_no_notify,
             check: "exit_type <> 'meninggal' OR notify_employee = false"
           )

    create constraint(:employee_offboardings, :employee_offboardings_cancelled_needs_reason,
             check:
               "status <> 'dibatalkan' OR (cancelled_reason IS NOT NULL AND btrim(cancelled_reason) <> '' AND cancelled_at IS NOT NULL)"
           )

    create constraint(:employee_offboardings, :employee_offboardings_completed_needs_at,
             check: "status <> 'selesai' OR completed_at IS NOT NULL"
           )

    create unique_index(:employee_offboardings, [:employee_id],
             where: "status = 'berjalan'",
             name: :employee_offboardings_one_running_per_employee
           )

    create index(:employee_offboardings, [:status, :effective_on])
    create index(:employee_offboardings, [:employee_id, :inserted_at])
    create index(:employee_offboardings, [:supervisor_id, :status])
    create index(:employee_offboardings, [:department_id, :status])
    create index(:employee_offboardings, [:exit_type, :status])

    create table(:offboarding_tasks) do
      add :offboarding_id, references(:employee_offboardings, on_delete: :delete_all), null: false

      add :template_task_id, references(:offboarding_template_tasks, on_delete: :nilify_all)
      add :title, :string, null: false
      add :description, :text
      add :assignee_kind, :string, null: false, default: "hr"
      add :assignee_label, :string
      add :assignee_user_id, references(:users, on_delete: :nilify_all)
      add :kind, :string, null: false, default: "manual"
      add :sensitive, :boolean, null: false, default: false
      add :due_on, :date, null: false
      add :sort_order, :integer, null: false, default: 0
      add :status, :string, null: false, default: "belum"
      add :completed_at, :utc_datetime
      add :completed_by_id, references(:users, on_delete: :nilify_all)
      add :completion_note, :text
      add :skipped_at, :utc_datetime
      add :skipped_by_id, references(:users, on_delete: :nilify_all)
      add :skipped_reason, :text
      add :auto_completed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create constraint(:offboarding_tasks, :offboarding_tasks_assignee_valid,
             check:
               "assignee_kind IN ('hr', 'atasan', 'karyawan', 'label') AND " <>
                 "((assignee_kind = 'label' AND assignee_label IS NOT NULL AND btrim(assignee_label) <> '') " <>
                 "OR (assignee_kind <> 'label' AND assignee_label IS NULL))"
           )

    create constraint(:offboarding_tasks, :offboarding_tasks_kind_valid,
             check: "kind IN (#{@task_kinds})"
           )

    create constraint(:offboarding_tasks, :offboarding_tasks_status_valid,
             check: "status IN ('belum', 'selesai', 'dilewati')"
           )

    create constraint(:offboarding_tasks, :offboarding_tasks_skipped_needs_reason,
             check:
               "status <> 'dilewati' OR (skipped_reason IS NOT NULL AND btrim(skipped_reason) <> '' AND skipped_at IS NOT NULL)"
           )

    create constraint(:offboarding_tasks, :offboarding_tasks_sensitive_hr,
             check: "sensitive = false OR assignee_kind IN ('hr', 'label')"
           )

    create index(:offboarding_tasks, [:offboarding_id, :sort_order])
    create index(:offboarding_tasks, [:status, :due_on])
    create index(:offboarding_tasks, [:assignee_user_id, :status])

    create table(:offboarding_history) do
      add :offboarding_id, references(:employee_offboardings, on_delete: :delete_all), null: false

      add :task_id, references(:offboarding_tasks, on_delete: :nilify_all)
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :detail, :text
      add :reason, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:offboarding_history, [:offboarding_id, :inserted_at])

    # Jenis dokumen baru paklaring (OI-45).
    execute(
      "ALTER TABLE employee_documents DROP CONSTRAINT employee_documents_kind_must_be_valid"
    )

    execute("""
    ALTER TABLE employee_documents ADD CONSTRAINT employee_documents_kind_must_be_valid
    CHECK (kind IN ('ktp', 'kk', 'ijazah', 'kontrak', 'sertifikat', 'paklaring', 'lainnya'))
    """)

    # Notifikasi: event type + kategori offboarding + email_body.
    alter table(:notifications) do
      add :email_body, :text
    end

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
    CROSS JOIN (VALUES ('offboarding.view'), ('offboarding.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('offboarding.view', 'offboarding.manage')
    """)

    drop table(:offboarding_history)
    drop table(:offboarding_tasks)
    drop table(:employee_offboardings)
    drop table(:offboarding_template_tasks)
    drop table(:offboarding_templates)

    execute("DELETE FROM notifications WHERE category = 'offboarding'")
    execute("DELETE FROM notification_preferences WHERE category = 'offboarding'")

    alter table(:notifications) do
      remove :email_body
    end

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

    # Baris paklaring tidak valid di constraint lama; hapus dulu
    # (rollback memang membuang fitur Sprint 18).
    execute("DELETE FROM employee_documents WHERE kind = 'paklaring'")

    execute(
      "ALTER TABLE employee_documents DROP CONSTRAINT employee_documents_kind_must_be_valid"
    )

    execute("""
    ALTER TABLE employee_documents ADD CONSTRAINT employee_documents_kind_must_be_valid
    CHECK (kind IN ('ktp', 'kk', 'ijazah', 'kontrak', 'sertifikat', 'lainnya'))
    """)
  end
end
