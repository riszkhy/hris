defmodule Hris.Onboarding.EmployeeOnboarding do
  @moduledoc """
  Onboarding satu karyawan satu periode mulai (FR-15 Sprint 17
  §4). Snapshot nama/departemen/jabatan/atasan saat mulai supaya
  riwayat tetap terbaca sesudah karyawan pindah. Satu yang
  `berjalan` per karyawan ditegakkan partial unique index.
  Status: berjalan -> selesai | dibatalkan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(berjalan selesai dibatalkan)
  @sources ~w(manual rekrutmen)

  schema "employee_onboardings" do
    field :start_on, :date
    field :status, :string, default: "berjalan"
    field :source, :string, default: "manual"
    field :snapshot_name, :string
    field :snapshot_department, :string
    field :snapshot_position, :string
    field :snapshot_supervisor_name, :string
    field :completed_at, :utc_datetime
    field :completed_reason, :string
    field :cancelled_at, :utc_datetime
    field :cancelled_reason, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :template, Hris.Onboarding.Template
    belongs_to :department, Hris.Employees.Department
    belongs_to :position, Hris.Employees.Position
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :started_by, Hris.Accounts.User
    belongs_to :completed_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User
    has_many :tasks, Hris.Onboarding.Task, foreign_key: :onboarding_id
    has_many :history, Hris.Onboarding.History, foreign_key: :onboarding_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def sources, do: @sources

  def status_label("berjalan"), do: "Berjalan"
  def status_label("selesai"), do: "Selesai"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label(other), do: other

  def source_label("manual"), do: "Manual oleh HR"
  def source_label("rekrutmen"), do: "Otomatis dari rekrutmen"
  def source_label(other), do: other

  def changeset(onboarding, attrs) do
    onboarding
    |> cast(attrs, [
      :employee_id,
      :template_id,
      :start_on,
      :status,
      :source,
      :snapshot_name,
      :snapshot_department,
      :snapshot_position,
      :snapshot_supervisor_name,
      :department_id,
      :position_id,
      :supervisor_id,
      :started_by_id,
      :completed_at,
      :completed_by_id,
      :completed_reason,
      :cancelled_at,
      :cancelled_by_id,
      :cancelled_reason
    ])
    |> validate_required([:employee_id, :start_on, :status, :source, :snapshot_name])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:source, @sources)
    |> assoc_constraint(:employee)
    |> assoc_constraint(:template)
    |> assoc_constraint(:department)
    |> assoc_constraint(:position)
    |> assoc_constraint(:supervisor)
    |> unique_constraint(:employee_id,
      name: :employee_onboardings_one_running_per_employee,
      message: "karyawan ini sudah punya onboarding berjalan"
    )
    |> check_constraint(:status, name: :employee_onboardings_status_valid)
    |> check_constraint(:source, name: :employee_onboardings_source_valid)
    |> check_constraint(:cancelled_reason,
      name: :employee_onboardings_cancelled_needs_reason
    )
    |> check_constraint(:completed_at, name: :employee_onboardings_completed_needs_at)
  end
end
