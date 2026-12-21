defmodule Hris.Appraisal.Score do
  @moduledoc """
  Nilai 1-5 per aspek/goal dari penilaian diri atau atasan
  (FR-13 Sprint 15). Nilai diri bahan diskusi, tidak masuk nilai
  akhir; nilai akhir dari nilai atasan berbobot.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "appraisal_scores" do
    field :kind, :string
    field :rater_kind, :string
    field :value, :integer
    field :comment, :string

    belongs_to :participant, Hris.Appraisal.Participant
    belongs_to :cycle_aspect, Hris.Appraisal.CycleAspect
    belongs_to :goal, Hris.Appraisal.Goal

    timestamps(type: :utc_datetime)
  end

  def changeset(score, attrs) do
    score
    |> cast(attrs, [:kind, :cycle_aspect_id, :goal_id, :rater_kind, :value, :comment])
    |> validate_required([:kind, :rater_kind, :value])
    |> validate_inclusion(:kind, ~w(aspek goal))
    |> validate_inclusion(:rater_kind, ~w(diri atasan))
    |> validate_number(:value, greater_than_or_equal_to: 1, less_than_or_equal_to: 5)
    |> check_constraint(:value, name: :appraisal_scores_value_valid)
    |> check_constraint(:kind, name: :appraisal_scores_kind_valid)
  end
end
