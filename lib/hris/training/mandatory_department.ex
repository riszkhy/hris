defmodule Hris.Training.MandatoryDepartment do
  @moduledoc """
  Cakupan departemen pelatihan wajib (FR-14 Sprint 16, OI-31 §7.1):
  katalog wajib tanpa baris departemen maupun jabatan berlaku untuk
  semua karyawan aktif; karyawan masuk cakupan bila departemennya
  ada di daftar ini ATAU jabatannya ada di daftar jabatan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "training_mandatory_departments" do
    belongs_to :catalog, Hris.Training.Catalog
    belongs_to :department, Hris.Employees.Department

    timestamps(type: :utc_datetime)
  end

  def changeset(row, attrs) do
    row
    |> cast(attrs, [:catalog_id, :department_id])
    |> validate_required([:catalog_id, :department_id])
    |> unique_constraint([:catalog_id, :department_id],
      name: :training_mandatory_departments_pair_unique
    )
    |> assoc_constraint(:catalog)
    |> assoc_constraint(:department)
  end
end
