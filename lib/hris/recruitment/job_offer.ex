defmodule Hris.Recruitment.JobOffer do
  @moduledoc """
  Penawaran kerja (OI-27 default): nominal dicatat, hanya terlihat
  recruitment.manage, tidak masuk export/notifikasi, tidak otomatis
  menjadi konfigurasi gaji payroll.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(diajukan diterima ditolak kedaluwarsa digantikan)

  schema "job_offers" do
    field :employment_status, :string, default: "tetap"
    field :start_on, :date
    field :valid_until, :date
    field :offered_salary, :integer
    field :note, :string
    field :status, :string, default: "diajukan"
    field :decided_at, :utc_datetime

    belongs_to :application, Hris.Recruitment.Application
    belongs_to :department, Hris.Employees.Department
    belongs_to :position, Hris.Employees.Position
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :created_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("diajukan"), do: "Diajukan"
  def status_label("diterima"), do: "Diterima"
  def status_label("ditolak"), do: "Ditolak"
  def status_label("kedaluwarsa"), do: "Kedaluwarsa"
  def status_label("digantikan"), do: "Digantikan"
  def status_label(other), do: other

  def changeset(offer, attrs) do
    offer
    |> cast(attrs, [
      :department_id,
      :position_id,
      :employment_status,
      :supervisor_id,
      :start_on,
      :valid_until,
      :offered_salary,
      :note
    ])
    |> update_change(:note, &trim_or_nil/1)
    |> validate_required([:employment_status])
    |> validate_inclusion(:employment_status, Hris.Employees.Employee.statuses())
    |> validate_number(:offered_salary, greater_than: 0)
    |> validate_length(:note, max: 2_000)
    |> unique_constraint(:application_id, name: :job_offers_one_pending_per_application)
    |> assoc_constraint(:application)
    |> assoc_constraint(:department)
    |> assoc_constraint(:position)
    |> assoc_constraint(:supervisor)
    |> check_constraint(:status, name: :job_offers_status_must_be_valid)
    |> check_constraint(:employment_status, name: :job_offers_employment_status_must_be_valid)
    |> check_constraint(:offered_salary, name: :job_offers_salary_positive)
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
