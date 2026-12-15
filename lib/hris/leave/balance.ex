defmodule Hris.Leave.Balance do
  @moduledoc """
  Saldo cuti tahunan per karyawan per tahun (FR-06, SRS §4.3).

  Model: satu baris per karyawan per tahun berisi jatah tahun berjalan
  (`entitlement_days`, 12 hari), bawaan tahun sebelumnya
  (`carryover_days`, maks 12 hari, hangus lewat 6 bulan —
  `carryover_expires_on` 30 Juni tahun ini), dan pemakaian yang
  dipisah antara bawaan (`carryover_used_days`) dan jatah tahun
  berjalan (`used_days`) supaya sisa tahun berjalan vs bawaan bisa
  ditampilkan terpisah dan carryover tahun berikutnya dihitung dari
  sisa jatah tahun berjalan saja (bawaan yang hangus tidak dibawa
  lagi). Pemotongan hanya terjadi saat approval final cuti tahunan,
  bawaan dipakai lebih dulu untuk hari cuti sampai tanggal hangus.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "leave_balances" do
    field :year, :integer
    field :entitlement_days, :integer, default: 12
    field :carryover_days, :integer, default: 0
    field :carryover_expires_on, :date
    field :carryover_used_days, :integer, default: 0
    field :used_days, :integer, default: 0

    belongs_to :employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  @doc "Sisa bawaan yang belum dipakai (belum mempertimbangkan hangus)."
  def carryover_remaining(%__MODULE__{} = balance) do
    balance.carryover_days - balance.carryover_used_days
  end

  @doc "Sisa jatah tahun berjalan yang belum dipakai."
  def entitlement_remaining(%__MODULE__{} = balance) do
    balance.entitlement_days - balance.used_days
  end

  @doc """
  True bila bawaan sudah hangus pada `today` (lewat 30 Juni).
  Bawaan masih bisa dipakai untuk hari cuti sampai tanggal hangus.
  """
  def carryover_expired?(%__MODULE__{carryover_expires_on: nil}, _today), do: false

  def carryover_expired?(%__MODULE__{carryover_expires_on: expires_on}, today) do
    Date.compare(today, expires_on) == :gt
  end

  def changeset(balance, attrs) do
    balance
    |> cast(attrs, [
      :employee_id,
      :year,
      :entitlement_days,
      :carryover_days,
      :carryover_expires_on,
      :carryover_used_days,
      :used_days
    ])
    |> validate_required([:employee_id, :year])
    |> validate_number(:entitlement_days, greater_than_or_equal_to: 0)
    |> validate_number(:carryover_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 12)
    |> validate_number(:carryover_used_days, greater_than_or_equal_to: 0)
    |> validate_number(:used_days, greater_than_or_equal_to: 0)
    |> assoc_constraint(:employee)
    |> unique_constraint([:employee_id, :year])
    |> check_constraint(:carryover_days, name: :leave_balances_days_must_be_valid)
  end
end
