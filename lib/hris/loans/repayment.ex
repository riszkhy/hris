defmodule Hris.Loans.Repayment do
  @moduledoc """
  Satu pembayaran kasbon (FR-25): cicilan payroll (menunggu di
  run draf, terbit hanya saat run terbit, dilepas bila run
  batal/hapus/karyawan dikecualikan — satu cicilan tidak pernah
  masuk dua run, unik parsial satu menunggu per kasbon),
  pembayaran luar slip (pelunasan dipercepat, bukti opsional),
  atau penghapusan berpersetujuan kedua. `planned_amount`
  nominal jadwal sebelum batas 50% Pasal 65; `amount` nominal
  sesudah batas (bisa 0 bila ruang batas habis, selisih
  `cap_shortfall` bergeser periode berikut, tanpa denda/bunga).
  Sisa kasbon berkurang hanya baris status `terbit`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(cicilan_payroll pembayaran_luar penghapusan)
  @statuses ~w(menunggu terbit dilepas)

  schema "loan_repayments" do
    field :kind, :string
    field :status, :string
    field :amount, :integer, default: 0
    field :planned_amount, :integer
    field :capped, :boolean, default: false
    field :cap_shortfall, :integer, default: 0
    field :installment_number, :integer
    field :period_payday, :date
    field :paid_on, :date
    field :method, :string
    field :note, :string
    field :proof_storage_key, :string
    field :proof_filename, :string
    field :proof_content_type, :string
    field :proof_byte_size, :integer
    field :proof_sha256, :string

    belongs_to :loan, Hris.Loans.Loan
    belongs_to :payroll_run, Hris.Payroll.Run
    belongs_to :recorded_by, Hris.Accounts.User
    has_one :payroll_adjustment, Hris.Payroll.Adjustment, foreign_key: :loan_repayment_id

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds
  def statuses, do: @statuses

  def kind_label("cicilan_payroll"), do: "Cicilan via slip"
  def kind_label("pembayaran_luar"), do: "Pembayaran di luar slip"
  def kind_label("penghapusan"), do: "Penghapusan"
  def kind_label(other), do: other

  def status_label("menunggu"), do: "Menunggu run terbit"
  def status_label("terbit"), do: "Terpotong/terbayar"
  def status_label("dilepas"), do: "Dilepas dari run"
  def status_label(other), do: other

  def changeset(repayment, attrs) do
    repayment
    |> cast(attrs, [
      :loan_id,
      :kind,
      :status,
      :amount,
      :planned_amount,
      :capped,
      :cap_shortfall,
      :installment_number,
      :period_payday,
      :payroll_run_id,
      :paid_on,
      :method,
      :note,
      :recorded_by_id,
      :proof_storage_key,
      :proof_filename,
      :proof_content_type,
      :proof_byte_size,
      :proof_sha256
    ])
    |> validate_required([:loan_id, :kind, :status])
    |> validate_number(:amount, greater_than_or_equal_to: 0)
    |> validate_number(:planned_amount, greater_than: 0)
    |> validate_number(:cap_shortfall, greater_than_or_equal_to: 0)
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:status, @statuses)
    |> assoc_constraint(:loan)
    |> assoc_constraint(:payroll_run)
    |> unique_constraint(:loan_id, name: :loan_repayments_one_waiting_installment)
    |> check_constraint(:kind, name: :loan_repayments_kind_status_valid)
  end
end
