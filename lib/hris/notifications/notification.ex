defmodule Hris.Notifications.Notification do
  @moduledoc """
  Kabar in-app per penerima (FR-10, Sprint 12). Isi siap-tampil
  disimpan per penerima supaya riwayat kabar tidak berubah bila data
  sumber berubah sesudahnya. Tanpa nominal gaji/alasan pengajuan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @event_types ~w(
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
    payroll_run_submitted payroll_run_approved payroll_run_rejected
    payroll_run_withdrawn payroll_rates_changed
    tax_completeness_summary correction_queue_weekly_summary
    leave_cancelled leave_evidence_reminder
    leave_maternity_start_reminder leave_return_reminder leave_dates_changed
    bpjs_recap_reminder
    thr_run_submitted thr_run_approved thr_run_rejected
    thr_payslip_published thr_reminder
    reimbursement_pending_supervisor reimbursement_pending_hr
    reimbursement_approved_supervisor reimbursement_approved
    reimbursement_rejected reimbursement_paid reimbursement_cancelled
    loan_submitted loan_reviewed loan_approved loan_rejected
    loan_agreement_done loan_disbursed loan_cancelled
    loan_installment_capped loan_overdue_schedule loan_paid_off
    loan_writeoff_requested loan_writeoff_approved
    loan_exit_settlement
  )

  @categories ~w(approval keputusan pengingat sistem rekrutmen appraisal pelatihan onboarding offboarding tukar_shift k3 payroll cuti_khusus thr reimbursement kasbon)

  schema "notifications" do
    field :event_type, :string
    field :category, :string
    field :title, :string
    field :body, :string
    # Isi email netral opsional (Sprint 18 §9): bila terisi, email
    # memakai ini, bukan body in-app yang boleh memuat nama.
    field :email_body, :string
    field :path, :string
    field :entity_type, :string
    field :entity_id, :integer
    field :dedupe_key, :string
    field :read_at, :utc_datetime

    belongs_to :recipient_user, Hris.Accounts.User
    has_many :deliveries, Hris.Notifications.Delivery

    timestamps(type: :utc_datetime)
  end

  def event_types, do: @event_types
  def categories, do: @categories

  def category_label("approval"), do: "Approval"
  def category_label("keputusan"), do: "Keputusan"
  def category_label("pengingat"), do: "Pengingat"
  def category_label("sistem"), do: "Sistem"
  def category_label("rekrutmen"), do: "Rekrutmen"
  def category_label("appraisal"), do: "Appraisal"
  def category_label("pelatihan"), do: "Pelatihan"
  def category_label("onboarding"), do: "Onboarding"
  def category_label("offboarding"), do: "Offboarding"
  def category_label("tukar_shift"), do: "Tukar Shift"
  def category_label("k3"), do: "K3"
  def category_label("payroll"), do: "Payroll"
  def category_label("cuti_khusus"), do: "Cuti Khusus"
  def category_label("thr"), do: "THR"
  def category_label("reimbursement"), do: "Reimbursement"
  def category_label("kasbon"), do: "Kasbon"
  def category_label(other), do: other

  def changeset(notification, attrs) do
    notification
    |> cast(attrs, [
      :recipient_user_id,
      :event_type,
      :category,
      :title,
      :body,
      :email_body,
      :path,
      :entity_type,
      :entity_id,
      :dedupe_key,
      :read_at
    ])
    |> validate_required([:recipient_user_id, :event_type, :category, :title, :body, :dedupe_key])
    |> validate_inclusion(:event_type, @event_types)
    |> validate_inclusion(:category, @categories)
    |> validate_length(:title, max: 200)
    |> validate_length(:dedupe_key, max: 200)
    |> unique_constraint([:recipient_user_id, :dedupe_key],
      name: :notifications_recipient_dedupe_unique
    )
    |> assoc_constraint(:recipient_user)
    |> check_constraint(:event_type, name: :notifications_event_type_must_be_valid)
    |> check_constraint(:category, name: :notifications_category_must_be_valid)
  end
end
