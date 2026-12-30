defmodule Hris.Payroll.Adjustment do
  @moduledoc """
  Baris penyesuaian manual bernama pada run + karyawan (Sprint 22
  FR-20 §5.1): rapel, bonus/insentif, potongan lain, koreksi
  periode lalu, lainnya. Terikat run+karyawan (bukan slip) supaya
  generate ulang tidak menghapusnya. Penambah masuk bruto;
  pengurang mengurangi bersih. `taxable` menentukan masuk bruto
  pajak atau tidak (default penambah ya, pengurang tidak — diatur
  context). Tidak mengubah dasar upah BPJS. Hapus lunak beralasan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  # `thr` hanya baris otomatis sistem dari slip THR terbit
  # (FR-22 §4.4), `reimbursement` hanya dari klaim disetujui
  # (FR-24 Sprint 24), `cicilan_kasbon` hanya dari cicilan
  # kasbon aktif (FR-25 Sprint 24); ketiganya tidak bisa
  # dibuat/diubah/ditarik manual.
  @categories ~w(rapel bonus_insentif potongan_lain koreksi_periode_lalu lainnya thr reimbursement cicilan_kasbon)
  @kinds ~w(penambah pengurang)

  schema "payroll_adjustments" do
    field :label, :string
    field :category, :string
    field :kind, :string
    field :amount, :integer
    field :taxable, :boolean, default: true
    field :reason, :string
    field :source_payday_date, :date
    field :thr_tax_correction, :boolean, default: false
    # Flag Pasal 63 PP 36/2021 (FR-25): nil = bawaan kategori
    # (potongan_lain + cicilan_kasbon dianggap Pasal 63 sampai
    # HR menandai lain); true/false = tanda eksplisit HR.
    # Cicilan kasbon selalu Pasal 63 apa pun flag-nya.
    field :pasal63, :boolean
    field :deleted_at, :utc_datetime
    field :delete_reason, :string

    belongs_to :payroll_run, Hris.Payroll.Run
    belongs_to :thr_payslip, Hris.Thr.Payslip
    belongs_to :reimbursement_claim, Hris.Reimbursements.Claim
    belongs_to :loan_repayment, Hris.Loans.Repayment
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :created_by, Hris.Accounts.User
    belongs_to :updated_by, Hris.Accounts.User
    belongs_to :deleted_by, Hris.Accounts.User
    has_many :history, Hris.Payroll.AdjustmentHistory, foreign_key: :adjustment_id

    timestamps(type: :utc_datetime)
  end

  def categories, do: @categories
  def kinds, do: @kinds

  def category_label("rapel"), do: "Rapel"
  def category_label("bonus_insentif"), do: "Bonus/insentif"
  def category_label("potongan_lain"), do: "Potongan lain"
  def category_label("koreksi_periode_lalu"), do: "Koreksi periode lalu"
  def category_label("lainnya"), do: "Lainnya"
  def category_label("thr"), do: "THR"
  def category_label("reimbursement"), do: "Reimbursement"
  def category_label("cicilan_kasbon"), do: "Cicilan kasbon"
  def category_label(other), do: other

  def kind_label("penambah"), do: "Penambah"
  def kind_label("pengurang"), do: "Pengurang"
  def kind_label(other), do: other

  def changeset(adjustment, attrs) do
    adjustment
    |> cast(attrs, [
      :payroll_run_id,
      :employee_id,
      :label,
      :category,
      :kind,
      :amount,
      :taxable,
      :reason,
      :source_payday_date,
      :thr_payslip_id,
      :thr_tax_correction,
      :reimbursement_claim_id,
      :loan_repayment_id,
      :pasal63,
      :created_by_id,
      :updated_by_id,
      :deleted_at,
      :deleted_by_id,
      :delete_reason
    ])
    |> validate_required([
      :payroll_run_id,
      :employee_id,
      :label,
      :category,
      :kind,
      :amount,
      :reason
    ])
    |> validate_length(:label, min: 2, max: 120)
    |> validate_length(:reason, min: 3, max: 500)
    |> validate_inclusion(:category, @categories)
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:amount, greater_than: 0)
    |> assoc_constraint(:payroll_run)
    |> assoc_constraint(:employee)
    |> assoc_constraint(:thr_payslip)
    |> assoc_constraint(:reimbursement_claim)
    |> assoc_constraint(:loan_repayment)
    |> unique_constraint(:thr_payslip_id, name: :payroll_adjustments_thr_payslip_unique)
    |> unique_constraint(:reimbursement_claim_id,
      name: :payroll_adjustments_reimbursement_claim_unique
    )
    |> unique_constraint(:loan_repayment_id,
      name: :payroll_adjustments_loan_repayment_unique
    )
    |> check_constraint(:category, name: :payroll_adjustments_category_valid)
    |> check_constraint(:kind, name: :payroll_adjustments_kind_valid)
    |> check_constraint(:amount, name: :payroll_adjustments_amount_positive)
  end

  @doc """
  Efektif potongan Pasal 63 PP 36/2021 untuk batas 50% Pasal 65
  (FR-25): hanya pengurang; cicilan kasbon selalu; flag eksplisit
  HR menang; kosong = `potongan_lain` dianggap Pasal 63 sampai
  HR menandai lain. BPJS/PPh 21 bukan penyesuaian, tidak dihitung.
  """
  def pasal63?(%__MODULE__{kind: kind}) when kind != "pengurang", do: false
  def pasal63?(%__MODULE__{category: "cicilan_kasbon"}), do: true
  def pasal63?(%__MODULE__{pasal63: pasal63}) when is_boolean(pasal63), do: pasal63
  def pasal63?(%__MODULE__{category: "potongan_lain"}), do: true
  def pasal63?(%__MODULE__{}), do: false
end
