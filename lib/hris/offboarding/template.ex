defmodule Hris.Offboarding.Template do
  @moduledoc """
  Template checklist offboarding (FR-16 Sprint 18). Satu template
  bawaan (`is_default`) dipakai semua offboarding baru, pola
  onboarding Sprint 17.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "offboarding_templates" do
    field :name, :string
    field :description, :string
    field :is_default, :boolean, default: false
    field :active, :boolean, default: true

    belongs_to :created_by, Hris.Accounts.User
    belongs_to :updated_by, Hris.Accounts.User
    has_many :tasks, Hris.Offboarding.TemplateTask

    timestamps(type: :utc_datetime)
  end

  def changeset(template, attrs) do
    template
    |> cast(attrs, [:name, :description, :is_default, :active])
    |> validate_required([:name])
    |> validate_length(:name, max: 150)
    |> unique_constraint(:is_default, name: :offboarding_templates_one_default)
  end
end
