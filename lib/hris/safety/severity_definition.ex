defmodule Hris.Safety.SeverityDefinition do
  @moduledoc """
  Definisi operasional keparahan K3 (FR-19 §3.2): teks konfigurasi
  yang disunting HR/ahli K3. Bawaan hanya label + contoh berlabel
  contoh; sistem tidak mengarang definisi medis.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "k3_severity_definitions" do
    field :severity, :string
    field :definition, :string

    belongs_to :updated_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(definition, attrs) do
    definition
    |> cast(attrs, [:severity, :definition])
    |> validate_required([:severity, :definition], message: "wajib diisi")
    |> validate_inclusion(:severity, Hris.Safety.Report.severities())
    |> validate_length(:definition, max: 2_000)
    |> unique_constraint(:severity)
    |> check_constraint(:severity, name: :k3_severity_def_valid)
  end
end
