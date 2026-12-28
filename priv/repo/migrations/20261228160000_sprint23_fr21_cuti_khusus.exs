defmodule Hris.Repo.Migrations.Sprint23Fr21CutiKhusus do
  @moduledoc """
  Sprint 23 FR-21 cuti khusus (default usulan spesifikasi 28 Des 2026,
  disetujui Riszkhy): 10 jenis baru, konfigurasi per jenis ter-seed
  idempoten + riwayat, snapshot aturan di pengajuan, status bukti,
  perpanjangan tertaut, tahap upah, penanda diajukan sesudah kejadian,
  pembatalan, riwayat pengajuan, kategori notifikasi `cuti_khusus`.
  Tanpa permission baru (tetap 43).

  Default melahirkan 90 hari = UU 13/2003 Pasal 82 (1,5 + 1,5 bulan).
  Perpanjangan/tahap upah UU 4/2024 (UU KIA) ditandai
  [konfirmasi HR/ahli] di UI, bukan fakta kebijakan perusahaan.

  Rollback: pengajuan cuti khusus + notifikasi kategori baru dibuang
  (constraint lama tidak bisa menampungnya), kolom/tabel baru dibuang,
  status dibatalkan tidak ada lagi.
  """
  use Ecto.Migration

  @special_types ~w(
    melahirkan keguguran pendampingan_persalinan pendampingan_keguguran
    menikah menikahkan_anak mengkhitankan_anak membaptiskan_anak
    berduka_keluarga_inti berduka_serumah
  )
  @all_types ~w(tahunan sakit izin_mendadak) ++ @special_types

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus')"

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
  )

  @new_event_types ~w(
    leave_cancelled leave_evidence_reminder
    leave_maternity_start_reminder leave_return_reminder leave_dates_changed
  )

  # {jenis, maks hari, bukti wajib di depan, jalur persetujuan}
  @seed_configs [
    {"melahirkan", 90, true, "atasan_hr"},
    {"keguguran", 45, true, "atasan_hr"},
    {"pendampingan_persalinan", 2, false, "atasan_saja"},
    {"pendampingan_keguguran", 2, false, "atasan_saja"},
    {"menikah", 3, false, "atasan_hr"},
    {"menikahkan_anak", 2, false, "atasan_hr"},
    {"mengkhitankan_anak", 2, false, "atasan_hr"},
    {"membaptiskan_anak", 2, false, "atasan_hr"},
    {"berduka_keluarga_inti", 2, false, "atasan_saja"},
    {"berduka_serumah", 1, false, "atasan_saja"}
  ]

  defp sql_list(values), do: Enum.map_join(values, ", ", &("'" <> &1 <> "'"))

  def up do
    # --- Kolom baru pengajuan ---
    alter table(:leave_requests) do
      add :config_snapshot, :map, null: false, default: %{}
      add :evidence_status, :string, null: false, default: "tidak_wajib"
      add :parent_request_id, references(:leave_requests, on_delete: :nilify_all)
      add :pay_stage, :map, null: false, default: %{}
      add :submitted_late, :boolean, null: false, default: false
      add :agreed_extra_days, :integer, null: false, default: 0
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_by_id, references(:users, on_delete: :nilify_all)
      add :cancelled_at, :utc_datetime
      add :cancellation_reason, :string
    end

    # Pengajuan lama: sakit berlampiran = bukti lengkap.
    execute("""
    UPDATE leave_requests SET evidence_status = 'lengkap'
    WHERE attachment_key IS NOT NULL
    """)

    execute("ALTER TABLE leave_requests DROP CONSTRAINT leave_requests_type_must_be_valid")

    execute("""
    ALTER TABLE leave_requests ADD CONSTRAINT leave_requests_type_must_be_valid
    CHECK (leave_type IN (#{sql_list(@all_types)}))
    """)

    execute("ALTER TABLE leave_requests DROP CONSTRAINT leave_requests_status_must_be_valid")

    execute("""
    ALTER TABLE leave_requests ADD CONSTRAINT leave_requests_status_must_be_valid
    CHECK (status IN ('menunggu_atasan', 'menunggu_hr', 'disetujui', 'ditolak', 'dibatalkan'))
    """)

    create constraint(:leave_requests, :leave_requests_evidence_status_must_be_valid,
             check: "evidence_status IN ('lengkap', 'menyusul', 'tidak_wajib')"
           )

    create constraint(:leave_requests, :leave_requests_agreed_extra_days_valid,
             check: "agreed_extra_days BETWEEN 0 AND 3"
           )

    create constraint(:leave_requests, :leave_requests_cancellation_reason_required,
             check:
               "status <> 'dibatalkan' OR (cancellation_reason IS NOT NULL AND btrim(cancellation_reason) <> '')"
           )

    # Tumpang tindih: yang ditolak/dibatalkan tidak menghalangi.
    execute("ALTER TABLE leave_requests DROP CONSTRAINT leave_requests_no_overlap")

    execute("""
    ALTER TABLE leave_requests
    ADD CONSTRAINT leave_requests_no_overlap
    EXCLUDE USING gist (
      employee_id WITH =,
      daterange(start_date, end_date, '[]') WITH &&
    )
    WHERE (status NOT IN ('ditolak', 'dibatalkan'))
    """)

    create index(:leave_requests, [:parent_request_id])
    create index(:leave_requests, [:evidence_status])

    # --- Konfigurasi per jenis + riwayat ---
    create table(:leave_type_configs) do
      add :leave_type, :string, null: false
      add :max_days, :integer, null: false
      add :paid, :boolean, null: false, default: true
      # Bukti wajib di depan (memblokir pengajuan); bila false bukti
      # boleh menyusul dengan status terlihat HR.
      add :evidence_required, :boolean, null: false, default: false
      # atasan_hr | atasan_saja
      add :approval_flow, :string, null: false, default: "atasan_hr"
      add :active, :boolean, null: false, default: true
      add :effective_from, :date, null: false
      add :updated_by_id, references(:users, on_delete: :nilify_all)
      add :change_reason, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:leave_type_configs, [:leave_type])

    create constraint(:leave_type_configs, :leave_type_configs_type_must_be_valid,
             check: "leave_type IN (#{sql_list(@special_types)})"
           )

    create constraint(:leave_type_configs, :leave_type_configs_values_valid,
             check: "max_days BETWEEN 1 AND 365 AND approval_flow IN ('atasan_hr', 'atasan_saja')"
           )

    create table(:leave_type_config_history) do
      add :leave_type, :string, null: false
      add :old_values, :map, null: false, default: %{}
      add :new_values, :map, null: false, default: %{}
      add :reason, :string, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:leave_type_config_history, [:leave_type, :inserted_at])

    # Seed idempoten: tidak menimpa konfigurasi yang sudah diubah HR.
    for {leave_type, max_days, evidence_required, approval_flow} <- @seed_configs do
      execute("""
      INSERT INTO leave_type_configs
        (leave_type, max_days, paid, evidence_required, approval_flow, active,
         effective_from, inserted_at, updated_at)
      VALUES ('#{leave_type}', #{max_days}, true, #{evidence_required},
              '#{approval_flow}', true, CURRENT_DATE, now(), now())
      ON CONFLICT (leave_type) DO NOTHING
      """)
    end

    # --- Riwayat pengajuan (ubah tanggal, batal, bukti, keputusan) ---
    create table(:leave_request_history) do
      add :leave_request_id, references(:leave_requests, on_delete: :delete_all), null: false
      add :action, :string, null: false
      add :detail, :string
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:leave_request_history, [:leave_request_id, :inserted_at])

    # --- Notifikasi kategori cuti_khusus + event baru ---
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

    event_types_sql =
      Enum.map_join(@old_event_types ++ @new_event_types, ", ", &("'" <> &1 <> "'"))

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{event_types_sql}))
    """)
  end

  def down do
    execute("DELETE FROM notifications WHERE category = 'cuti_khusus'")
    execute("DELETE FROM notification_preferences WHERE category = 'cuti_khusus'")
    execute("DELETE FROM notifications WHERE event_type IN (#{sql_list(@new_event_types)})")

    old_event_types_sql = Enum.map_join(@old_event_types, ", ", &("'" <> &1 <> "'"))

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{old_event_types_sql}))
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

    drop table(:leave_request_history)
    drop table(:leave_type_config_history)
    drop table(:leave_type_configs)

    # Pengajuan cuti khusus/dibatalkan tidak bisa ditampung constraint lama.
    execute("DELETE FROM leave_requests WHERE leave_type IN (#{sql_list(@special_types)})")
    execute("DELETE FROM leave_requests WHERE status = 'dibatalkan'")

    execute("ALTER TABLE leave_requests DROP CONSTRAINT leave_requests_no_overlap")

    execute("""
    ALTER TABLE leave_requests
    ADD CONSTRAINT leave_requests_no_overlap
    EXCLUDE USING gist (
      employee_id WITH =,
      daterange(start_date, end_date, '[]') WITH &&
    )
    WHERE (status <> 'ditolak')
    """)

    drop constraint(:leave_requests, :leave_requests_cancellation_reason_required)
    drop constraint(:leave_requests, :leave_requests_agreed_extra_days_valid)
    drop constraint(:leave_requests, :leave_requests_evidence_status_must_be_valid)

    execute("ALTER TABLE leave_requests DROP CONSTRAINT leave_requests_status_must_be_valid")

    execute("""
    ALTER TABLE leave_requests ADD CONSTRAINT leave_requests_status_must_be_valid
    CHECK (status IN ('menunggu_atasan', 'menunggu_hr', 'disetujui', 'ditolak'))
    """)

    execute("ALTER TABLE leave_requests DROP CONSTRAINT leave_requests_type_must_be_valid")

    execute("""
    ALTER TABLE leave_requests ADD CONSTRAINT leave_requests_type_must_be_valid
    CHECK (leave_type IN ('tahunan', 'sakit', 'izin_mendadak'))
    """)

    alter table(:leave_requests) do
      remove :cancellation_reason
      remove :cancelled_at
      remove :cancelled_by_id
      remove :created_by_id
      remove :agreed_extra_days
      remove :submitted_late
      remove :pay_stage
      remove :parent_request_id
      remove :evidence_status
      remove :config_snapshot
    end
  end
end
