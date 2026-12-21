defmodule Hris.Appraisal.Goal do
  @moduledoc """
  Goal peserta appraisal (FR-13 Sprint 15): 3-5 per peserta, bobot
  berjumlah 100 saat diajukan, terkunci sesudah disetujui.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "appraisal_goals" do
    field :title, :string
    field :target, :string
    field :weight, :integer, default: 0
    field :position, :integer, default: 0

    belongs_to :participant, Hris.Appraisal.Participant
    belongs_to :created_by, Hris.Accounts.User
    has_many :scores, Hris.Appraisal.Score

    timestamps(type: :utc_datetime)
  end

  def changeset(goal, attrs) do
    goal
    |> cast(attrs, [:title, :target, :weight, :position])
    |> validate_required([:title])
    |> validate_length(:title, max: 200)
    |> validate_number(:weight, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> check_constraint(:weight, name: :appraisal_goals_weight_valid)
  end
end
