defmodule Hris.Repo.Migrations.Sprint24Fr25Kasbon do
  @moduledoc """
  Sprint 24 tahap 2 FR-25 kasbon/pinjaman karyawan (spesifikasi
  30 Des 2026 + default usulan, disetujui Riszkhy): konfigurasi
  batas HR kosong = belum dikonfigurasi (OI-81 tidak dikarang),
  pengajuan + persetujuan dua orang (periksa != setujui cair),
  kesepakatan tertulis (persetujuan aplikasi + ringkasan unduhan,
  unggah tanda tangan opsional; mode wajib konfigurasi HR,
  [konfirmasi HR/ahli] OI-83), pencairan manual, cicilan otomatis
  baris penyesuaian kategori `cicilan_kasbon` pengurang tidak kena
  pajak, batas 50% PP 36/2021 Pasal 65 keras (flag `pasal63` pada
  penyesuaian: kosong = bawaan kategori, `potongan_lain` dianggap
  Pasal 63 sampai HR menandai lain, cicilan kasbon selalu),
  pelunasan dipercepat, penghapusan berpersetujuan kedua,
  penyelesaian offboarding tercatat. Tanpa bunga (OI-82).
  Permission `loans.manage` sudah ada tahap 1 (45, tidak ditambah).
  Kategori notifikasi baru `kasbon` + event kasbon.

  Rollback: notifikasi kasbon + baris penyesuaian cicilan kasbon
  dibuang (constraint lama tidak menampungnya), kolom
  `pasal63`/`loan_repayment_id` dibuang, tabel kasbon dibuang;
  data lama lain tidak disentuh. Objek bukti di IS3 tidak dihapus
  migrasi (pembersihan operasional).
  """
  use Ecto.Migration

  # Daftar event sesudah FR-24 tahap 1 (migrasi 20261230100000).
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
    reimbursement_pending_supervisor reimbursement_pending_hr
    reimbursement_approved_supervisor reimbursement_approved
    reimbursement_rejected reimbursement_paid reimbursement_cancelled
  )

  @new_event_types ~w(
    loan_submitted loan_reviewed loan_approved loan_rejected
    loan_agreement_done loan_disbursed loan_cancelled
    loan_installment_capped loan_overdue_schedule loan_paid_off
    loan_writeoff_requested loan_writeoff_approved
    loan_exit_settlement
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus', 'thr', 'reimbursement')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus', 'thr', 'reimbursement', 'kasbon')"

  defp sql_list(values), do: Enum.map_join(values, ", ", &("'" <> &1 <> "'"))

  def up do
    # --- Konfigurasi batas kasbon (singleton, kosong = belum
    # dikonfigurasi, tampil jujur; angka perusahaan OI-81) ---
    create table(:loan_configs) do
      add :singleton_key, :string, null: false, default: "default"
      add :max_amount, :bigint
      # Maks kelipatan gaji pokok (boleh desimal, mis. 1.5).
      add :max_salary_multiple, :decimal
      add :max_tenor_months, :integer
      add :min_tenure_months, :integer
      add :max_active_loans, :integer
      # aplikasi | tanda_tangan | keduanya (default persetujuan
      # aplikasi + arsip ringkasan, [konfirmasi HR/ahli] OI-83).
      add :agreement_mode, :string, null: false, default: "aplikasi"
      add :updated_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:loan_configs, [:singleton_key], name: :loan_configs_singleton_unique)

    create constraint(:loan_configs, :loan_configs_limits_valid,
             check:
               "(max_amount IS NULL OR max_amount > 0) AND " <>
                 "(max_salary_multiple IS NULL OR max_salary_multiple > 0) AND " <>
                 "(max_tenor_months IS NULL OR max_tenor_months > 0) AND " <>
                 "(min_tenure_months IS NULL OR min_tenure_months >= 0) AND " <>
                 "(max_active_loans IS NULL OR max_active_loans > 0) AND " <>
                 "agreement_mode IN ('aplikasi', 'tanda_tangan', 'keduanya')"
           )

    execute("""
    INSERT INTO loan_configs (singleton_key, agreement_mode, inserted_at, updated_at)
    VALUES ('default', 'aplikasi', now(), now())
    ON CONFLICT (singleton_key) DO NOTHING
    """)

    create table(:employee_loans) do
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :amount, :bigint, null: false
      # Alasan wajib; hanya loans.manage + pemilik (atasan tidak).
      add :reason, :text, null: false
      add :tenor_months, :integer, null: false
      # Usulan mulai potong: tanggal gajian (25) periode pertama.
      add :start_period, :date, null: false
      # menunggu_pemeriksaan | menunggu_persetujuan |
      # menunggu_kesepakatan | siap_cair | aktif |
      # menunggak_jadwal | lunas | ditolak | dibatalkan |
      # dihapuskan
      add :status, :string, null: false
      add :input_by_hr, :boolean, null: false, default: false
      add :submitted_by_id, references(:users, on_delete: :nilify_all)

      # Persetujuan dua orang: pemeriksa != penyetuju cair,
      # anti persetujuan kasbon sendiri.
      add :reviewed_by_id, references(:users, on_delete: :nilify_all)
      add :reviewed_at, :utc_datetime
      add :approved_by_id, references(:users, on_delete: :nilify_all)
      add :approved_at, :utc_datetime
      # Nominal/tenor disetujui (boleh diubah penyetuju beralasan;
      # jadwal dihitung ulang). Kosong sebelum disetujui.
      add :approved_amount, :bigint
      add :approved_tenor_months, :integer
      add :change_reason, :text
      add :rejection_reason, :text

      # Kesepakatan tertulis: mode snapshot saat disetujui,
      # persetujuan aplikasi siapa/kapan, tanda tangan basah
      # opsional jalur dokumen (IS3 privat).
      add :agreement_mode, :string
      add :agreement_agreed_by_id, references(:users, on_delete: :nilify_all)
      add :agreement_agreed_at, :utc_datetime
      add :signature_storage_key, :string
      add :signature_filename, :string
      add :signature_content_type, :string
      add :signature_byte_size, :bigint
      add :signature_sha256, :string
      add :signature_uploaded_by_id, references(:users, on_delete: :nilify_all)
      add :signature_uploaded_at, :utc_datetime

      # Pencairan manual tercatat; aktif hanya sesudah cair.
      add :disbursed_on, :date
      add :disbursement_method, :string
      add :disbursed_by_id, references(:users, on_delete: :nilify_all)
      add :disbursement_proof_storage_key, :string
      add :disbursement_proof_filename, :string
      add :disbursement_proof_content_type, :string
      add :disbursement_proof_byte_size, :bigint
      add :disbursement_proof_sha256, :string

      # Sisa + progres cicilan (berkurang hanya run terbit /
      # pembayaran luar tercatat / penghapusan disetujui).
      add :outstanding_amount, :bigint, null: false, default: 0
      add :installments_paid_count, :integer, null: false, default: 0
      # Potong lebih besar run berikut (pelunasan dipercepat).
      add :extra_next_amount, :bigint, null: false, default: 0
      add :extra_next_reason, :text
      add :extra_next_by_id, references(:users, on_delete: :nilify_all)

      # Batal sebelum cair beralasan; sesudah cair hanya
      # lunas/dihapuskan berpersetujuan kedua. Tidak bisa hapus.
      add :cancelled_reason, :text
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_at, :utc_datetime
      add :writeoff_reason, :text
      add :writeoff_requested_by_id, references(:users, on_delete: :nilify_all)
      add :writeoff_requested_at, :utc_datetime
      add :writeoff_approved_by_id, references(:users, on_delete: :nilify_all)
      add :writeoff_approved_at, :utc_datetime

      # Penyelesaian saat keluar dicatat HR (tidak otomatis
      # memotong pesangon/kompensasi).
      add :exit_settlement_choice, :string
      add :exit_settlement_note, :text
      add :exit_settlement_by_id, references(:users, on_delete: :nilify_all)
      add :exit_settlement_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:employee_loans, [:employee_id, :inserted_at])
    create index(:employee_loans, [:status, :inserted_at])

    create constraint(:employee_loans, :employee_loans_status_valid,
             check:
               "status IN ('menunggu_pemeriksaan', 'menunggu_persetujuan', " <>
                 "'menunggu_kesepakatan', 'siap_cair', 'aktif', " <>
                 "'menunggak_jadwal', 'lunas', 'ditolak', 'dibatalkan', 'dihapuskan')"
           )

    create constraint(:employee_loans, :employee_loans_amounts_valid,
             check:
               "amount > 0 AND tenor_months > 0 AND amount >= tenor_months AND " <>
                 "(approved_amount IS NULL OR approved_amount > 0) AND " <>
                 "(approved_tenor_months IS NULL OR approved_tenor_months > 0) AND " <>
                 "(approved_amount IS NULL OR approved_tenor_months IS NULL OR " <>
                 "approved_amount >= approved_tenor_months) AND " <>
                 "outstanding_amount >= 0 AND installments_paid_count >= 0 AND " <>
                 "extra_next_amount >= 0"
           )

    create constraint(:employee_loans, :employee_loans_agreement_mode_valid,
             check:
               "agreement_mode IS NULL OR " <>
                 "agreement_mode IN ('aplikasi', 'tanda_tangan', 'keduanya')"
           )

    create constraint(:employee_loans, :employee_loans_exit_choice_valid,
             check:
               "exit_settlement_choice IS NULL OR exit_settlement_choice IN " <>
                 "('potong_terakhir', 'tunai_transfer', 'jadwal_lanjut', 'dihapuskan')"
           )

    # --- Pembayaran/cicilan: satu baris per cicilan payroll
    # (menunggu di run draf -> terbit saat run terbit, dilepas
    # bila run batal/hapus/dikecualikan), pembayaran luar slip,
    # dan penghapusan. Sisa berkurang hanya status terbit. ---
    create table(:loan_repayments) do
      add :loan_id, references(:employee_loans, on_delete: :restrict), null: false
      # cicilan_payroll | pembayaran_luar | penghapusan
      add :kind, :string, null: false
      # menunggu | terbit | dilepas
      add :status, :string, null: false
      # Nominal terpotong/terbayar (cicilan menunggu: nominal
      # sesudah batas 50%, bisa 0 bila ruang batas habis).
      add :amount, :bigint, null: false, default: 0
      # Nominal jadwal sebelum batas 50% (cicilan payroll).
      add :planned_amount, :bigint
      add :capped, :boolean, null: false, default: false
      add :cap_shortfall, :bigint, null: false, default: 0
      add :installment_number, :integer
      add :period_payday, :date
      add :payroll_run_id, references(:payroll_runs, on_delete: :nilify_all)
      add :paid_on, :date
      add :method, :string
      add :note, :text
      add :recorded_by_id, references(:users, on_delete: :nilify_all)
      add :proof_storage_key, :string
      add :proof_filename, :string
      add :proof_content_type, :string
      add :proof_byte_size, :bigint
      add :proof_sha256, :string

      timestamps(type: :utc_datetime)
    end

    create index(:loan_repayments, [:loan_id, :inserted_at])
    create index(:loan_repayments, [:payroll_run_id])
    create index(:loan_repayments, [:status, :period_payday])

    # Satu cicilan menunggu per kasbon: tidak pernah masuk dua run.
    create unique_index(:loan_repayments, [:loan_id],
             name: :loan_repayments_one_waiting_installment,
             where: "kind = 'cicilan_payroll' AND status = 'menunggu'"
           )

    create constraint(:loan_repayments, :loan_repayments_kind_status_valid,
             check:
               "kind IN ('cicilan_payroll', 'pembayaran_luar', 'penghapusan') AND " <>
                 "status IN ('menunggu', 'terbit', 'dilepas') AND amount >= 0 AND " <>
                 "(planned_amount IS NULL OR planned_amount > 0) AND cap_shortfall >= 0"
           )

    create table(:loan_history) do
      add :loan_id, references(:employee_loans, on_delete: :delete_all), null: false
      add :event, :string, null: false
      add :from_status, :string
      add :to_status, :string
      add :reason, :text
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:loan_history, [:loan_id, :inserted_at])

    create table(:loan_access_logs) do
      add :loan_id, references(:employee_loans, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :nilify_all)
      add :employee_name, :string
      add :employee_code, :string
      # kesepakatan | tanda_tangan | bukti_cair | bukti_bayar
      add :kind, :string, null: false
      # lihat | unduh
      add :action, :string, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:loan_access_logs, [:loan_id, :inserted_at])
    create index(:loan_access_logs, [:inserted_at])

    # --- Cicilan via payroll + flag Pasal 63 pada penyesuaian ---
    alter table(:payroll_adjustments) do
      add :loan_repayment_id, references(:loan_repayments, on_delete: :nilify_all)
      # Kosong = bawaan kategori (potongan_lain + cicilan_kasbon
      # dianggap Pasal 63); true/false = tanda eksplisit HR.
      # Cicilan kasbon selalu Pasal 63 apa pun flag-nya.
      add :pasal63, :boolean
    end

    create unique_index(:payroll_adjustments, [:loan_repayment_id],
             name: :payroll_adjustments_loan_repayment_unique,
             where: "loan_repayment_id IS NOT NULL"
           )

    execute("ALTER TABLE payroll_adjustments DROP CONSTRAINT payroll_adjustments_category_valid")

    execute("""
    ALTER TABLE payroll_adjustments ADD CONSTRAINT payroll_adjustments_category_valid
    CHECK (category IN ('rapel', 'bonus_insentif', 'potongan_lain',
                         'koreksi_periode_lalu', 'lainnya', 'thr',
                         'reimbursement', 'cicilan_kasbon'))
    """)

    # --- Notifikasi kategori kasbon + event baru ---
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
  end

  def down do
    execute("DELETE FROM notifications WHERE category = 'kasbon'")
    execute("DELETE FROM notification_preferences WHERE category = 'kasbon'")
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

    # Baris penyesuaian cicilan kasbon tidak ditampung constraint lama.
    execute(
      "DELETE FROM payroll_adjustments WHERE category = 'cicilan_kasbon' " <>
        "OR loan_repayment_id IS NOT NULL"
    )

    execute("ALTER TABLE payroll_adjustments DROP CONSTRAINT payroll_adjustments_category_valid")

    execute("""
    ALTER TABLE payroll_adjustments ADD CONSTRAINT payroll_adjustments_category_valid
    CHECK (category IN ('rapel', 'bonus_insentif', 'potongan_lain',
                         'koreksi_periode_lalu', 'lainnya', 'thr', 'reimbursement'))
    """)

    drop index(:payroll_adjustments, [:loan_repayment_id],
           name: :payroll_adjustments_loan_repayment_unique
         )

    alter table(:payroll_adjustments) do
      remove :loan_repayment_id
      remove :pasal63
    end

    drop table(:loan_access_logs)
    drop table(:loan_history)
    drop table(:loan_repayments)
    drop table(:employee_loans)
    drop table(:loan_configs)
  end
end
