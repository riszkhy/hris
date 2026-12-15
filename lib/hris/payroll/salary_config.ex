defmodule Hris.Payroll.SalaryConfig do
  @moduledoc """
  Konfigurasi gaji per karyawan yang diisi HR (FR-07).

  Semua nominal rupiah bulat dan nullable: kolom kosong berarti HR
  belum mengisi (bukan nol), dan payroll tidak mengarang angka
  bawaan — karyawan yang konfigurasinya belum lengkap tidak dibuatkan
  slip dan dilaporkan ke HR. Isi 0 secara eksplisit bila komponen
  memang tidak ada.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @amount_fields [
    :basic_salary,
    :allowance,
    :meal_daily_rate,
    :transport_daily_rate,
    :daily_wage
  ]

  schema "employee_salary_configs" do
    field :basic_salary, :integer
    field :allowance, :integer
    field :meal_daily_rate, :integer
    field :transport_daily_rate, :integer
    field :daily_wage, :integer
    # Harian: program BPJS selain JKK/JKM hanya bila terdaftar (OI-08).
    field :bpjs_full_enrolled, :boolean, default: false

    belongs_to :employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  def amount_fields, do: @amount_fields

  def changeset(config, attrs) do
    config
    |> cast(attrs, @amount_fields ++ [:bpjs_full_enrolled])
    |> validate_amounts()
    |> unique_constraint(:employee_id)
    |> assoc_constraint(:employee)
    |> check_constraint(:basic_salary, name: :salary_config_amounts_non_negative)
  end

  defp validate_amounts(changeset) do
    Enum.reduce(@amount_fields, changeset, fn field, changeset ->
      validate_number(changeset, field, greater_than_or_equal_to: 0)
    end)
  end
end
