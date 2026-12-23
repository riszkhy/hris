defmodule Hris.Safety.Report do
  @moduledoc """
  Laporan K3 (FR-19 Sprint 21): insiden cedera/kerusakan,
  near-miss, kondisi tidak aman, tindakan tidak aman. Alur
  baru -> triase -> investigasi -> tindakan_korektif -> verifikasi
  -> ditutup, atau ditolak (bukan K3/duplikat) beralasan.
  Pelapor tercatat sistem, anonim terhadap atasan (OI-59).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(insiden_cedera insiden_kerusakan near_miss kondisi_tidak_aman tindakan_tidak_aman)
  @statuses ~w(baru triase investigasi tindakan_korektif verifikasi ditutup ditolak)
  @severities ~w(ringan sedang berat fatal potensial_ringan potensial_berat)
  @external_statuses ~w(tidak_perlu perlu_belum sudah)

  schema "k3_reports" do
    field :kind, :string
    field :status, :string, default: "baru"
    field :severity, :string
    field :occurred_at, :utc_datetime
    field :area, :string
    field :description, :string
    field :has_victim, :boolean, default: false
    field :field_reporter_name, :string
    field :shift_name, :string
    field :classification_changed_from, :string
    field :classification_change_reason, :string
    field :triaged_at, :utc_datetime
    field :investigation_due_on, :date
    field :fast_track_reason, :string
    field :external_report_status, :string, default: "tidak_perlu"
    field :external_flagged_at, :utc_datetime
    field :external_reported_on, :date
    field :external_note, :string
    field :rejection_reason, :string
    field :no_action_statement, :string
    field :closed_at, :utc_datetime
    field :reopened_at, :utc_datetime
    field :reopen_reason, :string

    belongs_to :department, Hris.Employees.Department
    belongs_to :reporter_user, Hris.Accounts.User
    belongs_to :reporter_employee, Hris.Employees.Employee
    belongs_to :classification_changed_by, Hris.Accounts.User
    belongs_to :triaged_by, Hris.Accounts.User
    belongs_to :investigator_user, Hris.Accounts.User
    belongs_to :duplicate_of, __MODULE__
    belongs_to :closed_by, Hris.Accounts.User
    belongs_to :reopened_by, Hris.Accounts.User

    has_many :victims, Hris.Safety.Victim
    has_many :people, Hris.Safety.Person
    has_one :investigation, Hris.Safety.Investigation
    has_many :corrective_actions, Hris.Safety.CorrectiveAction
    has_many :attachments, Hris.Safety.Attachment
    has_many :history, Hris.Safety.History
    has_many :training_recommendations, Hris.Safety.TrainingRecommendation

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds
  def statuses, do: @statuses
  def severities, do: @severities
  def external_statuses, do: @external_statuses

  def kind_label("insiden_cedera"), do: "Insiden cedera"
  def kind_label("insiden_kerusakan"), do: "Insiden kerusakan"
  def kind_label("near_miss"), do: "Nyaris celaka (near-miss)"
  def kind_label("kondisi_tidak_aman"), do: "Kondisi tidak aman"
  def kind_label("tindakan_tidak_aman"), do: "Tindakan tidak aman"
  def kind_label(other), do: other || "-"

  def status_label("baru"), do: "Baru — belum ditriase"
  def status_label("triase"), do: "Triase"
  def status_label("investigasi"), do: "Investigasi"
  def status_label("tindakan_korektif"), do: "Tindakan korektif"
  def status_label("verifikasi"), do: "Verifikasi"
  def status_label("ditutup"), do: "Ditutup"
  def status_label("ditolak"), do: "Ditolak"
  def status_label(other), do: other || "-"

  def severity_label("ringan"), do: "Ringan"
  def severity_label("sedang"), do: "Sedang"
  def severity_label("berat"), do: "Berat"
  def severity_label("fatal"), do: "Fatal"
  def severity_label("potensial_ringan"), do: "Potensial ringan"
  def severity_label("potensial_berat"), do: "Potensial berat"
  def severity_label(nil), do: "Belum ditetapkan"
  def severity_label(other), do: other

  def external_label("tidak_perlu"), do: "Tidak perlu lapor eksternal"
  def external_label("perlu_belum"), do: "Perlu ditindaklanjuti pelaporan eksternal"
  def external_label("sudah"), do: "Sudah dilaporkan eksternal"
  def external_label(other), do: other || "-"

  @doc "Keparahan sah per jenis: cedera ringan..fatal, lainnya potensial."
  def severities_for_kind("insiden_cedera"), do: ~w(ringan sedang berat fatal)
  def severities_for_kind("insiden_kerusakan"), do: ~w(ringan sedang berat fatal)
  def severities_for_kind(_kind), do: ~w(potensial_ringan potensial_berat)

  @doc "Keparahan pemicu eskalasi (OI-61: ke semua k3.view + k3.manage)."
  def escalation_severity?(severity), do: severity in ~w(berat fatal potensial_berat)

  @doc "Wajib investigasi: cedera sedang ke atas + potensial berat."
  def investigation_required?(%__MODULE__{kind: "insiden_cedera", severity: severity}),
    do: severity in ~w(sedang berat fatal)

  def investigation_required?(%__MODULE__{severity: "potensial_berat"}), do: true
  def investigation_required?(_report), do: false

  def open?(%__MODULE__{status: status}), do: status not in ~w(ditutup ditolak)

  def changeset(report, attrs) do
    report
    |> cast(attrs, [
      :kind,
      :occurred_at,
      :area,
      :department_id,
      :description,
      :has_victim,
      :field_reporter_name
    ])
    |> validate_required([:kind, :occurred_at, :area, :description],
      message: "wajib diisi"
    )
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:area, max: 255)
    |> validate_length(:description, max: 5_000)
    |> validate_length(:field_reporter_name, max: 255)
    |> assoc_constraint(:department)
    |> check_constraint(:kind, name: :k3_reports_kind_valid)
  end
end
