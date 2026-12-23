defmodule Hris.Safety.CorrectiveAction do
  @moduledoc """
  Tindakan korektif/preventif CAPA (FR-19 §7): penanggung jawab
  (akun/karyawan/label bebas pola onboarding), tenggat, bukti
  selesai, verifikasi oleh pihak bukan pelaksana.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(korektif preventif)
  @statuses ~w(terbuka selesai_menunggu_verifikasi terverifikasi dibatalkan)

  schema "k3_corrective_actions" do
    field :description, :string
    field :kind, :string, default: "korektif"
    field :assignee_label, :string
    field :due_on, :date
    field :status, :string, default: "terbuka"
    field :evidence_note, :string
    field :completed_at, :utc_datetime
    field :verified_at, :utc_datetime
    field :verification_rejection_reason, :string
    field :cancelled_at, :utc_datetime
    field :cancellation_reason, :string

    belongs_to :report, Hris.Safety.Report
    belongs_to :assignee_user, Hris.Accounts.User
    belongs_to :assignee_employee, Hris.Employees.Employee
    belongs_to :completed_by, Hris.Accounts.User
    belongs_to :verified_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User
    has_many :attachments, Hris.Safety.Attachment

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds
  def statuses, do: @statuses

  def kind_label("korektif"), do: "Korektif"
  def kind_label("preventif"), do: "Preventif"
  def kind_label(other), do: other || "-"

  def status_label("terbuka"), do: "Terbuka"
  def status_label("selesai_menunggu_verifikasi"), do: "Selesai — menunggu verifikasi"
  def status_label("terverifikasi"), do: "Terverifikasi"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label(other), do: other || "-"

  def assignee_name(%__MODULE__{} = capa) do
    cond do
      match?(%Hris.Employees.Employee{}, capa.assignee_employee) ->
        capa.assignee_employee.name

      match?(%Hris.Accounts.User{}, capa.assignee_user) ->
        capa.assignee_user.email

      present?(capa.assignee_label) ->
        capa.assignee_label

      true ->
        "-"
    end
  end

  def overdue?(%__MODULE__{status: "terbuka", due_on: due_on}, today),
    do: Date.compare(due_on, today) == :lt

  def overdue?(_capa, _today), do: false

  def changeset(capa, attrs) do
    capa
    |> cast(attrs, [
      :description,
      :kind,
      :assignee_user_id,
      :assignee_employee_id,
      :assignee_label,
      :due_on
    ])
    |> validate_required([:description, :kind, :due_on], message: "wajib diisi")
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:description, max: 2_000)
    |> validate_length(:assignee_label, max: 255)
    |> validate_assignee()
    |> assoc_constraint(:assignee_user)
    |> assoc_constraint(:assignee_employee)
    |> check_constraint(:kind, name: :k3_capa_kind_valid)
    |> check_constraint(:assignee_user_id, name: :k3_capa_assignee_present)
  end

  defp validate_assignee(changeset) do
    if get_field(changeset, :assignee_user_id) ||
         get_field(changeset, :assignee_employee_id) ||
         present?(get_field(changeset, :assignee_label)) do
      changeset
    else
      add_error(changeset, :assignee_employee_id, "pilih penanggung jawab atau isi label")
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
