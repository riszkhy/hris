defmodule Hris.Recruitment.Interview do
  @moduledoc """
  Satu sesi interview satu interviewer (FR-12 Sprint 14). Catatan
  hasil sensitif: hanya recruitment.view/manage + interviewer
  bersangkutan; catatan orang lain tidak bisa diubah.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(terjadwal selesai batal)
  @recommendations ~w(lanjut ragu tidak_lanjut)

  schema "interviews" do
    field :scheduled_at, :utc_datetime
    field :place, :string
    field :status, :string, default: "terjadwal"
    field :note, :string
    field :recommendation, :string
    field :submitted_at, :utc_datetime

    belongs_to :application, Hris.Recruitment.Application
    belongs_to :interviewer, Hris.Accounts.User
    belongs_to :created_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def recommendations, do: @recommendations

  def status_label("terjadwal"), do: "Terjadwal"
  def status_label("selesai"), do: "Selesai"
  def status_label("batal"), do: "Batal"
  def status_label(other), do: other

  def recommendation_label("lanjut"), do: "Lanjut"
  def recommendation_label("ragu"), do: "Ragu"
  def recommendation_label("tidak_lanjut"), do: "Tidak lanjut"
  def recommendation_label(other), do: other

  def changeset(interview, attrs) do
    interview
    |> cast(attrs, [:interviewer_id, :scheduled_at, :place])
    |> update_change(:place, &trim_or_nil/1)
    |> validate_required([:interviewer_id, :scheduled_at])
    |> validate_length(:place, max: 200)
    |> assoc_constraint(:application)
    |> assoc_constraint(:interviewer)
    |> check_constraint(:status, name: :interviews_status_must_be_valid)
    |> check_constraint(:recommendation, name: :interviews_recommendation_must_be_valid)
  end

  def note_changeset(interview, attrs) do
    interview
    |> cast(attrs, [:note, :recommendation])
    |> update_change(:note, &trim_or_nil/1)
    |> validate_required([:note, :recommendation])
    |> validate_length(:note, max: 5_000)
    |> validate_inclusion(:recommendation, @recommendations)
    |> check_constraint(:recommendation, name: :interviews_recommendation_must_be_valid)
  end

  defp trim_or_nil(nil), do: nil

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(value), do: value
end
