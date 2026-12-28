defmodule Hris.Repo.Migrations.Sprint22P0Payroll do
  @moduledoc """
  Sprint 22 (FR-20 P0 payroll, disetujui Riszkhy 27 Des 2026 penuh +
  default usulan spesifikasi 26 Des 2026):

  - Koreksi absensi massal + SLA: tanpa tabel baru (memakai
    `attendance_corrections` yang ada).
  - `overtime_rate_configs`: tarif lembur berversi efektif-tanggal
    di aplikasi; env menjadi fallback. Angka tarif TIDAK diisi
    migrasi (OI-67 keputusan perusahaan, kosong tetap kosong).
  - `payroll_adjustments` + `payroll_adjustment_history`: baris
    penyesuaian bernama penambah/pengurang terikat run+karyawan
    (bertahan generate ulang), hapus lunak beralasan.
    `payslips.adjustment_add_total/deduct_total` default 0.
  - `employee_tax_profiles.opening_confirmed_at/by`: saldo awal
    belum dikonfirmasi vs terkonfirmasi (termasuk nol). Profil lama
    bersaldo bukan nol dianggap terkonfirmasi oleh pengisi terakhir
    dari riwayat bila ada; selain itu belum dikonfirmasi.
  - Maker-checker: status run `draft -> menunggu_persetujuan ->
    disetujui -> published`, `payroll_run_approvals` (riwayat
    ajukan/setujui/tolak/tarik/terbitkan + snapshot total),
    `payroll_run_exclusions` (keputusan melewatkan karyawan tanpa
    slip beralasan), snapshot tarif pada run.
  - `salary_config_history`: audit perubahan konfigurasi gaji.
  - Permission `payroll.approve` + `payroll.rates` (41 -> 43)
    disisipkan HANYA ke System Admin live (tidak ke HR — inti
    pemisahan tugas); role contoh custom `finance` dibuat tanpa
    pengguna (dashboard.view, payroll.view, payroll.approve) bila
    belum ada. Izin lama role live tidak dicabut migrasi.
  - Notifikasi kategori `payroll` + event type baru.

  Rollback: tabel/kolom baru dibuang, status
  menunggu_persetujuan/disetujui dikembalikan ke draft sebelum
  check constraint lama dipasang lagi, role finance hanya dibuang
  bila belum ada penggunanya, permission baru dibuang.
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
    appraisal_deadline_reminder appraisal_late_filling
    appraisal_not_rated appraisal_cycle_closed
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
    k3_report_created k3_escalation k3_report_triaged
    k3_report_closed k3_report_rejected k3_capa_assigned
    k3_capa_verification_rejected k3_reminder
  )

  @new_event_types ~w(
    payroll_run_submitted payroll_run_approved payroll_run_rejected
    payroll_run_withdrawn payroll_rates_changed
    tax_completeness_summary correction_queue_weekly_summary
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding', 'tukar_shift', 'k3')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal', 'pelatihan', 'onboarding', 'offboarding', 'tukar_shift', 'k3', 'payroll')"

  def up do
    # --- Tarif lembur berversi (P0-2) ---
    create table(:overtime_rate_configs) do
      add :effective_from, :date, null: false
      add :rate_per_hour, :bigint
      add :flat_rate, :bigint
      add :daily_flat_per_hour, :bigint
      # Kelipatan libur basis poin bulat: 20000 = 2,0x (tanpa float).
      add :holiday_multiplier_bp, :integer
      add :monthly_cap_minutes, :integer
      add :reason, :text, null: false
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:overtime_rate_configs, [:effective_from, :id])

    create constraint(:overtime_rate_configs, :overtime_rates_non_negative,
             check:
               "(rate_per_hour IS NULL OR rate_per_hour >= 0) AND " <>
                 "(flat_rate IS NULL OR flat_rate >= 0) AND " <>
                 "(daily_flat_per_hour IS NULL OR daily_flat_per_hour >= 0) AND " <>
                 "(holiday_multiplier_bp IS NULL OR holiday_multiplier_bp > 0) AND " <>
                 "(monthly_cap_minutes IS NULL OR monthly_cap_minutes > 0)"
           )

    # --- Penyesuaian manual bernama (P0-3) ---
    create table(:payroll_adjustments) do
      add :payroll_run_id, references(:payroll_runs, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :label, :string, null: false
      add :category, :string, null: false
      add :kind, :string, null: false
      add :amount, :bigint, null: false
      add :taxable, :boolean, null: false, default: true
      add :reason, :text, null: false
      add :source_payday_date, :date
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :updated_by_id, references(:users, on_delete: :nilify_all)
      # Hapus lunak beralasan: pemeriksa tetap melihat baris yang ditarik.
      add :deleted_at, :utc_datetime
      add :deleted_by_id, references(:users, on_delete: :nilify_all)
      add :delete_reason, :text

      timestamps(type: :utc_datetime)
    end

    create index(:payroll_adjustments, [:payroll_run_id, :employee_id])
    create index(:payroll_adjustments, [:employee_id, :source_payday_date])

    create constraint(:payroll_adjustments, :payroll_adjustments_category_valid,
             check:
               "category IN ('rapel', 'bonus_insentif', 'potongan_lain', 'koreksi_periode_lalu', 'lainnya')"
           )

    create constraint(:payroll_adjustments, :payroll_adjustments_kind_valid,
             check: "kind IN ('penambah', 'pengurang')"
           )

    create constraint(:payroll_adjustments, :payroll_adjustments_amount_positive,
             check: "amount > 0"
           )

    create table(:payroll_adjustment_history) do
      add :adjustment_id, references(:payroll_adjustments, on_delete: :delete_all), null: false
      add :action, :string, null: false
      add :detail, :text, null: false
      add :reason, :text
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:payroll_adjustment_history, [:adjustment_id, :inserted_at])

    alter table(:payslips) do
      add :adjustment_add_total, :bigint, null: false, default: 0
      add :adjustment_deduct_total, :bigint, null: false, default: 0
    end

    # --- Maker-checker run (P0-5) ---
    alter table(:payroll_runs) do
      add :submitted_by_id, references(:users, on_delete: :nilify_all)
      add :submitted_at, :utc_datetime
      add :approved_by_id, references(:users, on_delete: :nilify_all)
      add :approved_at, :utc_datetime
      add :last_edited_by_id, references(:users, on_delete: :nilify_all)
      add :last_edited_at, :utc_datetime
      add :overtime_rate_snapshot, :map
      add :approval_totals, :map
    end

    execute("ALTER TABLE payroll_runs DROP CONSTRAINT payroll_runs_status_valid")

    execute("""
    ALTER TABLE payroll_runs ADD CONSTRAINT payroll_runs_status_valid
    CHECK (status IN ('draft', 'menunggu_persetujuan', 'disetujui', 'published'))
    """)

    create table(:payroll_run_approvals) do
      add :payroll_run_id, references(:payroll_runs, on_delete: :delete_all), null: false
      add :event, :string, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :reason, :text
      add :totals, :map

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:payroll_run_approvals, [:payroll_run_id, :inserted_at])

    create constraint(:payroll_run_approvals, :payroll_run_approvals_event_valid,
             check: "event IN ('diajukan', 'disetujui', 'ditolak', 'ditarik', 'diterbitkan')"
           )

    create table(:payroll_run_exclusions) do
      add :payroll_run_id, references(:payroll_runs, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :reason, :text, null: false
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:payroll_run_exclusions, [:payroll_run_id, :employee_id],
             name: :payroll_run_exclusions_run_employee_unique
           )

    # --- Audit konfigurasi gaji (P0-5 §3.4) ---
    create table(:salary_config_history) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      add :field, :string, null: false
      add :old_value, :string
      add :new_value, :string
      add :reason, :text
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:salary_config_history, [:employee_id, :inserted_at])

    # --- Saldo awal pajak terkonfirmasi (P0-4) ---
    alter table(:employee_tax_profiles) do
      add :opening_confirmed_at, :utc_datetime
      add :opening_confirmed_by_id, references(:users, on_delete: :nilify_all)
    end

    # Profil lama bersaldo bukan nol: terkonfirmasi oleh pengisi
    # terakhir dari riwayat bila ada. Saldo nol lama TIDAK dianggap
    # terkonfirmasi (belum bisa dibedakan dari belum diisi).
    execute("""
    UPDATE employee_tax_profiles p
    SET opening_confirmed_at = h.inserted_at,
        opening_confirmed_by_id = h.actor_id
    FROM (
      SELECT DISTINCT ON (tax_profile_id) tax_profile_id, actor_id, inserted_at
      FROM employee_tax_profile_history
      ORDER BY tax_profile_id, inserted_at DESC, id DESC
    ) h
    WHERE h.tax_profile_id = p.id
      AND (p.opening_gross > 0 OR p.opening_pph21 > 0
           OR p.opening_employee_contributions > 0
           OR p.opening_months > 0 OR p.opening_zakat > 0)
    """)

    # --- Notifikasi kategori payroll ---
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

    # --- Permission baru: HANYA System Admin (bukan HR) ---
    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('payroll.approve'), ('payroll.rates')) AS p(permission)
    WHERE r.slug = 'system_admin'
    ON CONFLICT (role_id, permission) DO NOTHING
    """)

    # --- Role contoh Finance (custom, tanpa pengguna) ---
    execute("""
    INSERT INTO roles (name, slug, builtin, inserted_at, updated_at)
    VALUES ('Finance', 'finance', false, now(), now())
    ON CONFLICT (slug) DO NOTHING
    """)

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('dashboard.view'), ('payroll.view'), ('payroll.approve')) AS p(permission)
    WHERE r.slug = 'finance'
      AND NOT EXISTS (SELECT 1 FROM role_permissions rp WHERE rp.role_id = r.id)
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute(
      "DELETE FROM role_permissions WHERE permission IN ('payroll.approve', 'payroll.rates')"
    )

    # Role finance hanya dibuang bila belum ada penggunanya.
    execute("""
    DELETE FROM role_permissions
    WHERE role_id IN (SELECT id FROM roles WHERE slug = 'finance')
      AND NOT EXISTS (
        SELECT 1 FROM users u JOIN roles r ON r.id = u.role_id WHERE r.slug = 'finance'
      )
    """)

    execute("""
    DELETE FROM roles WHERE slug = 'finance'
      AND NOT EXISTS (SELECT 1 FROM users WHERE users.role_id = roles.id)
    """)

    execute("DELETE FROM notifications WHERE category = 'payroll'")
    execute("DELETE FROM notification_preferences WHERE category = 'payroll'")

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

    alter table(:employee_tax_profiles) do
      remove :opening_confirmed_by_id
      remove :opening_confirmed_at
    end

    drop table(:salary_config_history)
    drop table(:payroll_run_exclusions)
    drop table(:payroll_run_approvals)

    execute(
      "UPDATE payroll_runs SET status = 'draft' WHERE status IN ('menunggu_persetujuan', 'disetujui')"
    )

    execute("ALTER TABLE payroll_runs DROP CONSTRAINT payroll_runs_status_valid")

    execute("""
    ALTER TABLE payroll_runs ADD CONSTRAINT payroll_runs_status_valid
    CHECK (status IN ('draft', 'published'))
    """)

    alter table(:payroll_runs) do
      remove :approval_totals
      remove :overtime_rate_snapshot
      remove :last_edited_at
      remove :last_edited_by_id
      remove :approved_at
      remove :approved_by_id
      remove :submitted_at
      remove :submitted_by_id
    end

    alter table(:payslips) do
      remove :adjustment_deduct_total
      remove :adjustment_add_total
    end

    drop table(:payroll_adjustment_history)
    drop table(:payroll_adjustments)
    drop table(:overtime_rate_configs)
  end
end
