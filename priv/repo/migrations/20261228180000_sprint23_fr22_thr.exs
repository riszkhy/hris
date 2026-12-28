defmodule Hris.Repo.Migrations.Sprint23Fr22Thr do
  @moduledoc """
  Sprint 23 FR-22 THR (default usulan spesifikasi 28 Des 2026 §4,
  disetujui Riszkhy): run THR terpisah `thr_runs` (hari raya dari
  daftar usulan + lainnya, tahun, tanggal hari raya + tanggal bayar
  diisi HR — sistem tidak mengarang kalender hari raya, pengali
  default 1x), `thr_payslips` snapshot masa kerja/dasar upah/
  rumus/nominal hitungan vs final + baris belum berhak (<1 bulan)
  + penanda tambah manual pasca-PHK, `thr_run_approvals` riwayat
  maker-checker persis Sprint 22 (+ status bayar manual),
  `thr_run_exclusions` pengecualian penerima beralasan,
  `thr_payslip_corrections` audit koreksi nominal/dasar manual.

  Pajak: baris penyesuaian otomatis bernama "THR {hari raya}" di
  payroll bulanan bulan tanggal bayar memakai
  `payroll_adjustments.thr_payslip_id` (unik, anti dobel generate
  ulang) + `thr_tax_correction` (masuk bulan berikut karena
  payroll bulan pembayaran terbit/locked duluan) + kategori
  penyesuaian baru `thr`. Kategori notifikasi baru `thr` + event
  THR. Tanpa permission baru (tetap 43): payroll.view/manage/
  approve/publish + reports.export_payroll yang sudah ada.

  Rollback: notifikasi THR + baris penyesuaian THR dibuang
  (constraint lama tidak bisa menampungnya), tabel/kolom baru
  dibuang; run/slip payroll lama tidak disentuh selain itu.
  """
  use Ecto.Migration

  # Daftar event sesudah FR-23 (migrasi 20261228170000).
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
  )

  @new_event_types ~w(
    thr_run_submitted thr_run_approved thr_run_rejected
    thr_payslip_published thr_reminder
  )

  @old_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus')"
  @new_categories "('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', " <>
                    "'appraisal', 'pelatihan', 'onboarding', 'offboarding', " <>
                    "'tukar_shift', 'k3', 'payroll', 'cuti_khusus', 'thr')"

  defp sql_list(values), do: Enum.map_join(values, ", ", &("'" <> &1 <> "'"))

  def up do
    create table(:thr_runs) do
      # idul_fitri | idul_adha | natal | nyepi | waisak | imlek | lainnya
      add :holiday_key, :string, null: false
      # Nama tampil hari raya (untuk lainnya: teks bebas HR).
      add :holiday_name, :string, null: false
      add :year, :integer, null: false
      # Diisi HR, tidak dikarang sistem.
      add :holiday_date, :date, null: false
      # Default H-7 dari tanggal hari raya (diisi context bila kosong).
      add :payment_date, :date, null: false
      # Pengali kebijakan perusahaan, basis poin (10000 = 1x).
      add :multiplier_bp, :integer, null: false, default: 10_000
      # semua | daftar
      add :recipient_mode, :string, null: false, default: "semua"
      add :recipient_employee_ids, {:array, :integer}, null: false, default: []
      # draft | menunggu_persetujuan | disetujui | published
      add :status, :string, null: false, default: "draft"
      add :submitted_at, :utc_datetime
      add :approved_at, :utc_datetime
      add :published_at, :utc_datetime
      add :last_edited_at, :utc_datetime
      add :approval_totals, :map
      # Status bayar manual per run (transfer/tunai di luar sistem).
      add :payment_status, :string, null: false, default: "belum_dibayar"
      add :paid_on, :date
      add :payment_note, :string

      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :submitted_by_id, references(:users, on_delete: :nilify_all)
      add :approved_by_id, references(:users, on_delete: :nilify_all)
      add :published_by_id, references(:users, on_delete: :nilify_all)
      add :last_edited_by_id, references(:users, on_delete: :nilify_all)
      add :paid_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:thr_runs, [:holiday_date])
    create index(:thr_runs, [:status])
    create index(:thr_runs, [:year, :holiday_key])

    create constraint(:thr_runs, :thr_runs_holiday_key_valid,
             check:
               "holiday_key IN ('idul_fitri', 'idul_adha', 'natal', 'nyepi', " <>
                 "'waisak', 'imlek', 'lainnya')"
           )

    create constraint(:thr_runs, :thr_runs_status_valid,
             check: "status IN ('draft', 'menunggu_persetujuan', 'disetujui', 'published')"
           )

    create constraint(:thr_runs, :thr_runs_recipient_mode_valid,
             check: "recipient_mode IN ('semua', 'daftar')"
           )

    create constraint(:thr_runs, :thr_runs_multiplier_positive, check: "multiplier_bp > 0")

    create constraint(:thr_runs, :thr_runs_payment_status_valid,
             check: "payment_status IN ('belum_dibayar', 'terbayar')"
           )

    create constraint(:thr_runs, :thr_runs_paid_fields_consistent,
             check:
               "(payment_status = 'terbayar' AND paid_on IS NOT NULL AND paid_by_id IS NOT NULL) " <>
                 "OR (payment_status = 'belum_dibayar' AND paid_on IS NULL AND paid_by_id IS NULL)"
           )

    create table(:thr_payslips) do
      add :thr_run_id, references(:thr_runs, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      # penerima | belum_berhak
      add :kind, :string, null: false, default: "penerima"
      add :employee_status, :string, null: false
      add :hire_date, :date
      # Bulan penuh masa kerja hire_date -> tanggal hari raya
      # (tambah manual: -> tanggal akhir kerja).
      add :service_months, :integer, null: false, default: 0
      # Dasar upah sebulan snapshot; kosong = belum ada dasar
      # (incomplete), bukan nol diam-diam.
      add :wage_base_amount, :integer
      # pokok_tunjangan | rata_rata_slip | manual | belum_ada
      add :wage_base_source, :string, null: false, default: "belum_ada"
      add :basic_salary_snapshot, :integer
      add :allowance_snapshot, :integer
      # Harian: jendela rata-rata slip terbit.
      add :average_months, :integer
      add :average_months_without_slip, :integer, null: false, default: 0
      add :average_detail, :map, null: false, default: %{}
      add :calculated_amount, :integer, null: false, default: 0
      add :final_amount, :integer, null: false, default: 0
      add :amount_corrected, :boolean, null: false, default: false
      add :correction_reason, :string
      add :manual_base_amount, :integer
      add :manual_base_reason, :string
      add :incomplete, :boolean, null: false, default: false
      add :warnings, {:array, :string}, null: false, default: []
      # Tambah manual karyawan nonaktif pasca-PHK (§4.5).
      add :manual_addition, :boolean, null: false, default: false
      add :employment_end_date, :date
      add :addition_reason, :string
      add :basis_note, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:thr_payslips, [:thr_run_id, :employee_id],
             name: :thr_payslips_run_employee_unique
           )

    create index(:thr_payslips, [:employee_id])

    create constraint(:thr_payslips, :thr_payslips_kind_valid,
             check: "kind IN ('penerima', 'belum_berhak')"
           )

    create constraint(:thr_payslips, :thr_payslips_wage_base_source_valid,
             check:
               "wage_base_source IN ('pokok_tunjangan', 'rata_rata_slip', 'manual', 'belum_ada')"
           )

    create constraint(:thr_payslips, :thr_payslips_amounts_non_negative,
             check: "calculated_amount >= 0 AND final_amount >= 0"
           )

    create table(:thr_run_approvals) do
      add :thr_run_id, references(:thr_runs, on_delete: :delete_all), null: false
      # diajukan | disetujui | ditolak | ditarik | diterbitkan |
      # dibayar | batal_bayar
      add :event, :string, null: false
      add :reason, :string
      add :totals, :map
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:thr_run_approvals, [:thr_run_id, :inserted_at])

    create constraint(:thr_run_approvals, :thr_run_approvals_event_valid,
             check:
               "event IN ('diajukan', 'disetujui', 'ditolak', 'ditarik', " <>
                 "'diterbitkan', 'dibayar', 'batal_bayar')"
           )

    create table(:thr_run_exclusions) do
      add :thr_run_id, references(:thr_runs, on_delete: :delete_all), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :reason, :string, null: false
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:thr_run_exclusions, [:thr_run_id, :employee_id],
             name: :thr_run_exclusions_run_employee_unique
           )

    create table(:thr_payslip_corrections) do
      add :thr_payslip_id, references(:thr_payslips, on_delete: :delete_all), null: false
      # nominal_final | dasar_manual
      add :field, :string, null: false
      add :old_value, :integer
      add :new_value, :integer
      add :reason, :string, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:thr_payslip_corrections, [:thr_payslip_id, :inserted_at])

    create constraint(:thr_payslip_corrections, :thr_payslip_corrections_field_valid,
             check: "field IN ('nominal_final', 'dasar_manual')"
           )

    # --- Pajak THR di payroll bulanan (§4.4/§8) ---
    alter table(:payroll_adjustments) do
      add :thr_payslip_id, references(:thr_payslips, on_delete: :restrict)
      add :thr_tax_correction, :boolean, null: false, default: false
    end

    create unique_index(:payroll_adjustments, [:thr_payslip_id],
             name: :payroll_adjustments_thr_payslip_unique,
             where: "thr_payslip_id IS NOT NULL"
           )

    execute("ALTER TABLE payroll_adjustments DROP CONSTRAINT payroll_adjustments_category_valid")

    execute("""
    ALTER TABLE payroll_adjustments ADD CONSTRAINT payroll_adjustments_category_valid
    CHECK (category IN ('rapel', 'bonus_insentif', 'potongan_lain',
                         'koreksi_periode_lalu', 'lainnya', 'thr'))
    """)

    # --- Notifikasi kategori thr + event baru (§6) ---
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
    execute("DELETE FROM notifications WHERE category = 'thr'")
    execute("DELETE FROM notification_preferences WHERE category = 'thr'")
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

    # Baris penyesuaian THR tidak bisa ditampung constraint lama.
    execute(
      "DELETE FROM payroll_adjustments WHERE category = 'thr' OR thr_payslip_id IS NOT NULL"
    )

    execute("ALTER TABLE payroll_adjustments DROP CONSTRAINT payroll_adjustments_category_valid")

    execute("""
    ALTER TABLE payroll_adjustments ADD CONSTRAINT payroll_adjustments_category_valid
    CHECK (category IN ('rapel', 'bonus_insentif', 'potongan_lain',
                         'koreksi_periode_lalu', 'lainnya'))
    """)

    drop index(:payroll_adjustments, [:thr_payslip_id],
           name: :payroll_adjustments_thr_payslip_unique
         )

    alter table(:payroll_adjustments) do
      remove :thr_tax_correction
      remove :thr_payslip_id
    end

    drop table(:thr_payslip_corrections)
    drop table(:thr_run_exclusions)
    drop table(:thr_run_approvals)
    drop table(:thr_payslips)
    drop table(:thr_runs)
  end
end
