defmodule Hris.Repo.Migrations.Sprint24Fr24Reimbursement do
  @moduledoc """
  Sprint 24 tahap 1 FR-24 reimbursement (spesifikasi 30 Des 2026
  + default usulan, disetujui Riszkhy): kategori konfigurasi HR
  (seed label 6 kategori lewat bootstrap idempoten
  `Hris.Reimbursements.seed_default_categories!/0` TANPA tanggal/
  Tzdata — pelajaran crash boot Sprint 23; migrasi tidak men-seed
  supaya rollback bersih dan kategori yang dihapus HR tidak
  bangkit), klaim berbukti wajib (hash SHA-256 anti dobel lintas
  pemilik, parsial unik selama klaim hidup), riwayat status,
  audit akses bukti, pencairan via baris penyesuaian payroll
  kategori baru `reimbursement`
  (`payroll_adjustments.reimbursement_claim_id` unik anti dobel
  antar-run/generate ulang) atau transfer manual.

  Permission baru `reimbursement.manage` + `loans.manage`
  (43 -> 45; loans fondasi FR-25 tahap 2) disisipkan ke System
  Admin + HR live + role contoh Finance bila ada (resep bisa
  dicabut di matriks). Kategori notifikasi baru `reimbursement`
  + event klaim.

  Rollback: notifikasi reimbursement + baris penyesuaian
  reimbursement dibuang (constraint lama tidak menampungnya),
  permission baru dicabut dari semua role, tabel/kolom baru
  dibuang; data lama lain tidak disentuh. Objek bukti di IS3
  tidak dihapus migrasi (pembersihan operasional).
  """
  use Ecto.Migration

  # Daftar event sesudah FR-22 (migrasi 20261228180000).
  @old_event_types ~w(
    overtime_pending_supervisor overtime_pending_hr overtime_approved_supervisor overtime_rejected_supervisor
    overtime_approved_hr overtime_rejected_hr leave_pending_supervisor leave_pending_hr
    leave_approved_supervisor leave_rejected_supervisor leave_approved_hr leave_rejected_hr
    correction_submitted correction_approved correction_rejected payslip_published
    payroll_cutoff contract_expiring probation_expiring document_expiring
    carryover_expiring carryover_expiring_summary daily21_alert queue_reminder
    recruitment_application_created recruitment_stage_changed recruitment_interview_scheduled recruitment_interview_note
    recruitment_offer_decided recruitment_converted appraisal_cycle_opened appraisal_participant_added
    appraisal_goals_submitted appraisal_goals_decided appraisal_goals_reopened appraisal_self_submitted
    appraisal_supervisor_submitted appraisal_returned_to_supervisor appraisal_rater_replaced appraisal_published
    appraisal_reopened appraisal_deadline_reminder appraisal_late_filling appraisal_not_rated
    appraisal_cycle_closed training_registered training_waitlisted training_promoted
    training_registration_cancelled training_session_changed
    training_session_cancelled training_session_reminder
    training_completion_recorded training_certificate_archived training_compliance_summary onboarding_started
    onboarding_start_failed onboarding_task_completed onboarding_task_skipped onboarding_task_reopened
    onboarding_auto_task_completed onboarding_completed onboarding_cancelled onboarding_reopened
    onboarding_task_reminder onboarding_overdue_summary offboarding_started offboarding_task_completed
    offboarding_task_skipped offboarding_task_reopened offboarding_auto_task_completed offboarding_completed
    offboarding_cancelled offboarding_reopened offboarding_task_reminder offboarding_overdue_summary
    offboarding_account_deactivated offboarding_employee_deactivated shift_swap_requested shift_swap_offer_claimed
    shift_swap_counterpart_approved shift_swap_counterpart_rejected shift_swap_pending_approval shift_swap_approved
    shift_swap_rejected shift_swap_cancelled shift_swap_expired shift_swap_reminder
    k3_report_created k3_escalation k3_report_triaged k3_report_closed
    k3_report_rejected k3_capa_assigned k3_capa_verification_rejected k3_reminder
    payroll_run_submitted payroll_run_approved payroll_run_rejected payroll_run_withdrawn
    payroll_rates_changed tax_completeness_summary correction_queue_weekly_summary
    leave_cancelled leave_evidence_reminder
    leave_maternity_start_reminder leave_return_reminder leave_dates_changed
    bpjs_recap_reminder
    thr_run_submitted thr_run_approved thr_run_rejected
    thr_payslip_published thr_reminder
  )

  @new_event_types ~w(
    reimbursement_pending_supervisor reimbursement_pending_hr
    reimbursement_approved_supervisor reimbursement_approved
    reimbursement_rejected reimbursement_paid reimbursement_cancelled
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus', 'thr')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus', 'thr', 'reimbursement')"

  defp sql_list(values), do: Enum.map_join(values, ", ", &("'" <> &1 <> "'"))

  def up do
    create table(:reimbursement_categories) do
      add :name, :string, null: false
      add :active, :boolean, null: false, default: true
      # Kosong = tanpa batas (tidak dikarang, OI-79).
      add :max_per_claim, :bigint
      add :max_per_month, :bigint
      # Default tidak kena pajak: berbukti riil (konfirmasi HR/ahli
      # untuk kategori berbatasan kenikmatan, OI-83).
      add :taxable, :boolean, null: false, default: false
      add :requires_supervisor, :boolean, null: false, default: true
      add :sort_order, :integer, null: false, default: 0
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:reimbursement_categories, [:name],
             name: :reimbursement_categories_name_unique
           )

    create constraint(:reimbursement_categories, :reimbursement_categories_limits_positive,
             check:
               "(max_per_claim IS NULL OR max_per_claim > 0) AND " <>
                 "(max_per_month IS NULL OR max_per_month > 0)"
           )

    create table(:reimbursement_claims) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      # Kategori boleh dihapus HR bila belum dipakai; klaim lama
      # membaca snapshot nama/pajak/atasan di bawah.
      add :category_id, references(:reimbursement_categories, on_delete: :nilify_all)
      add :category_name, :string, null: false
      add :taxable, :boolean, null: false, default: false
      add :requires_supervisor, :boolean, null: false, default: true
      # Atasan snapshot saat pengajuan (pola cuti/lembur).
      add :supervisor_id, references(:employees, on_delete: :nilify_all)
      # Wajib atasan tetapi karyawan tidak punya atasan -> HR
      # penanda "Tanpa atasan".
      add :supervisor_missing, :boolean, null: false, default: false

      add :expense_date, :date, null: false
      add :amount, :bigint, null: false
      add :approved_amount, :bigint
      add :purpose, :text, null: false
      # menunggu_atasan | menunggu_hr | disetujui | cair |
      # ditolak | dibatalkan
      add :status, :string, null: false
      add :input_by_hr, :boolean, null: false, default: false
      add :submitted_by_id, references(:users, on_delete: :nilify_all)
      add :supervisor_decided_by_id, references(:users, on_delete: :nilify_all)
      add :supervisor_decided_at, :utc_datetime
      add :hr_decided_by_id, references(:users, on_delete: :nilify_all)
      add :hr_decided_at, :utc_datetime
      add :rejection_reason, :text
      # Alasan setujui sebagian (nominal disetujui < diajukan).
      add :partial_reason, :text

      # payroll | transfer_manual (dipilih HR saat menyetujui,
      # default payroll); kosong sebelum disetujui.
      add :payout_method, :string
      add :paid_on, :date
      # Metode/catatan transfer manual (mis. transfer bank).
      add :payout_note, :string
      add :paid_by_id, references(:users, on_delete: :nilify_all)
      add :paid_payroll_run_id, references(:payroll_runs, on_delete: :nilify_all)

      # Bukti struk wajib: IS3 privat jalur dokumen FR-11.
      add :receipt_storage_key, :string, null: false
      add :receipt_filename, :string, null: false
      add :receipt_content_type, :string, null: false
      add :receipt_byte_size, :bigint, null: false
      add :receipt_sha256, :string, null: false

      # Bukti transfer manual opsional.
      add :proof_storage_key, :string
      add :proof_filename, :string
      add :proof_content_type, :string
      add :proof_byte_size, :bigint
      add :proof_sha256, :string

      timestamps(type: :utc_datetime)
    end

    create index(:reimbursement_claims, [:employee_id, :inserted_at])
    create index(:reimbursement_claims, [:status, :inserted_at])
    create index(:reimbursement_claims, [:supervisor_id, :status])
    create index(:reimbursement_claims, [:category_id])
    create index(:reimbursement_claims, [:expense_date])

    # Anti dobel struk lintas pemilik selama klaim hidup;
    # klaim ditolak/dibatalkan membebaskan hash untuk pengajuan
    # ulang yang sah.
    create unique_index(:reimbursement_claims, [:receipt_sha256],
             name: :reimbursement_claims_receipt_sha256_unique,
             where: "status NOT IN ('ditolak', 'dibatalkan')"
           )

    create constraint(:reimbursement_claims, :reimbursement_claims_status_valid,
             check:
               "status IN ('menunggu_atasan', 'menunggu_hr', 'disetujui', " <>
                 "'cair', 'ditolak', 'dibatalkan')"
           )

    create constraint(:reimbursement_claims, :reimbursement_claims_amounts_valid,
             check:
               "amount > 0 AND (approved_amount IS NULL OR " <>
                 "(approved_amount > 0 AND approved_amount <= amount))"
           )

    create constraint(:reimbursement_claims, :reimbursement_claims_payout_method_valid,
             check: "payout_method IS NULL OR payout_method IN ('payroll', 'transfer_manual')"
           )

    create table(:reimbursement_claim_history) do
      add :claim_id, references(:reimbursement_claims, on_delete: :delete_all), null: false
      add :event, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :reason, :text
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:reimbursement_claim_history, [:claim_id, :inserted_at])

    create table(:reimbursement_access_logs) do
      add :claim_id, references(:reimbursement_claims, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :nilify_all)
      add :employee_name, :string
      add :employee_code, :string
      # bukti | bukti_transfer
      add :kind, :string, null: false
      # lihat | unduh
      add :action, :string, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:reimbursement_access_logs, [:claim_id, :inserted_at])
    create index(:reimbursement_access_logs, [:inserted_at])

    # --- Cair via payroll: baris penyesuaian otomatis ---
    alter table(:payroll_adjustments) do
      add :reimbursement_claim_id, references(:reimbursement_claims, on_delete: :restrict)
    end

    create unique_index(:payroll_adjustments, [:reimbursement_claim_id],
             name: :payroll_adjustments_reimbursement_claim_unique,
             where: "reimbursement_claim_id IS NOT NULL"
           )

    execute("ALTER TABLE payroll_adjustments DROP CONSTRAINT payroll_adjustments_category_valid")

    execute("""
    ALTER TABLE payroll_adjustments ADD CONSTRAINT payroll_adjustments_category_valid
    CHECK (category IN ('rapel', 'bonus_insentif', 'potongan_lain',
                         'koreksi_periode_lalu', 'lainnya', 'thr', 'reimbursement'))
    """)

    # --- Notifikasi kategori reimbursement + event baru ---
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

    event_types_sql = sql_list(@old_event_types ++ @new_event_types)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{event_types_sql}))
    """)

    # --- Permission baru 43 -> 45: System Admin + HR live +
    # role contoh Finance bila ada (resep, bisa dicabut) ---
    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('reimbursement.manage'), ('loans.manage')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr', 'finance')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute(
      "DELETE FROM role_permissions WHERE permission IN ('reimbursement.manage', 'loans.manage')"
    )

    execute("DELETE FROM notifications WHERE category = 'reimbursement'")
    execute("DELETE FROM notification_preferences WHERE category = 'reimbursement'")
    execute("DELETE FROM notifications WHERE event_type IN (#{sql_list(@new_event_types)})")

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{sql_list(@old_event_types)}))
    """)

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

    # Baris penyesuaian reimbursement tidak ditampung constraint lama.
    execute(
      "DELETE FROM payroll_adjustments WHERE category = 'reimbursement' " <>
        "OR reimbursement_claim_id IS NOT NULL"
    )

    execute("ALTER TABLE payroll_adjustments DROP CONSTRAINT payroll_adjustments_category_valid")

    execute("""
    ALTER TABLE payroll_adjustments ADD CONSTRAINT payroll_adjustments_category_valid
    CHECK (category IN ('rapel', 'bonus_insentif', 'potongan_lain',
                         'koreksi_periode_lalu', 'lainnya', 'thr'))
    """)

    drop index(:payroll_adjustments, [:reimbursement_claim_id],
           name: :payroll_adjustments_reimbursement_claim_unique
         )

    alter table(:payroll_adjustments) do
      remove :reimbursement_claim_id
    end

    drop table(:reimbursement_access_logs)
    drop table(:reimbursement_claim_history)
    drop table(:reimbursement_claims)
    drop table(:reimbursement_categories)
  end
end
