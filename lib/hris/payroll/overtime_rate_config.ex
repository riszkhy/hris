defmodule Hris.Payroll.OvertimeRateConfig do
  @moduledoc """
  Satu versi tarif lembur di aplikasi (Sprint 22 FR-20 §4.1).

  Versi tidak pernah diedit/dihapus; koreksi = versi baru dengan
  `effective_from` + alasan wajib. Field kosong pada versi terbaru
  berarti "belum dikonfigurasi" untuk field itu (tidak mewarisi
  versi lama); nilai 0 eksplisit berarti perusahaan memutuskan
  komponen itu memang tidak dibayar. Kelipatan libur disimpan
  basis poin bulat (20.000 = 2,0x) menghindari float. Angka tarif
  adalah keputusan perusahaan (OI-67) — tidak ada nilai bawaan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "overtime_rate_configs" do
    field :effective_from, :date
    field :rate_per_hour, :integer
    field :flat_rate, :integer
    field :daily_flat_per_hour, :integer
    field :holiday_multiplier_bp, :integer
    field :monthly_cap_minutes, :integer
    field :reason, :string

    belongs_to :created_by, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(config, attrs) do
    config
    |> cast(attrs, [
      :effective_from,
      :rate_per_hour,
      :flat_rate,
      :daily_flat_per_hour,
      :holiday_multiplier_bp,
      :monthly_cap_minutes,
      :reason,
      :created_by_id
    ])
    |> validate_required([:effective_from, :reason])
    |> validate_length(:reason, min: 3, max: 500)
    |> validate_number(:rate_per_hour, greater_than_or_equal_to: 0)
    |> validate_number(:flat_rate, greater_than_or_equal_to: 0)
    |> validate_number(:daily_flat_per_hour, greater_than_or_equal_to: 0)
    |> validate_number(:holiday_multiplier_bp, greater_than: 0)
    |> validate_number(:monthly_cap_minutes, greater_than: 0)
    |> check_constraint(:rate_per_hour, name: :overtime_rates_non_negative)
  end

  @doc "Kelipatan libur sebagai float untuk hitungan (nil bila kosong)."
  def holiday_multiplier(%__MODULE__{holiday_multiplier_bp: nil}), do: nil
  def holiday_multiplier(%__MODULE__{holiday_multiplier_bp: bp}), do: bp / 10_000
end
