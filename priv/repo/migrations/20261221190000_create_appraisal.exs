defmodule Hris.Repo.Migrations.CreateAppraisal do
  @moduledoc """
  Sprint 15 (FR-13 appraisal/kinerja, disetujui Riszkhy 21 Des 2026;
  OI-29 appraisal 1x/tahun semua status termasuk Harian + probation,
  default usulan OI-30 template manufaktur 6 aspek skala 1-5 bobot
  goals 40% vs aspek 60%, OI-34 penilai pengganti beralasan, OI-35
  rekomendasi tercatat tanpa otomatisasi):

  - `appraisal_templates` + `appraisal_template_aspects` (template
    bawaan ter-seed bootstrap idempoten, bukan migrasi),
    `appraisal_cycles` (partial unique satu siklus
    berjalan/kalibrasi per tahun) + `appraisal_cycle_aspects`
    (salinan aspek terkunci sesudah berjalan),
    `appraisal_participants` (snapshot status/departemen/jabatan/
    penilai, tahap, nilai aspek/goals/terhitung/resmi, kategori,
    rekomendasi, tanggapan), `appraisal_goals`, `appraisal_scores`
    (diri/atasan per aspek/goal), `appraisal_stage_history`,
    `appraisal_calibrations` (alasan wajib, nilai asli utuh).
  - Notifikasi: event type appraisal + kategori `appraisal` masuk
    check constraint (baris lama tetap valid).
  - Sisipkan permission `appraisal.view`/`appraisal.manage`/
    `reports.export_appraisal` ke role `hr`/`system_admin` live
    (pola Sprint 11/13/14; seed_builtin tidak menyentuh role lama).

  Rollback menghapus permission, mengembalikan check constraint
  notifikasi lama, dan men-drop tabel appraisal.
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
  )

  @new_event_types ~w(
    appraisal_cycle_opened appraisal_participant_added
    appraisal_goals_submitted appraisal_goals_decided
    appraisal_goals_reopened appraisal_self_submitted
    appraisal_supervisor_submitted appraisal_returned_to_supervisor
    appraisal_rater_replaced appraisal_published appraisal_reopened
    appraisal_deadline_reminder appraisal_late_filling appraisal_not_rated
    appraisal_cycle_closed
  )

  def up do
    create table(:appraisal_templates) do
      add :name, :string, null: false
      add :description, :text
      add :active, :boolean, null: false, default: true
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:appraisal_templates, [:name])

    create table(:appraisal_template_aspects) do
      add :template_id, references(:appraisal_templates, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :description, :text
      add :weight, :integer, null: false
      add :position, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create index(:appraisal_template_aspects, [:template_id, :position])

    create constraint(:appraisal_template_aspects, :appraisal_template_aspects_weight_valid,
             check: "weight >= 0 AND weight <= 100"
           )

    create table(:appraisal_cycles) do
      add :name, :string, null: false
      add :year, :integer, null: false
      add :period_start, :date
      add :period_end, :date
      add :template_id, references(:appraisal_templates, on_delete: :restrict)
      add :goals_weight, :integer, null: false, default: 40
      add :aspects_weight, :integer, null: false, default: 60
      add :status, :string, null: false, default: "draf"
      add :goals_deadline, :date
      add :self_deadline, :date
      add :supervisor_deadline, :date
      add :calibration_deadline, :date
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :opened_by_id, references(:users, on_delete: :nilify_all)
      add :opened_at, :utc_datetime
      add :published_at, :utc_datetime
      add :closed_by_id, references(:users, on_delete: :nilify_all)
      add :closed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:appraisal_cycles, [:status, :year])

    # Satu siklus berjalan/kalibrasi per tahun; siklus kedua di tahun
    # yang sama hanya bila yang pertama sudah diterbitkan/ditutup.
    create unique_index(:appraisal_cycles, [:year],
             where: "status IN ('berjalan', 'kalibrasi')",
             name: :appraisal_cycles_one_active_per_year
           )

    create constraint(:appraisal_cycles, :appraisal_cycles_status_must_be_valid,
             check: "status IN ('draf', 'berjalan', 'kalibrasi', 'diterbitkan', 'ditutup')"
           )

    create constraint(:appraisal_cycles, :appraisal_cycles_weights_valid,
             check:
               "goals_weight >= 0 AND goals_weight <= 100 AND aspects_weight >= 0 AND aspects_weight <= 100 AND goals_weight + aspects_weight = 100"
           )

    create constraint(:appraisal_cycles, :appraisal_cycles_period_valid,
             check: "period_start IS NULL OR period_end IS NULL OR period_end >= period_start"
           )

    create constraint(:appraisal_cycles, :appraisal_cycles_year_valid,
             check: "year >= 2000 AND year <= 2100"
           )

    create table(:appraisal_cycle_aspects) do
      add :cycle_id, references(:appraisal_cycles, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :description, :text
      add :weight, :integer, null: false
      add :position, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create index(:appraisal_cycle_aspects, [:cycle_id, :position])

    create constraint(:appraisal_cycle_aspects, :appraisal_cycle_aspects_weight_valid,
             check: "weight >= 0 AND weight <= 100"
           )

    create table(:appraisal_participants) do
      add :cycle_id, references(:appraisal_cycles, on_delete: :restrict), null: false
      add :employee_id, references(:employees, on_delete: :restrict), null: false
      add :employee_status_snapshot, :string, null: false
      add :department_id_snapshot, :integer
      add :department_name_snapshot, :string
      add :position_name_snapshot, :string
      add :rater_employee_id, references(:employees, on_delete: :restrict)
      add :without_supervisor, :boolean, null: false, default: false
      add :added_manually, :boolean, null: false, default: false
      add :self_skipped_without_account, :boolean, null: false, default: false
      add :late_filling_open, :boolean, null: false, default: false
      add :stage, :string, null: false, default: "goals"
      add :goals_status, :string, null: false, default: "belum"
      add :goals_awaiting, :string
      add :goals_author_user_id, references(:users, on_delete: :nilify_all)
      add :goals_return_reason, :text
      add :goals_decided_by_id, references(:users, on_delete: :nilify_all)
      add :goals_decided_at, :utc_datetime
      add :goals_reopen_snapshot, :map
      add :self_comment, :text
      add :self_submitted_at, :utc_datetime
      add :supervisor_comment, :text
      add :supervisor_submitted_at, :utc_datetime
      add :supervisor_submitted_by_id, references(:users, on_delete: :nilify_all)
      add :supervisor_filled_by_hr, :boolean, null: false, default: false
      add :aspect_score, :decimal, precision: 4, scale: 2
      add :goals_score, :decimal, precision: 4, scale: 2
      add :computed_score, :decimal, precision: 4, scale: 2
      add :official_score, :decimal, precision: 4, scale: 2
      add :category, :string
      add :calibrated, :boolean, null: false, default: false
      add :without_goals, :boolean, null: false, default: false
      add :recommendation_category, :string
      add :recommendation_text, :text
      add :not_rated_reason, :text
      add :published_at, :utc_datetime
      add :published_by_id, references(:users, on_delete: :nilify_all)
      add :response_text, :text
      add :response_updated_at, :utc_datetime
      add :last_stage_by_id, references(:users, on_delete: :nilify_all)
      add :last_stage_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:appraisal_participants, [:cycle_id, :employee_id])
    create index(:appraisal_participants, [:cycle_id, :stage])
    create index(:appraisal_participants, [:employee_id])
    create index(:appraisal_participants, [:rater_employee_id])

    create constraint(:appraisal_participants, :appraisal_participants_stage_must_be_valid,
             check:
               "stage IN ('goals', 'penilaian_diri', 'penilaian_atasan', 'tinjauan_hr', 'kalibrasi', 'diterbitkan', 'tidak_dinilai')"
           )

    create constraint(:appraisal_participants, :appraisal_participants_goals_status_valid,
             check:
               "goals_status IN ('belum', 'draf', 'diajukan', 'disetujui', 'dikembalikan', 'tanpa_goals')"
           )

    create constraint(:appraisal_participants, :appraisal_participants_goals_awaiting_valid,
             check: "goals_awaiting IS NULL OR goals_awaiting IN ('atasan', 'karyawan')"
           )

    create constraint(:appraisal_participants, :appraisal_participants_scores_valid,
             check:
               "(aspect_score IS NULL OR (aspect_score >= 1 AND aspect_score <= 5)) AND (goals_score IS NULL OR (goals_score >= 1 AND goals_score <= 5)) AND (computed_score IS NULL OR (computed_score >= 1 AND computed_score <= 5)) AND (official_score IS NULL OR (official_score >= 1 AND official_score <= 5))"
           )

    create constraint(:appraisal_participants, :appraisal_participants_category_valid,
             check:
               "category IS NULL OR category IN ('Teladan', 'Di atas harapan', 'Sesuai harapan', 'Di bawah harapan', 'Perlu perbaikan besar')"
           )

    create constraint(:appraisal_participants, :appraisal_participants_recommendation_valid,
             check:
               "recommendation_category IS NULL OR recommendation_category IN ('pelatihan', 'perpanjangan_kontrak', 'pengembangan_karier', 'perbaikan_kinerja', 'tidak_ada', 'lainnya')"
           )

    create constraint(:appraisal_participants, :appraisal_participants_not_rated_needs_reason,
             check:
               "stage <> 'tidak_dinilai' OR (not_rated_reason IS NOT NULL AND btrim(not_rated_reason) <> '')"
           )

    create constraint(:appraisal_participants, :appraisal_participants_rater_not_self,
             check: "rater_employee_id IS NULL OR rater_employee_id <> employee_id"
           )

    create table(:appraisal_goals) do
      add :participant_id, references(:appraisal_participants, on_delete: :delete_all),
        null: false

      add :title, :string, null: false
      add :target, :text
      add :weight, :integer, null: false, default: 0
      add :position, :integer, null: false, default: 0
      add :created_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:appraisal_goals, [:participant_id, :position])

    create constraint(:appraisal_goals, :appraisal_goals_weight_valid,
             check: "weight >= 0 AND weight <= 100"
           )

    create table(:appraisal_scores) do
      add :participant_id, references(:appraisal_participants, on_delete: :delete_all),
        null: false

      add :kind, :string, null: false
      add :cycle_aspect_id, references(:appraisal_cycle_aspects, on_delete: :delete_all)
      add :goal_id, references(:appraisal_goals, on_delete: :delete_all)
      add :rater_kind, :string, null: false
      add :value, :integer, null: false
      add :comment, :text

      timestamps(type: :utc_datetime)
    end

    create unique_index(:appraisal_scores, [:participant_id, :cycle_aspect_id, :rater_kind],
             where: "kind = 'aspek'",
             name: :appraisal_scores_aspect_unique
           )

    create unique_index(:appraisal_scores, [:participant_id, :goal_id, :rater_kind],
             where: "kind = 'goal'",
             name: :appraisal_scores_goal_unique
           )

    create constraint(:appraisal_scores, :appraisal_scores_kind_valid,
             check:
               "(kind = 'aspek' AND cycle_aspect_id IS NOT NULL AND goal_id IS NULL) OR (kind = 'goal' AND goal_id IS NOT NULL AND cycle_aspect_id IS NULL)"
           )

    create constraint(:appraisal_scores, :appraisal_scores_rater_kind_valid,
             check: "rater_kind IN ('diri', 'atasan')"
           )

    create constraint(:appraisal_scores, :appraisal_scores_value_valid,
             check: "value >= 1 AND value <= 5"
           )

    create table(:appraisal_stage_history) do
      add :participant_id, references(:appraisal_participants, on_delete: :delete_all),
        null: false

      add :action, :string, null: false
      add :from_stage, :string
      add :to_stage, :string
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :reason_category, :string
      add :reason, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:appraisal_stage_history, [:participant_id, :inserted_at])

    create table(:appraisal_calibrations) do
      add :participant_id, references(:appraisal_participants, on_delete: :delete_all),
        null: false

      add :previous_score, :decimal, precision: 4, scale: 2, null: false
      add :new_score, :decimal, precision: 4, scale: 2, null: false
      add :reason_category, :string, null: false
      add :note, :text, null: false
      add :actor_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:appraisal_calibrations, [:participant_id, :inserted_at])

    create constraint(:appraisal_calibrations, :appraisal_calibrations_scores_valid,
             check:
               "previous_score >= 1 AND previous_score <= 5 AND new_score >= 1 AND new_score <= 5"
           )

    create constraint(:appraisal_calibrations, :appraisal_calibrations_reason_valid,
             check:
               "reason_category IN ('konsistensi_antar_atasan', 'capaian_luar_biasa', 'keadaan_khusus', 'koreksi_kesalahan', 'lainnya') AND btrim(note) <> ''"
           )

    # Notifikasi: event type + kategori appraisal.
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
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal'))
    """)

    execute(
      "ALTER TABLE notification_preferences DROP CONSTRAINT notification_preferences_category_must_be_valid"
    )

    execute("""
    ALTER TABLE notification_preferences ADD CONSTRAINT notification_preferences_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen', 'appraisal'))
    """)

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, p.permission, now(), now()
    FROM roles r
    CROSS JOIN (VALUES ('appraisal.view'), ('appraisal.manage'), ('reports.export_appraisal')) AS p(permission)
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("""
    DELETE FROM role_permissions
    WHERE permission IN ('appraisal.view', 'appraisal.manage', 'reports.export_appraisal')
    """)

    drop table(:appraisal_calibrations)
    drop table(:appraisal_stage_history)
    drop table(:appraisal_scores)
    drop table(:appraisal_goals)
    drop table(:appraisal_participants)
    drop table(:appraisal_cycle_aspects)
    drop table(:appraisal_cycles)
    drop table(:appraisal_template_aspects)
    drop table(:appraisal_templates)

    old_event_types_sql = Enum.map_join(@old_event_types, ", ", &"'#{&1}'")

    execute(
      "ALTER TABLE notification_preferences DROP CONSTRAINT notification_preferences_category_must_be_valid"
    )

    execute("""
    ALTER TABLE notification_preferences ADD CONSTRAINT notification_preferences_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen'))
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_category_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_category_must_be_valid
    CHECK (category IN ('approval', 'keputusan', 'pengingat', 'sistem', 'rekrutmen'))
    """)

    execute("ALTER TABLE notifications DROP CONSTRAINT notifications_event_type_must_be_valid")

    execute("""
    ALTER TABLE notifications ADD CONSTRAINT notifications_event_type_must_be_valid
    CHECK (event_type IN (#{old_event_types_sql}))
    """)
  end
end
