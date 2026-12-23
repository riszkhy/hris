defmodule Hris.Offboarding.EmployeeOffboarding do
  @moduledoc """
  Offboarding satu karyawan satu peristiwa keluar (FR-16 Sprint
  18 §3/§5). Jenis keluar resign/kontrak_selesai/pensiun/phk/
  meninggal; rincian alasan hanya `offboarding.manage`, tidak
  masuk notifikasi/email/laporan/panel. Snapshot identitas +
  snapshot sisa cuti (§6.2) supaya riwayat tetap terbaca sesudah
  karyawan nonaktif. Satu yang `berjalan` per karyawan ditegakkan
  partial unique index. Status: berjalan -> selesai | dibatalkan.
  Pembatalan tidak mengaktifkan kembali akun/karyawan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Hris.Offboarding.TemplateTask

  @statuses ~w(berjalan selesai dibatalkan)

  schema "employee_offboardings" do
    field :exit_type, :string
    field :notice_on, :date
    field :effective_on, :date
    field :exit_reason_detail, :string
    field :notify_employee, :boolean, default: true
    field :status, :string, default: "berjalan"
    field :snapshot_name, :string
    field :snapshot_code, :string
    field :snapshot_department, :string
    field :snapshot_position, :string
    field :snapshot_status, :string
    field :snapshot_supervisor_name, :string
    field :snapshot_hire_date, :date
    field :leave_snapshot_year, :integer
    field :leave_entitlement_days, :integer
    field :leave_carryover_days, :integer
    field :leave_carryover_expires_on, :date
    field :leave_used_days, :integer
    field :leave_remaining_days, :integer
    field :leave_daily_tbd, :boolean, default: false
    field :leave_snapshot_at, :utc_datetime

    field :completed_at, :utc_datetime
    field :completed_reason, :string
    field :cancelled_at, :utc_datetime
    field :cancelled_reason, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :template, Hris.Offboarding.Template
    belongs_to :department, Hris.Employees.Department
    belongs_to :position, Hris.Employees.Position
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :leave_snapshot_by, Hris.Accounts.User
    belongs_to :started_by, Hris.Accounts.User
    belongs_to :completed_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User
    has_many :tasks, Hris.Offboarding.Task, foreign_key: :offboarding_id
    has_many :history, Hris.Offboarding.History, foreign_key: :offboarding_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def exit_types, do: TemplateTask.exit_types()
  def exit_type_label(type), do: TemplateTask.exit_type_label(type)

  def status_label("berjalan"), do: "Berjalan"
  def status_label("selesai"), do: "Selesai"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label(other), do: other

  def changeset(offboarding, attrs) do
    offboarding
    |> cast(attrs, [
      :employee_id,
      :template_id,
      :exit_type,
      :notice_on,
      :effective_on,
      :exit_reason_detail,
      :notify_employee,
      :status,
      :snapshot_name,
      :snapshot_code,
      :snapshot_department,
      :snapshot_position,
      :snapshot_status,
      :snapshot_supervisor_name,
      :snapshot_hire_date,
      :department_id,
      :position_id,
      :supervisor_id,
      :leave_snapshot_year,
      :leave_entitlement_days,
      :leave_carryover_days,
      :leave_carryover_expires_on,
      :leave_used_days,
      :leave_remaining_days,
      :leave_daily_tbd,
      :leave_snapshot_at,
      :leave_snapshot_by_id,
      :started_by_id,
      :completed_at,
      :completed_by_id,
      :completed_reason,
      :cancelled_at,
      :cancelled_by_id,
      :cancelled_reason
    ])
    |> validate_required([
      :employee_id,
      :exit_type,
      :effective_on,
      :status,
      :snapshot_name
    ])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:exit_type, exit_types())
    |> validate_meninggal_no_notify()
    |> assoc_constraint(:employee)
    |> assoc_constraint(:template)
    |> assoc_constraint(:department)
    |> assoc_constraint(:position)
    |> assoc_constraint(:supervisor)
    |> unique_constraint(:employee_id,
      name: :employee_offboardings_one_running_per_employee,
      message: "karyawan ini sudah punya offboarding berjalan"
    )
    |> check_constraint(:status, name: :employee_offboardings_status_valid)
    |> check_constraint(:exit_type, name: :employee_offboardings_exit_type_valid)
    |> check_constraint(:notify_employee,
      name: :employee_offboardings_meninggal_no_notify
    )
    |> check_constraint(:cancelled_reason,
      name: :employee_offboardings_cancelled_needs_reason
    )
    |> check_constraint(:completed_at, name: :employee_offboardings_completed_needs_at)
  end

  defp validate_meninggal_no_notify(changeset) do
    if get_field(changeset, :exit_type) == "meninggal" and
         get_field(changeset, :notify_employee) do
      add_error(changeset, :notify_employee, "karyawan meninggal tidak dikabari sistem")
    else
      changeset
    end
  end
end
