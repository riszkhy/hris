defmodule Hris.Payroll.Run do
  @moduledoc """
  Satu periode payroll (FR-07): cut-off 21 bulan lalu – 20 bulan ini,
  gajian + slip terbit tanggal 25. Status `draft` (bisa digenerate
  ulang & dikoreksi HR pada jendela 21–25) → `published` (immutable,
  slip terlihat karyawan).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draft published)

  schema "payroll_runs" do
    field :period_start, :date
    field :period_end, :date
    field :payday_date, :date
    field :status, :string, default: "draft"
    field :published_at, :utc_datetime

    belongs_to :created_by, Hris.Accounts.User
    belongs_to :published_by, Hris.Accounts.User
    has_many :payslips, Hris.Payroll.Payslip, foreign_key: :payroll_run_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def status_label("draft"), do: "Draf"
  def status_label("published"), do: "Terbit"
  def status_label(other), do: other

  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :period_start,
      :period_end,
      :payday_date,
      :status,
      :published_at,
      :created_by_id,
      :published_by_id
    ])
    |> validate_required([:period_start, :period_end, :payday_date, :status])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint(:payday_date)
    |> check_constraint(:status, name: :payroll_runs_status_valid)
    |> check_constraint(:period_end, name: :payroll_runs_period_valid)
  end
end
