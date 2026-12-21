defmodule Hris.Recruitment.StageHistory do
  @moduledoc "Riwayat perpindahan tahap lamaran (aktor + waktu + catatan)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "application_stage_history" do
    field :from_stage, :string
    field :to_stage, :string
    field :note, :string

    belongs_to :application, Hris.Recruitment.Application
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:application_id, :from_stage, :to_stage, :actor_id, :note])
    |> validate_required([:application_id, :to_stage])
    |> validate_inclusion(:to_stage, Hris.Recruitment.Application.stages())
    |> assoc_constraint(:application)
    |> assoc_constraint(:actor)
  end
end
