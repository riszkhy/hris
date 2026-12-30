defmodule Hris.Loans.Loan do
  @moduledoc """
  Kasbon/pinjaman karyawan (FR-25 Sprint 24 §4): pengajuan
  (nominal, alasan wajib hanya `loans.manage` + pemilik —
  atasan tidak melihat, tenor bulan, usulan mulai potong
  periode), persetujuan dua orang (pemeriksa != penyetuju
  cair, anti kasbon sendiri, ubah nominal/tenor disetujui
  beralasan), kesepakatan tertulis (ringkasan unduhan +
  "Saya setuju dipotong" tercatat siapa/kapan dan/atau unggah
  tanda tangan), pencairan manual tercatat (aktif hanya
  sesudah cair), cicilan otomatis via slip dengan batas 50%
  Pasal 65, pelunasan dipercepat, batal sebelum cair
  beralasan, sesudah cair hanya lunas/dihapuskan
  berpersetujuan kedua. Tidak bisa dihapus. Tanpa bunga.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(menunggu_pemeriksaan menunggu_persetujuan
               menunggu_kesepakatan siap_cair aktif
               menunggak_jadwal lunas ditolak dibatalkan dihapuskan)
  @active_statuses ~w(aktif menunggak_jadwal)
  @waiting_statuses ~w(menunggu_pemeriksaan menunggu_persetujuan
                       menunggu_kesepakatan siap_cair)
  @exit_choices ~w(potong_terakhir tunai_transfer jadwal_lanjut dihapuskan)

  schema "employee_loans" do
    field :amount, :integer
    field :reason, :string
    field :tenor_months, :integer
    field :start_period, :date
    field :status, :string
    field :input_by_hr, :boolean, default: false

    field :reviewed_at, :utc_datetime
    field :approved_at, :utc_datetime
    field :approved_amount, :integer
    field :approved_tenor_months, :integer
    field :change_reason, :string
    field :rejection_reason, :string

    field :agreement_mode, :string
    field :agreement_agreed_at, :utc_datetime
    field :signature_storage_key, :string
    field :signature_filename, :string
    field :signature_content_type, :string
    field :signature_byte_size, :integer
    field :signature_sha256, :string
    field :signature_uploaded_at, :utc_datetime

    field :disbursed_on, :date
    field :disbursement_method, :string
    field :disbursement_proof_storage_key, :string
    field :disbursement_proof_filename, :string
    field :disbursement_proof_content_type, :string
    field :disbursement_proof_byte_size, :integer
    field :disbursement_proof_sha256, :string

    field :outstanding_amount, :integer, default: 0
    field :installments_paid_count, :integer, default: 0
    field :extra_next_amount, :integer, default: 0
    field :extra_next_reason, :string

    field :cancelled_reason, :string
    field :cancelled_at, :utc_datetime
    field :writeoff_reason, :string
    field :writeoff_requested_at, :utc_datetime
    field :writeoff_approved_at, :utc_datetime

    field :exit_settlement_choice, :string
    field :exit_settlement_note, :string
    field :exit_settlement_at, :utc_datetime

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :submitted_by, Hris.Accounts.User
    belongs_to :reviewed_by, Hris.Accounts.User
    belongs_to :approved_by, Hris.Accounts.User
    belongs_to :agreement_agreed_by, Hris.Accounts.User
    belongs_to :signature_uploaded_by, Hris.Accounts.User
    belongs_to :disbursed_by, Hris.Accounts.User
    belongs_to :extra_next_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User
    belongs_to :writeoff_requested_by, Hris.Accounts.User
    belongs_to :writeoff_approved_by, Hris.Accounts.User
    belongs_to :exit_settlement_by, Hris.Accounts.User
    has_many :history, Hris.Loans.History, foreign_key: :loan_id
    has_many :repayments, Hris.Loans.Repayment, foreign_key: :loan_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def active_statuses, do: @active_statuses
  def waiting_statuses, do: @waiting_statuses
  def exit_choices, do: @exit_choices

  def status_label("menunggu_pemeriksaan"), do: "Menunggu Pemeriksaan"
  def status_label("menunggu_persetujuan"), do: "Menunggu Persetujuan Kedua"
  def status_label("menunggu_kesepakatan"), do: "Menunggu Kesepakatan"
  def status_label("siap_cair"), do: "Disetujui — Siap Cair"
  def status_label("aktif"), do: "Aktif"
  def status_label("menunggak_jadwal"), do: "Aktif — Menunggak Jadwal"
  def status_label("lunas"), do: "Lunas"
  def status_label("ditolak"), do: "Ditolak"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label("dihapuskan"), do: "Dihapuskan"
  def status_label(other), do: other

  def exit_choice_label("potong_terakhir"),
    do: "Potong pembayaran terakhir (maks 50% Pasal 65)"

  def exit_choice_label("tunai_transfer"), do: "Bayar tunai/transfer di luar slip"
  def exit_choice_label("jadwal_lanjut"), do: "Jadwal lanjut di luar payroll"
  def exit_choice_label("dihapuskan"), do: "Dihapuskan perusahaan (persetujuan kedua)"
  def exit_choice_label(other), do: other

  @doc "Nominal final: disetujui bila ada, else diajukan."
  def final_amount(%__MODULE__{approved_amount: approved, amount: amount}),
    do: approved || amount

  @doc "Tenor final: disetujui bila ada, else diajukan."
  def final_tenor(%__MODULE__{approved_tenor_months: approved, tenor_months: tenor}),
    do: approved || tenor

  @doc "Cicilan rata dasar: sisa pembulatan di cicilan terakhir."
  def base_installment(%__MODULE__{} = loan) do
    div(final_amount(loan), final_tenor(loan))
  end

  def changeset(loan, attrs) do
    loan
    |> cast(attrs, [
      :employee_id,
      :amount,
      :reason,
      :tenor_months,
      :start_period,
      :status,
      :input_by_hr,
      :submitted_by_id,
      :reviewed_by_id,
      :reviewed_at,
      :approved_by_id,
      :approved_at,
      :approved_amount,
      :approved_tenor_months,
      :change_reason,
      :rejection_reason,
      :agreement_mode,
      :agreement_agreed_by_id,
      :agreement_agreed_at,
      :signature_storage_key,
      :signature_filename,
      :signature_content_type,
      :signature_byte_size,
      :signature_sha256,
      :signature_uploaded_by_id,
      :signature_uploaded_at,
      :disbursed_on,
      :disbursement_method,
      :disbursed_by_id,
      :disbursement_proof_storage_key,
      :disbursement_proof_filename,
      :disbursement_proof_content_type,
      :disbursement_proof_byte_size,
      :disbursement_proof_sha256,
      :outstanding_amount,
      :installments_paid_count,
      :extra_next_amount,
      :extra_next_reason,
      :extra_next_by_id,
      :cancelled_reason,
      :cancelled_by_id,
      :cancelled_at,
      :writeoff_reason,
      :writeoff_requested_by_id,
      :writeoff_requested_at,
      :writeoff_approved_by_id,
      :writeoff_approved_at,
      :exit_settlement_choice,
      :exit_settlement_note,
      :exit_settlement_by_id,
      :exit_settlement_at
    ])
    |> validate_required([:employee_id, :amount, :reason, :tenor_months, :start_period, :status])
    |> validate_length(:reason, min: 3, max: 1000)
    |> validate_number(:amount, greater_than: 0)
    |> validate_number(:tenor_months, greater_than: 0)
    |> validate_number(:approved_amount, greater_than: 0)
    |> validate_number(:approved_tenor_months, greater_than: 0)
    |> validate_number(:outstanding_amount, greater_than_or_equal_to: 0)
    |> validate_number(:extra_next_amount, greater_than_or_equal_to: 0)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:agreement_mode, Hris.Loans.Config.agreement_modes())
    |> validate_inclusion(:exit_settlement_choice, @exit_choices)
    |> assoc_constraint(:employee)
    |> check_constraint(:status, name: :employee_loans_status_valid)
    |> check_constraint(:amount, name: :employee_loans_amounts_valid)
    |> check_constraint(:agreement_mode, name: :employee_loans_agreement_mode_valid)
    |> check_constraint(:exit_settlement_choice, name: :employee_loans_exit_choice_valid)
  end
end
