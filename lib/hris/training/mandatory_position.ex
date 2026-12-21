defmodule Hris.Training.MandatoryPosition do
  @moduledoc """
  Cakupan jabatan pelatihan wajib (FR-14 Sprint 16, OI-31 §7.1):
  lihat `Hris.Training.MandatoryDepartment`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "training_mandatory_positions" do
    belongs_to :catalog, Hris.Training.Catalog
    belongs_to :position, Hris.Employees.Position

    timestamps(type: :utc_datetime)
  end

  def changeset(row, attrs) do
    row
    |> cast(attrs, [:catalog_id, :position_id])
    |> validate_required([:catalog_id, :position_id])
    |> unique_constraint([:catalog_id, :position_id],
      name: :training_mandatory_positions_pair_unique
    )
    |> assoc_constraint(:catalog)
    |> assoc_constraint(:position)
  end
end
