defmodule Hris.Onboarding.Template do
  @moduledoc """
  Template checklist onboarding (FR-15 Sprint 17). Satu template
  bawaan (`is_default`) dipakai semua onboarding baru; struktur
  mendukung banyak template tapi pilihan per onboarding ditunda
  sampai ada kebutuhan nyata (spesifikasi §3.1).
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "onboarding_templates" do
    field :name, :string
    field :description, :string
    field :is_default, :boolean, default: false
    field :active, :boolean, default: true

    belongs_to :created_by, Hris.Accounts.User
    belongs_to :updated_by, Hris.Accounts.User
    has_many :tasks, Hris.Onboarding.TemplateTask

    timestamps(type: :utc_datetime)
  end

  def changeset(template, attrs) do
    template
    |> cast(attrs, [:name, :description, :is_default, :active])
    |> validate_required([:name])
    |> validate_length(:name, max: 150)
    |> unique_constraint(:is_default, name: :onboarding_templates_one_default)
  end
end
