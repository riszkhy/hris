defmodule Hris.Appraisal.Template do
  @moduledoc """
  Template penilaian appraisal (FR-13 Sprint 15, OI-30): satu
  template dipakai satu siklus untuk semua peserta; aspeknya disalin
  ke siklus saat siklus dibuat sehingga suntingan template tidak
  mengubah siklus yang sudah ada. Template terpakai tidak bisa
  dihapus, hanya dinonaktifkan (`active` false).
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "appraisal_templates" do
    field :name, :string
    field :description, :string
    field :active, :boolean, default: true

    belongs_to :created_by, Hris.Accounts.User
    has_many :aspects, Hris.Appraisal.TemplateAspect, preload_order: [asc: :position, asc: :id]
    has_many :cycles, Hris.Appraisal.Cycle

    timestamps(type: :utc_datetime)
  end

  def changeset(template, attrs) do
    template
    |> cast(attrs, [:name, :description, :active])
    |> validate_required([:name])
    |> validate_length(:name, max: 150)
    |> unique_constraint(:name)
  end
end
