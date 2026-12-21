defmodule Hris.Recruitment.ApplicationTest do
  @moduledoc "Hasil tes lamaran (skor 0-100, bukan penentu otomatis)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "application_tests" do
    field :kind, :string
    field :score, :integer
    field :result_note, :string

    belongs_to :application, Hris.Recruitment.Application
    belongs_to :recorded_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(test, attrs) do
    test
    |> cast(attrs, [:kind, :score, :result_note])
    |> update_change(:kind, &trim_or_nil/1)
    |> update_change(:result_note, &trim_or_nil/1)
    |> validate_required([:kind])
    |> validate_length(:kind, max: 100)
    |> validate_length(:result_note, max: 2_000)
    |> validate_number(:score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_score_or_note()
    |> assoc_constraint(:application)
    |> check_constraint(:score, name: :application_tests_score_range)
  end

  defp validate_score_or_note(changeset) do
    if is_nil(get_field(changeset, :score)) and get_field(changeset, :result_note) in [nil, ""] do
      add_error(changeset, :score, "skor atau catatan hasil wajib diisi")
    else
      changeset
    end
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
