defmodule Hris.Employees.Department do
  @moduledoc "Departemen perusahaan (FR-01)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "departments" do
    field :name, :string

    has_many :positions, Hris.Employees.Position
    has_many :employees, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  def changeset(department, attrs) do
    department
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_length(:name, max: 100)
    |> unique_constraint(:name)
  end
end
