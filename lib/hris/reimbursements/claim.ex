defmodule Hris.Reimbursements.Claim do
  @moduledoc """
  Klaim reimbursement karyawan (FR-24 Sprint 24 §3.2): kategori
  snapshot (nama/pajak/wajib atasan), atasan snapshot, tanggal
  pengeluaran, nominal diajukan vs disetujui (setujui sebagian
  beralasan), keperluan, bukti struk wajib (IS3 privat, hash
  SHA-256 anti dobel), status menunggu_atasan -> menunggu_hr ->
  disetujui -> cair / ditolak / dibatalkan. Cair via payroll
  (baris penyesuaian otomatis) atau transfer manual berbukti
  opsional.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(menunggu_atasan menunggu_hr disetujui cair ditolak dibatalkan)
  @payout_methods ~w(payroll transfer_manual)

  schema "reimbursement_claims" do
    field :category_name, :string
    field :taxable, :boolean, default: false
    field :requires_supervisor, :boolean, default: true
    field :supervisor_missing, :boolean, default: false
    field :expense_date, :date
    field :amount, :integer
    field :approved_amount, :integer
    field :purpose, :string
    field :status, :string
    field :input_by_hr, :boolean, default: false
    field :supervisor_decided_at, :utc_datetime
    field :hr_decided_at, :utc_datetime
    field :rejection_reason, :string
    field :partial_reason, :string
    field :payout_method, :string
    field :paid_on, :date
    field :payout_note, :string

    field :receipt_storage_key, :string
    field :receipt_filename, :string
    field :receipt_content_type, :string
    field :receipt_byte_size, :integer
    field :receipt_sha256, :string

    field :proof_storage_key, :string
    field :proof_filename, :string
    field :proof_content_type, :string
    field :proof_byte_size, :integer
    field :proof_sha256, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :category, Hris.Reimbursements.Category
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :submitted_by, Hris.Accounts.User
    belongs_to :supervisor_decided_by, Hris.Accounts.User
    belongs_to :hr_decided_by, Hris.Accounts.User
    belongs_to :paid_by, Hris.Accounts.User
    belongs_to :paid_payroll_run, Hris.Payroll.Run
    has_many :history, Hris.Reimbursements.ClaimHistory, foreign_key: :claim_id
    has_one :payroll_adjustment, Hris.Payroll.Adjustment, foreign_key: :reimbursement_claim_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def payout_methods, do: @payout_methods

  def status_label("menunggu_atasan"), do: "Menunggu Atasan"
  def status_label("menunggu_hr"), do: "Menunggu HR"
  def status_label("disetujui"), do: "Disetujui — Belum Cair"
  def status_label("cair"), do: "Cair"
  def status_label("ditolak"), do: "Ditolak"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label(other), do: other

  def payout_method_label("payroll"), do: "Via payroll"
  def payout_method_label("transfer_manual"), do: "Transfer manual"
  def payout_method_label(_other), do: "-"

  @doc "Nominal yang cair: disetujui bila ada, else diajukan."
  def payable_amount(%__MODULE__{approved_amount: approved, amount: amount}),
    do: approved || amount

  def changeset(claim, attrs) do
    claim
    |> cast(attrs, [
      :employee_id,
      :category_id,
      :category_name,
      :taxable,
      :requires_supervisor,
      :supervisor_id,
      :supervisor_missing,
      :expense_date,
      :amount,
      :approved_amount,
      :purpose,
      :status,
      :input_by_hr,
      :submitted_by_id,
      :supervisor_decided_by_id,
      :supervisor_decided_at,
      :hr_decided_by_id,
      :hr_decided_at,
      :rejection_reason,
      :partial_reason,
      :payout_method,
      :paid_on,
      :payout_note,
      :paid_by_id,
      :paid_payroll_run_id,
      :receipt_storage_key,
      :receipt_filename,
      :receipt_content_type,
      :receipt_byte_size,
      :receipt_sha256,
      :proof_storage_key,
      :proof_filename,
      :proof_content_type,
      :proof_byte_size,
      :proof_sha256
    ])
    |> validate_required([
      :employee_id,
      :category_name,
      :expense_date,
      :amount,
      :purpose,
      :status,
      :receipt_storage_key,
      :receipt_filename,
      :receipt_content_type,
      :receipt_byte_size,
      :receipt_sha256
    ])
    |> validate_length(:purpose, min: 3, max: 1000)
    |> validate_number(:amount, greater_than: 0)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:payout_method, @payout_methods)
    |> assoc_constraint(:employee)
    |> assoc_constraint(:category)
    |> assoc_constraint(:supervisor)
    |> unique_constraint(:receipt_sha256,
      name: :reimbursement_claims_receipt_sha256_unique
    )
    |> check_constraint(:status, name: :reimbursement_claims_status_valid)
    |> check_constraint(:amount, name: :reimbursement_claims_amounts_valid)
    |> check_constraint(:payout_method,
      name: :reimbursement_claims_payout_method_valid
    )
  end
end
