defmodule Hris.Appraisal.Cycle do
  @moduledoc """
  Siklus appraisal tahunan (FR-13 Sprint 15, OI-29 1x/tahun):
  status `draf -> berjalan -> kalibrasi -> diterbitkan -> ditutup`,
  tidak bisa mundur. Bobot goals vs aspek diatur saat draf
  (bawaan 40/60) dan terkunci sesudah berjalan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draf berjalan kalibrasi diterbitkan ditutup)

  schema "appraisal_cycles" do
    field :name, :string
    field :year, :integer
    field :period_start, :date
    field :period_end, :date
    field :goals_weight, :integer, default: 40
    field :aspects_weight, :integer, default: 60
    field :status, :string, default: "draf"
    field :goals_deadline, :date
    field :self_deadline, :date
    field :supervisor_deadline, :date
    field :calibration_deadline, :date
    field :opened_at, :utc_datetime
    field :published_at, :utc_datetime
    field :closed_at, :utc_datetime

    belongs_to :template, Hris.Appraisal.Template
    belongs_to :created_by, Hris.Accounts.User
    belongs_to :opened_by, Hris.Accounts.User
    belongs_to :closed_by, Hris.Accounts.User
    has_many :aspects, Hris.Appraisal.CycleAspect, preload_order: [asc: :position, asc: :id]
    has_many :participants, Hris.Appraisal.Participant

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("draf"), do: "Draf"
  def status_label("berjalan"), do: "Berjalan"
  def status_label("kalibrasi"), do: "Kalibrasi"
  def status_label("diterbitkan"), do: "Diterbitkan"
  def status_label("ditutup"), do: "Ditutup"
  def status_label(other), do: other

  def changeset(cycle, attrs) do
    cycle
    |> cast(attrs, [
      :name,
      :year,
      :period_start,
      :period_end,
      :template_id,
      :goals_weight,
      :aspects_weight,
      :goals_deadline,
      :self_deadline,
      :supervisor_deadline,
      :calibration_deadline
    ])
    |> validate_required([:name, :year, :template_id])
    |> validate_length(:name, max: 150)
    |> validate_number(:year, greater_than_or_equal_to: 2000, less_than_or_equal_to: 2100)
    |> validate_number(:goals_weight, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:aspects_weight, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_weights_sum()
    |> validate_period()
    |> assoc_constraint(:template)
    |> check_constraint(:status, name: :appraisal_cycles_status_must_be_valid)
    |> check_constraint(:goals_weight, name: :appraisal_cycles_weights_valid)
    |> check_constraint(:period_end, name: :appraisal_cycles_period_valid)
    |> unique_constraint(:year, name: :appraisal_cycles_one_active_per_year)
  end

  defp validate_weights_sum(changeset) do
    goals = get_field(changeset, :goals_weight)
    aspects = get_field(changeset, :aspects_weight)

    if is_integer(goals) and is_integer(aspects) and goals + aspects != 100 do
      add_error(changeset, :goals_weight, "bobot goals + aspek harus berjumlah 100")
    else
      changeset
    end
  end

  defp validate_period(changeset) do
    start_date = get_field(changeset, :period_start)
    end_date = get_field(changeset, :period_end)

    if start_date && end_date && Date.compare(end_date, start_date) == :lt do
      add_error(changeset, :period_end, "akhir periode tidak boleh sebelum awal periode")
    else
      changeset
    end
  end
end
