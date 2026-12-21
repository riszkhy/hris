defmodule Hris.Appraisal.CycleAspect do
  @moduledoc """
  Salinan aspek template ke siklus (FR-13 Sprint 15): bisa diubah HR
  selama siklus draf, terkunci sesudah siklus berjalan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "appraisal_cycle_aspects" do
    field :name, :string
    field :description, :string
    field :weight, :integer
    field :position, :integer, default: 0

    belongs_to :cycle, Hris.Appraisal.Cycle
    has_many :scores, Hris.Appraisal.Score

    timestamps(type: :utc_datetime)
  end

  def changeset(aspect, attrs) do
    aspect
    |> cast(attrs, [:name, :description, :weight, :position])
    |> validate_required([:name, :weight])
    |> validate_length(:name, max: 150)
    |> validate_number(:weight, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> check_constraint(:weight, name: :appraisal_cycle_aspects_weight_valid)
  end
end
