defmodule Hris.Thr.Payslip do
  @moduledoc """
  Slip THR satu karyawan dalam satu `Hris.Thr.Run` (FR-22 §4.2–
  §4.4): snapshot masa kerja bulan penuh, dasar upah sebulan +
  sumbernya, nominal hitungan sistem vs nominal final (koreksi
  beralasan teraudit, nilai hitungan tetap tersimpan), status
  `incomplete` bila dasar upah belum ada (memblokir pengajuan
  sampai dilengkapi/dikecualikan beralasan). Baris
  `belum_berhak` = masa kerja <1 bulan: tampil untuk pemeriksa,
  bukan slip yang dibayar. Penanda tambah manual untuk karyawan
  nonaktif pasca-PHK sejak 30 hari sebelum hari raya (§4.5).

  THR tidak dipotong pajak di slip ini; PPh 21 digabung ke bruto
  payroll bulanan bulan tanggal bayar (baris bernama THR).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(penerima belum_berhak)
  @wage_base_sources ~w(pokok_tunjangan rata_rata_slip manual belum_ada)

  schema "thr_payslips" do
    field :kind, :string, default: "penerima"
    field :employee_status, :string
    field :hire_date, :date
    field :service_months, :integer, default: 0
    field :wage_base_amount, :integer
    field :wage_base_source, :string, default: "belum_ada"
    field :basic_salary_snapshot, :integer
    field :allowance_snapshot, :integer
    field :average_months, :integer
    field :average_months_without_slip, :integer, default: 0
    field :average_detail, :map, default: %{}
    field :calculated_amount, :integer, default: 0
    field :final_amount, :integer, default: 0
    field :amount_corrected, :boolean, default: false
    field :correction_reason, :string
    field :manual_base_amount, :integer
    field :manual_base_reason, :string
    field :incomplete, :boolean, default: false
    field :warnings, {:array, :string}, default: []
    field :manual_addition, :boolean, default: false
    field :employment_end_date, :date
    field :addition_reason, :string
    field :basis_note, :string

    belongs_to :thr_run, Hris.Thr.Run
    belongs_to :employee, Hris.Employees.Employee
    has_many :corrections, Hris.Thr.Correction, foreign_key: :thr_payslip_id

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds
  def wage_base_sources, do: @wage_base_sources

  def kind_label("penerima"), do: "Penerima"
  def kind_label("belum_berhak"), do: "Belum berhak"
  def kind_label(other), do: other

  def wage_base_source_label("pokok_tunjangan"), do: "Gaji pokok + tunjangan tetap"
  def wage_base_source_label("rata_rata_slip"), do: "Rata-rata slip terbit"
  def wage_base_source_label("manual"), do: "Dasar manual HR (beralasan)"
  def wage_base_source_label("belum_ada"), do: "Belum ada dasar upah"
  def wage_base_source_label(other), do: other

  @doc """
  Rumus tampil di slip: penuh (≥12 bulan) atau proporsional
  bulan/12, termasuk pengali run bila bukan 1x.
  """
  def formula_label(%__MODULE__{} = slip, multiplier_bp \\ 10_000) do
    base =
      cond do
        slip.kind == "belum_berhak" ->
          "Masa kerja #{slip.service_months} bulan (<1 bulan) — belum berhak THR"

        slip.service_months >= 12 ->
          "Masa kerja #{slip.service_months} bulan — THR penuh 1 × upah sebulan"

        true ->
          "Masa kerja #{slip.service_months} bulan — THR #{slip.service_months}/12 × upah sebulan"
      end

    if multiplier_bp != 10_000 do
      base <> " × pengali #{format_multiplier(multiplier_bp)}"
    else
      base
    end
  end

  def format_multiplier(bp) when is_integer(bp) do
    value = bp / 10_000

    if value == trunc(value) do
      "#{trunc(value)}"
    else
      value |> Float.round(4) |> to_string()
    end
  end

  def changeset(payslip, attrs) do
    payslip
    |> cast(attrs, [
      :thr_run_id,
      :employee_id,
      :kind,
      :employee_status,
      :hire_date,
      :service_months,
      :wage_base_amount,
      :wage_base_source,
      :basic_salary_snapshot,
      :allowance_snapshot,
      :average_months,
      :average_months_without_slip,
      :average_detail,
      :calculated_amount,
      :final_amount,
      :amount_corrected,
      :correction_reason,
      :manual_base_amount,
      :manual_base_reason,
      :incomplete,
      :warnings,
      :manual_addition,
      :employment_end_date,
      :addition_reason,
      :basis_note
    ])
    |> validate_required([:thr_run_id, :employee_id, :kind, :employee_status])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:wage_base_source, @wage_base_sources)
    |> validate_number(:service_months, greater_than_or_equal_to: 0)
    |> validate_number(:calculated_amount, greater_than_or_equal_to: 0)
    |> validate_number(:final_amount, greater_than_or_equal_to: 0)
    |> validate_number(:wage_base_amount, greater_than_or_equal_to: 0)
    |> validate_number(:manual_base_amount, greater_than_or_equal_to: 0)
    |> validate_length(:correction_reason, max: 500)
    |> validate_length(:manual_base_reason, max: 500)
    |> validate_length(:addition_reason, max: 500)
    |> validate_length(:basis_note, max: 500)
    |> unique_constraint([:thr_run_id, :employee_id], name: :thr_payslips_run_employee_unique)
    |> assoc_constraint(:thr_run)
    |> assoc_constraint(:employee)
    |> check_constraint(:kind, name: :thr_payslips_kind_valid)
    |> check_constraint(:wage_base_source, name: :thr_payslips_wage_base_source_valid)
    |> check_constraint(:calculated_amount, name: :thr_payslips_amounts_non_negative)
  end
end
