defmodule Hris.Loans.Config do
  @moduledoc """
  Konfigurasi batas kasbon HR (FR-25 Sprint 24 §4.1): nominal
  maks, maks kelipatan gaji pokok, tenor maks, masa kerja
  minimum, maks kasbon aktif bersamaan — semua kosong secara
  default = belum dikonfigurasi, tampil jujur, tidak dikarang
  (OI-81). Terisi = pengajuan di atas batas ditolak. Mode
  kesepakatan tertulis wajib mana juga konfigurasi (default
  persetujuan aplikasi + arsip ringkasan, [konfirmasi HR/ahli]
  OI-83). Tanpa bunga (OI-82): tidak ada field bunga.
  Singleton satu baris `singleton_key = "default"`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @agreement_modes ~w(aplikasi tanda_tangan keduanya)

  schema "loan_configs" do
    field :singleton_key, :string, default: "default"
    field :max_amount, :integer
    field :max_salary_multiple, :decimal
    field :max_tenor_months, :integer
    field :min_tenure_months, :integer
    field :max_active_loans, :integer
    field :agreement_mode, :string, default: "aplikasi"

    belongs_to :updated_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def agreement_modes, do: @agreement_modes

  def agreement_mode_label("aplikasi"),
    do: "Persetujuan aplikasi + arsip ringkasan (tanda tangan opsional)"

  def agreement_mode_label("tanda_tangan"),
    do: "Unggah tanda tangan basah wajib (persetujuan aplikasi opsional)"

  def agreement_mode_label("keduanya"),
    do: "Persetujuan aplikasi + unggah tanda tangan basah, keduanya wajib"

  def agreement_mode_label(other), do: other

  @doc "True bila belum ada batas apa pun yang dikonfigurasi HR."
  def unconfigured?(%__MODULE__{} = config) do
    is_nil(config.max_amount) and is_nil(config.max_salary_multiple) and
      is_nil(config.max_tenor_months) and is_nil(config.min_tenure_months) and
      is_nil(config.max_active_loans)
  end

  def changeset(config, attrs) do
    config
    |> cast(attrs, [
      :singleton_key,
      :max_amount,
      :max_salary_multiple,
      :max_tenor_months,
      :min_tenure_months,
      :max_active_loans,
      :agreement_mode,
      :updated_by_id
    ])
    |> validate_required([:singleton_key, :agreement_mode])
    |> validate_number(:max_amount, greater_than: 0)
    |> validate_number(:max_salary_multiple, greater_than: 0)
    |> validate_number(:max_tenor_months, greater_than: 0)
    |> validate_number(:min_tenure_months, greater_than_or_equal_to: 0)
    |> validate_number(:max_active_loans, greater_than: 0)
    |> validate_inclusion(:agreement_mode, @agreement_modes)
    |> unique_constraint(:singleton_key, name: :loan_configs_singleton_unique)
    |> check_constraint(:max_amount, name: :loan_configs_limits_valid)
  end
end
