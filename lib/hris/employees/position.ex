defmodule Hris.Employees.Position do
  @moduledoc "Jabatan, terikat ke satu departemen (FR-01)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "positions" do
    field :name, :string

    belongs_to :department, Hris.Employees.Department
    has_many :employees, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  def changeset(position, attrs) do
    position
    |> cast(attrs, [:name, :department_id])
    |> validate_required([:name])
    |> validate_length(:name, max: 100)
    |> assoc_constraint(:department)
  end
end
