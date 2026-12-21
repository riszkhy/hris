defmodule Hris.Recruitment.JobOpening do
  @moduledoc "Lowongan kerja (FR-12 Sprint 14): status draf -> dibuka -> ditutup -> selesai."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draf dibuka ditutup selesai)

  schema "job_openings" do
    field :title, :string
    field :headcount, :integer, default: 1
    field :employment_status, :string, default: "tetap"
    field :description, :string
    field :qualifications, :string
    field :opens_on, :date
    field :closes_on, :date
    field :status, :string, default: "draf"
    field :published_at, :utc_datetime
    field :closed_at, :utc_datetime

    belongs_to :department, Hris.Employees.Department
    belongs_to :position, Hris.Employees.Position
    belongs_to :created_by, Hris.Accounts.User
    has_many :applications, Hris.Recruitment.Application

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("draf"), do: "Draf"
  def status_label("dibuka"), do: "Dibuka"
  def status_label("ditutup"), do: "Ditutup"
  def status_label("selesai"), do: "Selesai"
  def status_label(other), do: other

  def changeset(opening, attrs) do
    opening
    |> cast(attrs, [
      :title,
      :department_id,
      :position_id,
      :headcount,
      :employment_status,
      :description,
      :qualifications,
      :opens_on,
      :closes_on
    ])
    |> update_change(:title, &trim_or_nil/1)
    |> update_change(:description, &trim_or_nil/1)
    |> update_change(:qualifications, &trim_or_nil/1)
    |> validate_required([:title, :headcount, :employment_status])
    |> validate_length(:title, min: 3, max: 150)
    |> validate_length(:description, max: 5_000)
    |> validate_length(:qualifications, max: 5_000)
    |> validate_number(:headcount, greater_than_or_equal_to: 1, less_than_or_equal_to: 1_000)
    |> validate_inclusion(:employment_status, Hris.Employees.Employee.statuses())
    |> validate_date_range()
    |> assoc_constraint(:department)
    |> assoc_constraint(:position)
    |> check_constraint(:status, name: :job_openings_status_must_be_valid)
    |> check_constraint(:employment_status,
      name: :job_openings_employment_status_must_be_valid
    )
    |> check_constraint(:headcount, name: :job_openings_headcount_positive)
    |> check_constraint(:closes_on, name: :job_openings_date_range_valid)
  end

  defp validate_date_range(changeset) do
    opens_on = get_field(changeset, :opens_on)
    closes_on = get_field(changeset, :closes_on)

    if opens_on && closes_on && Date.compare(closes_on, opens_on) == :lt do
      add_error(changeset, :closes_on, "tanggal tutup tidak boleh sebelum tanggal buka")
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
