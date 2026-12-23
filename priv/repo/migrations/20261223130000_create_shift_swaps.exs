defmodule Hris.Repo.Migrations.CreateShiftSwaps do
  @moduledoc """
  Sprint 20 (FR-18 tukar shift, disetujui Riszkhy 23 Des 2026
  termasuk semua default usulan spesifikasi Sprint 20 OI-52..OI-58):

  - `shift_swap_requests`: pengajuan tunjuk rekan / tawaran papan,
    bentuk tukar shift tanggal sama / tukar hari tanggal beda,
    snapshot shift + atasan penilai (maks dua, slot HR untuk jalur
    tanpa atasan/konflik), keputusan rekan + penilai, peringatan
    terkonfirmasi, kedaluwarsa, pembatalan.
  - `shift_swap_slots`: kunci hari per karyawan selama pengajuan
    aktif; partial unique index `(employee_id, date)` menegakkan
    satu pengajuan aktif per karyawan per tanggal di database,
    termasuk klaim papan bersamaan.
  - `shift_swap_history`: riwayat transisi + pelaku + alasan.
  - `shift_assignments.swap_request_id`: penanda segmen hasil
    tukar; penugasan lama kosong.
  - Notifikasi: event type + kategori `tukar_shift`.
  - Sisipkan permission `shift_swaps.view`/`shift_swaps.manage`
    ke role `hr`/`system_admin` live (pola Sprint 11-19).
    Permission 36 -> 38.

  Rollback membuang tabel/kolom baru, permission, dan notifikasi
  kategori tukar_shift tanpa menyentuh penugasan hasil tukar yang
  sudah terlanjur dibuat (segmennya tetap penugasan sah; penanda
  asal hilang).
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
  )

  @new_event_types ~w(
    shift_swap_requested shift_swap_offer_claimed
    shift_swap_counterpart_approved shift_swap_counterpart_rejected
    shift_swap_pending_approval shift_swap_approved
    shift_swap_rejected shift_swap_cancelled shift_swap_expired
    shift_swap_reminder
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding', 'tukar_shift')"

  @statuses "'tawaran_terbuka', 'menunggu_rekan', 'menunggu_atasan', 'disetujui', 'selesai', 'ditolak_rekan', 'ditolak_atasan', 'dibatalkan', 'kedaluwarsa'"

  def up do
    create table(:shift_swap_requests) do
      add :requester_id, references(:employees, on_delete: :restrict), null: false
      add :counterpart_id, references(:employees, on_delete: :restrict)
      add :mode, :string, null: false
      add :kind, :string
      add :accepted_kinds, {:array, :string}, null: false, default: []
      add :requester_date, :date, null: false
      add :counterpart_date, :date
      add :requester_shift_id, references(:shifts, on_delete: :restrict), null: false
      add :counterpart_shift_id, references(:shifts, on_delete: :restrict)
      add :reason, :string
      add :status, :string, null: false

      add :counterpart_decision, :string
      add :counterpart_decided_at, :utc_datetime
      add :counterpart_rejection_reason, :string

      add :approver1_employee_id, references(:employees, on_delete: :nilify_all)
      add :approver1_is_hr, :boolean, null: false, default: false
      add :approver1_decision, :string
      add :approver1_decided_by_id, references(:users, on_delete: :nilify_all)
      add :approver1_decided_at, :utc_datetime
      add :approver1_rejection_reason, :string
      add :approver1_warnings_confirmed, :boolean, null: false, default: false

      add :approver2_employee_id, references(:employees, on_delete: :nilify_all)
      add :approver2_is_hr, :boolean, null: false, default: false
      add :approver2_decision, :string
      add :approver2_decided_by_id, references(:users, on_delete: :nilify_all)
      add :approver2_decided_at, :utc_datetime
      add :approver2_rejection_reason, :string
      add :approver2_warnings_confirmed, :boolean, null: false, default: false

      add :warnings, {:array, :map}, null: false, default: []
      add :confirmed_warnings, {:array, :map}, null: false, default: []
      add :expires_at, :utc_datetime, null: false
      add :approved_at, :utc_datetime
      add :decided_at, :utc_datetime
      add :expired_reason, :string
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_at, :utc_datetime
      add :cancellation_reason, :string

      timestamps(type: :utc_datetime)
    end

    create index(:shift_swap_requests, [:requester_id, :status])
    create index(:shift_swap_requests, [:counterpart_id, :status])
    create index(:shift_swap_requests, [:status, :requester_date])
    create index(:shift_swap_requests, [:status, :expires_at])

    create constraint(:shift_swap_requests, :shift_swap_requests_mode_valid,
             check: "mode IN ('tunjuk', 'tawaran')"
           )

    create constraint(:shift_swap_requests, :shift_swap_requests_kind_valid,
             check: "kind IS NULL OR kind IN ('shift', 'hari')"
           )

    create constraint(:shift_swap_requests, :shift_swap_requests_status_valid,
             check: "status IN (#{@statuses})"
           )

    create constraint(:shift_swap_requests, :shift_swap_requests_parties_differ,
             check: "counterpart_id IS NULL OR counterpart_id <> requester_id"
           )

    # Tukar shift tanggal sama: tanggal balasan terkunci sama.
    create constraint(:shift_swap_requests, :shift_swap_requests_shift_same_date,
             check:
               "kind <> 'shift' OR counterpart_date IS NULL OR counterpart_date = requester_date"
           )

    # Tukar hari: tanggal balasan wajib beda.
    create constraint(:shift_swap_requests, :shift_swap_requests_hari_diff_date,
             check:
               "kind <> 'hari' OR counterpart_date IS NULL OR counterpart_date <> requester_date"
           )

    create constraint(:shift_swap_requests, :shift_swap_requests_decisions_valid,
             check:
               "(counterpart_decision IS NULL OR counterpart_decision IN ('disetujui', 'ditolak')) AND " <>
                 "(approver1_decision IS NULL OR approver1_decision IN ('disetujui', 'ditolak')) AND " <>
                 "(approver2_decision IS NULL OR approver2_decision IN ('disetujui', 'ditolak'))"
           )

    create table(:shift_swap_slots) do
      add :request_id, references(:shift_swap_requests, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :date, :date, null: false
      add :active, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:shift_swap_slots, [:employee_id, :date],
             where: "active = true",
             name: :shift_swap_slots_active_employee_date_unique
           )

    create unique_index(:shift_swap_slots, [:request_id, :employee_id, :date],
             name: :shift_swap_slots_request_employee_date_unique
           )

    create index(:shift_swap_slots, [:request_id])

    create table(:shift_swap_history) do
      add :request_id, references(:shift_swap_requests, on_delete: :delete_all), null: false
      add :actor_user_id, references(:users, on_delete: :nilify_all)
      add :actor_employee_id, references(:employees, on_delete: :nilify_all)
      add :actor_kind, :string, null: false, default: "karyawan"
      add :action, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :reason, :text
      add :detail, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:shift_swap_history, [:request_id, :inserted_at])

    create constraint(:shift_swap_history, :shift_swap_history_actor_kind_valid,
             check: "actor_kind IN ('karyawan', 'hr', 'sistem')"
           )

    alter table(:shift_assignments) do
      add :swap_request_id, references(:shift_swap_requests, on_delete: :nilify_all)
    end

    create index(:shift_assignments, [:swap_request_id])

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

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('shift_swaps.view'), ('shift_swaps.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('shift_swaps.view', 'shift_swaps.manage')
    """)

    execute("DELETE FROM notifications WHERE category = 'tukar_shift'")
    execute("DELETE FROM notification_preferences WHERE category = 'tukar_shift'")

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

    # Segmen penugasan hasil tukar tetap penugasan sah; hanya
    # penanda asalnya yang hilang.
    alter table(:shift_assignments) do
      remove :swap_request_id
    end

    drop table(:shift_swap_history)
    drop table(:shift_swap_slots)
    drop table(:shift_swap_requests)
  end
end
