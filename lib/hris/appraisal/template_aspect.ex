defmodule Hris.Appraisal.TemplateAspect do
  @moduledoc "Aspek penilaian dalam template appraisal (bobot persen, jumlah wajib 100)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "appraisal_template_aspects" do
    field :name, :string
    field :description, :string
    field :weight, :integer
    field :position, :integer, default: 0

    belongs_to :template, Hris.Appraisal.Template

    timestamps(type: :utc_datetime)
  end

  def changeset(aspect, attrs) do
    aspect
    |> cast(attrs, [:name, :description, :weight, :position])
    |> validate_required([:name, :weight])
    |> validate_length(:name, max: 150)
    |> validate_number(:weight, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> check_constraint(:weight, name: :appraisal_template_aspects_weight_valid)
  end
end
