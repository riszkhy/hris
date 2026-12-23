defmodule Hris.Safety.Person do
  @moduledoc """
  Pihak terlibat/saksi laporan K3 (FR-19 §5). Nama hanya terlihat
  `k3.manage` dan investigator.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(saksi terlibat penolong)

  schema "k3_report_people" do
    field :name, :string
    field :role, :string

    belongs_to :report, Hris.Safety.Report
    belongs_to :employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  def role_label("saksi"), do: "Saksi"
  def role_label("terlibat"), do: "Terlibat"
  def role_label("penolong"), do: "Penolong"
  def role_label(other), do: other || "-"

  def display_name(%__MODULE__{employee: %Hris.Employees.Employee{name: name}}), do: name
  def display_name(%__MODULE__{name: name}), do: name || "-"

  def changeset(person, attrs) do
    person
    |> cast(attrs, [:employee_id, :name, :role])
    |> validate_required([:role], message: "wajib diisi")
    |> validate_inclusion(:role, @roles)
    |> validate_length(:name, max: 255)
    |> validate_identity()
    |> assoc_constraint(:employee)
    |> check_constraint(:employee_id, name: :k3_people_identity_present)
  end

  defp validate_identity(changeset) do
    if get_field(changeset, :employee_id) || present?(get_field(changeset, :name)) do
      changeset
    else
      add_error(changeset, :employee_id, "pilih karyawan atau isi nama")
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
