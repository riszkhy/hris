defmodule Hris.Onboarding.Task do
  @moduledoc """
  Tugas onboarding hasil snapshot template (FR-15 Sprint 17 §4-§6).
  Tugas manual dicentang penanggung jawabnya (`status`
  belum/selesai/dilewati). Tugas otomatis statusnya dihitung dari
  data nyata setiap dibaca — `status` tersimpan hanya untuk
  dilewati beralasan, `auto_completed_at` mencatat pertama kali
  terpenuhi (worker harian) supaya data yang kemudian hilang
  tampil kembali belum selesai berpenanda pernah terpenuhi.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Hris.Onboarding.TemplateTask

  @statuses ~w(belum selesai dilewati)

  schema "onboarding_tasks" do
    field :title, :string
    field :description, :string
    field :assignee_kind, :string, default: "hr"
    field :assignee_label, :string
    field :kind, :string, default: "manual"
    field :due_on, :date
    field :sort_order, :integer, default: 0
    field :status, :string, default: "belum"
    field :completed_at, :utc_datetime
    field :completion_note, :string
    field :skipped_at, :utc_datetime
    field :skipped_reason, :string
    field :auto_completed_at, :utc_datetime

    belongs_to :onboarding, Hris.Onboarding.EmployeeOnboarding
    belongs_to :template_task, TemplateTask
    belongs_to :assignee_user, Hris.Accounts.User
    belongs_to :completed_by, Hris.Accounts.User
    belongs_to :skipped_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("belum"), do: "Belum selesai"
  def status_label("selesai"), do: "Selesai"
  def status_label("dilewati"), do: "Dilewati"
  def status_label(other), do: other

  def auto?(%__MODULE__{kind: kind}), do: kind != "manual"

  @doc "Label penanggung jawab tampil (label bebas apa adanya)."
  def assignee_label_text(%__MODULE__{assignee_kind: "label", assignee_label: label}),
    do: label

  def assignee_label_text(%__MODULE__{assignee_kind: kind}),
    do: TemplateTask.assignee_kind_label(kind)

  def changeset(task, attrs) do
    task
    |> cast(attrs, [
      :onboarding_id,
      :template_task_id,
      :title,
      :description,
      :assignee_kind,
      :assignee_label,
      :assignee_user_id,
      :kind,
      :due_on,
      :sort_order,
      :status,
      :completed_at,
      :completed_by_id,
      :completion_note,
      :skipped_at,
      :skipped_by_id,
      :skipped_reason,
      :auto_completed_at
    ])
    |> validate_required([:onboarding_id, :title, :assignee_kind, :kind, :due_on, :status])
    |> validate_length(:title, max: 150)
    |> validate_inclusion(:assignee_kind, TemplateTask.assignee_kinds())
    |> validate_inclusion(:kind, TemplateTask.kinds())
    |> validate_inclusion(:status, @statuses)
    |> assoc_constraint(:onboarding)
    |> assoc_constraint(:template_task)
    |> assoc_constraint(:assignee_user)
    |> check_constraint(:assignee_kind, name: :onboarding_tasks_assignee_valid)
    |> check_constraint(:kind, name: :onboarding_tasks_kind_valid)
    |> check_constraint(:status, name: :onboarding_tasks_status_valid)
    |> check_constraint(:skipped_reason, name: :onboarding_tasks_skipped_needs_reason)
  end
end
