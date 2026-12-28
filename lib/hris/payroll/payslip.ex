defmodule Hris.Payroll.Payslip do
  @moduledoc """
  Slip gaji satu karyawan dalam satu `Hris.Payroll.Run` (FR-07).

  Semua nominal rupiah bulat (integer), pembulatan setengah ke atas
  per komponen. `warnings` + `incomplete` menandai baris yang belum
  bisa dihitung penuh (mis. kelipatan lembur libur OI-06 belum
  dikonfigurasi) — run dengan slip incomplete tidak bisa diterbitkan.
  Rincian BPJS disimpan terpisah porsi karyawan vs perusahaan.

  Sprint 19 FR-17: snapshot pajak (`tax_gross_amount`,
  `pph21_calculated` hasil mesin vs `pph21_amount` final,
  `pph21_method`, kategori/tarif TER, override, rincian
  rekonsiliasi masa terakhir). Slip lama `manual_lama` kolom
  pajaknya kosong dan nominalnya tidak diubah. `pph21_amount`
  negatif hanya pengembalian kelebihan potong rekonsiliasi.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @money_fields [
    :basic_salary,
    :allowance,
    :meal_amount,
    :transport_amount,
    :daily_wage_amount,
    :overtime_amount,
    :gross_amount,
    :bpjs_wage_base,
    :bpjs_kesehatan_employee,
    :bpjs_kesehatan_employer,
    :bpjs_jht_employee,
    :bpjs_jht_employer,
    :bpjs_jp_employee,
    :bpjs_jp_employer,
    :bpjs_jkk_employer,
    :bpjs_jkm_employer,
    :bpjs_employee_total,
    :bpjs_employer_total,
    :pph21_amount,
    :net_amount,
    :tax_gross_amount,
    :pph21_calculated,
    :tax_annual_gross,
    :tax_position_cost,
    :tax_employee_contributions,
    :tax_zakat,
    :tax_ptkp_amount,
    :tax_pkp,
    :tax_annual_pph21,
    :tax_previously_withheld,
    :adjustment_add_total,
    :adjustment_deduct_total
  ]

  @tax_methods ~w(ter_bulanan rekonsiliasi ter_harian manual_lama)

  schema "payslips" do
    field :employee_status, :string
    field :attendance_days, :integer, default: 0
    field :basic_salary, :integer, default: 0
    field :allowance, :integer, default: 0
    field :meal_amount, :integer, default: 0
    field :transport_amount, :integer, default: 0
    field :daily_wage_amount, :integer, default: 0
    field :overtime_minutes, :integer, default: 0
    field :overtime_amount, :integer, default: 0
    field :gross_amount, :integer, default: 0
    field :bpjs_wage_base, :integer, default: 0
    field :bpjs_kesehatan_employee, :integer, default: 0
    field :bpjs_kesehatan_employer, :integer, default: 0
    field :bpjs_jht_employee, :integer, default: 0
    field :bpjs_jht_employer, :integer, default: 0
    field :bpjs_jp_employee, :integer, default: 0
    field :bpjs_jp_employer, :integer, default: 0
    field :bpjs_jkk_employer, :integer, default: 0
    field :bpjs_jkm_employer, :integer, default: 0
    field :bpjs_employee_total, :integer, default: 0
    field :bpjs_employer_total, :integer, default: 0
    field :pph21_amount, :integer, default: 0
    field :net_amount, :integer, default: 0
    field :incomplete, :boolean, default: false
    field :warnings, {:array, :string}, default: []
    field :tax_gross_amount, :integer
    field :pph21_calculated, :integer
    field :pph21_method, :string
    field :ter_category, :string
    field :ter_rate_bp, :integer
    field :pph21_override, :boolean, default: false
    field :tax_final_period, :boolean, default: false
    field :tax_ptkp_status, :string
    field :tax_class, :string
    field :tax_npwp_surcharge, :boolean, default: false
    field :tax_annual_gross, :integer
    field :tax_position_cost, :integer
    field :tax_employee_contributions, :integer
    field :tax_zakat, :integer
    field :tax_ptkp_amount, :integer
    field :tax_pkp, :integer
    field :tax_annual_pph21, :integer
    field :tax_previously_withheld, :integer
    field :tax_months_worked, :integer
    field :tax_opening_included, :boolean, default: false
    field :adjustment_add_total, :integer, default: 0
    field :adjustment_deduct_total, :integer, default: 0

    belongs_to :payroll_run, Hris.Payroll.Run
    belongs_to :employee, Hris.Employees.Employee
    has_many :corrections, Hris.Payroll.Correction

    timestamps(type: :utc_datetime)
  end

  def money_fields, do: @money_fields

  def changeset(payslip, attrs) do
    payslip
    |> cast(
      attrs,
      [
        :payroll_run_id,
        :employee_id,
        :employee_status,
        :attendance_days,
        :overtime_minutes,
        :incomplete,
        :warnings,
        :pph21_method,
        :ter_category,
        :ter_rate_bp,
        :pph21_override,
        :tax_final_period,
        :tax_ptkp_status,
        :tax_class,
        :tax_npwp_surcharge,
        :tax_months_worked,
        :tax_opening_included
      ] ++ @money_fields
    )
    |> validate_required([:payroll_run_id, :employee_id, :employee_status])
    |> validate_number(:attendance_days, greater_than_or_equal_to: 0)
    |> validate_number(:overtime_minutes, greater_than_or_equal_to: 0)
    |> unique_constraint([:payroll_run_id, :employee_id], name: :payslips_run_employee_unique)
    |> assoc_constraint(:payroll_run)
    |> assoc_constraint(:employee)
    |> validate_inclusion(:pph21_method, @tax_methods)
    |> validate_inclusion(:ter_category, ~w(A B C))
    |> check_constraint(:pph21_method, name: :payslips_pph21_method_valid)
    |> check_constraint(:ter_category, name: :payslips_ter_category_valid)
    |> check_constraint(:pph21_amount,
      name: :payslips_pph21_negative_only_reconciliation,
      message: "negatif hanya untuk pengembalian rekonsiliasi masa terakhir"
    )
  end

  def tax_methods, do: @tax_methods

  def pph21_method_label("ter_bulanan"), do: "TER bulanan"
  def pph21_method_label("rekonsiliasi"), do: "Rekonsiliasi masa terakhir"
  def pph21_method_label("ter_harian"), do: "TER harian"
  def pph21_method_label("manual_lama"), do: "Manual (slip lama)"
  def pph21_method_label(nil), do: "Belum dihitung"
  def pph21_method_label(other), do: other
end
