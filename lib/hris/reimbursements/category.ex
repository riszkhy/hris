defmodule Hris.Reimbursements.Category do
  @moduledoc """
  Kategori reimbursement konfigurasi HR (FR-24 Sprint 24 §3.1):
  nama, aktif, batas per klaim/per bulan opsional (kosong =
  tanpa batas, tidak dikarang OI-79), flag kena pajak (default
  tidak: penggantian berbukti riil), wajib atasan atau langsung
  HR. Seed label saja lewat bootstrap; HR mengubah/menghapus.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "reimbursement_categories" do
    field :name, :string
    field :active, :boolean, default: true
    field :max_per_claim, :integer
    field :max_per_month, :integer
    field :taxable, :boolean, default: false
    field :requires_supervisor, :boolean, default: true
    field :sort_order, :integer, default: 0

    belongs_to :updated_by, Hris.Accounts.User
    has_many :claims, Hris.Reimbursements.Claim, foreign_key: :category_id

    timestamps(type: :utc_datetime)
  end

  def changeset(category, attrs) do
    category
    |> cast(attrs, [
      :name,
      :active,
      :max_per_claim,
      :max_per_month,
      :taxable,
      :requires_supervisor,
      :sort_order,
      :updated_by_id
    ])
    |> update_change(:name, &trim/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 2, max: 80)
    |> validate_number(:max_per_claim, greater_than: 0)
    |> validate_number(:max_per_month, greater_than: 0)
    |> unique_constraint(:name, name: :reimbursement_categories_name_unique)
    |> check_constraint(:max_per_claim, name: :reimbursement_categories_limits_positive)
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value
end
