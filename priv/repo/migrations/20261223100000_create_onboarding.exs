defmodule Hris.Repo.Migrations.CreateOnboarding do
  @moduledoc """
  Sprint 17 (FR-15 onboarding karyawan, disetujui Riszkhy 23 Des 2026
  termasuk semua default usulan spesifikasi Sprint 17; OI-36
  offboarding terpisah, tidak dibangun di sini):

  - `onboarding_templates` + `onboarding_template_tasks` (checklist
    yang disunting HR; tugas tersalin snapshot saat onboarding
    dimulai), `employee_onboardings` (satu berjalan per karyawan
    ditegakkan partial unique index, snapshot identitas),
    `onboarding_tasks` (snapshot tugas, penanggung jawab
    hr/atasan/karyawan/label + penunjuk akun opsional, tugas
    otomatis dihitung dari data nyata), `onboarding_history`.
  - Notifikasi: event type onboarding + kategori `onboarding` masuk
    check constraint (baris lama tetap valid).
  - Sisipkan permission `onboarding.view`/`onboarding.manage` ke
    role `hr`/`system_admin` live (pola Sprint 11/13/14/15/16;
    seed_builtin tidak menyentuh role lama). Permission 31 -> 33.

  Rollback menghapus permission, notifikasi/preferensi kategori
  onboarding, mengembalikan check constraint notifikasi lama, dan
  men-drop tabel onboarding.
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
  )

  @new_event_types ~w(
    onboarding_started onboarding_start_failed
    onboarding_task_completed onboarding_task_skipped
    onboarding_task_reopened onboarding_auto_task_completed
    onboarding_completed onboarding_cancelled onboarding_reopened
    onboarding_task_reminder onboarding_overdue_summary
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding')"

  @task_kinds "'manual', 'documents_complete', 'account_ready', 'shift_assigned', 'mandatory_training_registered'"

  def up do
    create table(:onboarding_templates) do
      add :name, :string, null: false
      add :description, :text
      add :is_default, :boolean, null: false, default: false
      add :active, :boolean, null: false, default: true
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:onboarding_templates, [:is_default],
             where: "is_default = true",
             name: :onboarding_templates_one_default
           )

    create table(:onboarding_template_tasks) do
      add :template_id, references(:onboarding_templates, on_delete: :delete_all), null: false
      add :title, :string, null: false
      add :description, :text
      add :assignee_kind, :string, null: false, default: "hr"
      add :assignee_label, :string
      add :due_offset_days, :integer, null: false, default: 0
      add :kind, :string, null: false, default: "manual"
      add :applies_to_statuses, {:array, :string}, null: false, default: []
      add :sort_order, :integer, null: false, default: 0
      add :active, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create constraint(:onboarding_template_tasks, :onboarding_template_tasks_assignee_valid,
             check:
               "assignee_kind IN ('hr', 'atasan', 'karyawan', 'label') AND " <>
                 "((assignee_kind = 'label' AND assignee_label IS NOT NULL AND btrim(assignee_label) <> '') " <>
                 "OR (assignee_kind <> 'label' AND assignee_label IS NULL))"
           )

    create constraint(:onboarding_template_tasks, :onboarding_template_tasks_kind_valid,
             check: "kind IN (#{@task_kinds})"
           )

    create constraint(:onboarding_template_tasks, :onboarding_template_tasks_offset_range,
             check: "due_offset_days >= -30 AND due_offset_days <= 180"
           )

    create constraint(:onboarding_template_tasks, :onboarding_template_tasks_statuses_valid,
             check: "applies_to_statuses <@ ARRAY['tetap', 'kontrak', 'harian']::varchar[]"
           )

    create index(:onboarding_template_tasks, [:template_id, :sort_order])

    create table(:employee_onboardings) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :template_id, references(:onboarding_templates, on_delete: :nilify_all)
      add :start_on, :date, null: false
      add :status, :string, null: false, default: "berjalan"
      add :source, :string, null: false, default: "manual"
      add :snapshot_name, :string, null: false
      add :snapshot_department, :string
      add :snapshot_position, :string
      add :snapshot_supervisor_name, :string
      add :department_id, references(:departments, on_delete: :nilify_all)
      add :position_id, references(:positions, on_delete: :nilify_all)
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      add :started_by_id, references(:users, on_delete: :nilify_all)
      add :completed_at, :utc_datetime
      add :completed_by_id, references(:users, on_delete: :nilify_all)
      add :completed_reason, :text
      add :cancelled_at, :utc_datetime
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_reason, :text

      timestamps(type: :utc_datetime)
    end

    create constraint(:employee_onboardings, :employee_onboardings_status_valid,
             check: "status IN ('berjalan', 'selesai', 'dibatalkan')"
           )

    create constraint(:employee_onboardings, :employee_onboardings_source_valid,
             check: "source IN ('manual', 'rekrutmen')"
           )

    create constraint(:employee_onboardings, :employee_onboardings_cancelled_needs_reason,
             check:
               "status <> 'dibatalkan' OR (cancelled_reason IS NOT NULL AND btrim(cancelled_reason) <> '' AND cancelled_at IS NOT NULL)"
           )

    create constraint(:employee_onboardings, :employee_onboardings_completed_needs_at,
             check: "status <> 'selesai' OR completed_at IS NOT NULL"
           )

    # Satu onboarding berjalan per karyawan, ditegakkan database
    # (dua request bersamaan tidak bisa lolos berdua).
    create unique_index(:employee_onboardings, [:employee_id],
             where: "status = 'berjalan'",
             name: :employee_onboardings_one_running_per_employee
           )

    create index(:employee_onboardings, [:status, :start_on])
    create index(:employee_onboardings, [:employee_id, :inserted_at])
    create index(:employee_onboardings, [:supervisor_id, :status])
    create index(:employee_onboardings, [:department_id, :status])

    create table(:onboarding_tasks) do
      add :onboarding_id, references(:employee_onboardings, on_delete: :delete_all), null: false
      add :template_task_id, references(:onboarding_template_tasks, on_delete: :nilify_all)
      add :title, :string, null: false
      add :description, :text
      add :assignee_kind, :string, null: false, default: "hr"
      add :assignee_label, :string
      add :assignee_user_id, references(:users, on_delete: :nilify_all)
      add :kind, :string, null: false, default: "manual"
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

    create constraint(:onboarding_tasks, :onboarding_tasks_assignee_valid,
             check:
               "assignee_kind IN ('hr', 'atasan', 'karyawan', 'label') AND " <>
                 "((assignee_kind = 'label' AND assignee_label IS NOT NULL AND btrim(assignee_label) <> '') " <>
                 "OR (assignee_kind <> 'label' AND assignee_label IS NULL))"
           )

    create constraint(:onboarding_tasks, :onboarding_tasks_kind_valid,
             check: "kind IN (#{@task_kinds})"
           )

    create constraint(:onboarding_tasks, :onboarding_tasks_status_valid,
             check: "status IN ('belum', 'selesai', 'dilewati')"
           )

    create constraint(:onboarding_tasks, :onboarding_tasks_skipped_needs_reason,
             check:
               "status <> 'dilewati' OR (skipped_reason IS NOT NULL AND btrim(skipped_reason) <> '' AND skipped_at IS NOT NULL)"
           )

    create index(:onboarding_tasks, [:onboarding_id, :sort_order])
    create index(:onboarding_tasks, [:status, :due_on])
    create index(:onboarding_tasks, [:assignee_user_id, :status])

    create table(:onboarding_history) do
      add :onboarding_id, references(:employee_onboardings, on_delete: :delete_all), null: false
      add :task_id, references(:onboarding_tasks, on_delete: :nilify_all)
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :detail, :text
      add :reason, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:onboarding_history, [:onboarding_id, :inserted_at])

    # Notifikasi: event type + kategori onboarding.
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
    CROSS JOIN (VALUES ('onboarding.view'), ('onboarding.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('onboarding.view', 'onboarding.manage')
    """)

    drop table(:onboarding_history)
    drop table(:onboarding_tasks)
    drop table(:employee_onboardings)
    drop table(:onboarding_template_tasks)
    drop table(:onboarding_templates)

    execute("DELETE FROM notifications WHERE category = 'onboarding'")
    execute("DELETE FROM notification_preferences WHERE category = 'onboarding'")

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
