defmodule Hris.Repo.Migrations.Sprint23Fr23RekapBpjs do
  @moduledoc """
  Sprint 23 FR-23 rekap BPJS untuk pembayaran (default usulan
  spesifikasi 28 Des 2026 §5): `bpjs_recaps` per run payroll
  terbit per lembaga (Kesehatan/Ketenagakerjaan) menyimpan HANYA
  status terbayar manual + tanggal/pelaku/catatan/bukti privat +
  snapshot total saat ditandai terbayar — angka rekap selalu
  dibaca dari rincian `bpjs_*` slip terbit, tidak disalin.
  `bpjs_recap_history` audit tandai terbayar/batal beralasan/
  unggah-lihat-unduh bukti. Event notifikasi pengingat
  `bpjs_recap_reminder` (kategori `payroll` yang sudah ada).
  Tanpa permission baru (tetap 43): lihat `payroll.view`/
  `payroll.manage`, tandai/batal `payroll.manage`, ekspor
  `reports.export_payroll`.

  Rollback: notifikasi pengingat BPJS dibuang (constraint lama
  tidak bisa menampungnya), tabel rekap + riwayat dibuang; run/
  slip terbit lama tidak disentuh.
  """
  use Ecto.Migration

  # Daftar event sesudah FR-21 (migrasi 20261228160000).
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
    training_registration_cancelled training_session_changed training_session_cancelled training_session_reminder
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
  )

  defp sql_list(values), do: Enum.map_join(values, ", ", &("'" <> &1 <> "'"))

  def up do
    create table(:bpjs_recaps) do
      add :payroll_run_id, references(:payroll_runs, on_delete: :restrict), null: false
      # kesehatan | ketenagakerjaan
      add :institution, :string, null: false
      # belum_dibayar | terbayar
      add :status, :string, null: false, default: "belum_dibayar"
      add :paid_on, :date
      add :paid_by_id, references(:users, on_delete: :nilify_all)
      # Catatan bebas (nomor billing/VA boleh dicatat di sini).
      add :note, :string
      # Dicatat susulan: pembayaran sudah terjadi sebelum dicatat
      # (rekap periode lama ditandai retroaktif).
      add :recorded_late, :boolean, null: false, default: false
      # Bukti bayar privat (storage yang sama dengan dokumen,
      # hanya disajikan controller terautentikasi + audit).
      add :proof_storage_key, :string
      add :proof_filename, :string
      add :proof_content_type, :string
      add :proof_byte_size, :integer
      # Snapshot total lembaga + rekap saat ditandai terbayar,
      # untuk deteksi selisih sesudahnya.
      add :totals_snapshot, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:bpjs_recaps, [:payroll_run_id, :institution],
             name: :bpjs_recaps_run_institution_unique
           )

    create index(:bpjs_recaps, [:status])

    create constraint(:bpjs_recaps, :bpjs_recaps_institution_must_be_valid,
             check: "institution IN ('kesehatan', 'ketenagakerjaan')"
           )

    create constraint(:bpjs_recaps, :bpjs_recaps_status_must_be_valid,
             check: "status IN ('belum_dibayar', 'terbayar')"
           )

    create constraint(:bpjs_recaps, :bpjs_recaps_paid_fields_consistent,
             check:
               "(status = 'terbayar' AND paid_on IS NOT NULL AND paid_by_id IS NOT NULL) " <>
                 "OR (status = 'belum_dibayar' AND paid_on IS NULL AND paid_by_id IS NULL)"
           )

    create table(:bpjs_recap_history) do
      add :bpjs_recap_id, references(:bpjs_recaps, on_delete: :delete_all), null: false
      # terbayar | batal_terbayar | bukti_diunggah | bukti_dilihat | bukti_diunduh
      add :action, :string, null: false
      add :reason, :string
      add :detail, :map, null: false, default: %{}
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:bpjs_recap_history, [:bpjs_recap_id, :inserted_at])

    create constraint(:bpjs_recap_history, :bpjs_recap_history_action_must_be_valid,
             check:
               "action IN ('terbayar', 'batal_terbayar', 'bukti_diunggah', " <>
                 "'bukti_dilihat', 'bukti_diunduh')"
           )

    create constraint(:bpjs_recap_history, :bpjs_recap_history_cancel_reason_required,
             check: "action <> 'batal_terbayar' OR (reason IS NOT NULL AND btrim(reason) <> '')"
           )

    event_types_sql = sql_list(@old_event_types ++ ["bpjs_recap_reminder"])

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{event_types_sql}))
    """)
  end

  def down do
    execute("DELETE FROM notifications WHERE event_type = 'bpjs_recap_reminder'")

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{sql_list(@old_event_types)}))
    """)

    drop table(:bpjs_recap_history)
    drop table(:bpjs_recaps)
  end
end
