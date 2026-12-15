defmodule Hris.Payroll.Payslip do
  @moduledoc """
  Slip gaji satu karyawan dalam satu `Hris.Payroll.Run` (FR-07).

  Semua nominal rupiah bulat (integer), pembulatan setengah ke atas
  per komponen. `warnings` + `incomplete` menandai baris yang belum
  bisa dihitung penuh (mis. kelipatan lembur libur OI-06 belum
  dikonfigurasi) — run dengan slip incomplete tidak bisa diterbitkan.
  Rincian BPJS disimpan terpisah porsi karyawan vs perusahaan.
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
    :net_amount
  ]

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
        :warnings
      ] ++ @money_fields
    )
    |> validate_required([:payroll_run_id, :employee_id, :employee_status])
    |> validate_number(:attendance_days, greater_than_or_equal_to: 0)
    |> validate_number(:overtime_minutes, greater_than_or_equal_to: 0)
    |> unique_constraint([:payroll_run_id, :employee_id], name: :payslips_run_employee_unique)
    |> assoc_constraint(:payroll_run)
    |> assoc_constraint(:employee)
  end
end
