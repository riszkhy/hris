defmodule Hris.Appraisal.Participant do
  @moduledoc """
  Peserta siklus appraisal (FR-13 Sprint 15): snapshot status/
  departemen/jabatan/penilai saat siklus dibuka (atau ditambahkan
  manual), tahap `goals -> penilaian_diri -> penilaian_atasan ->
  tinjauan_hr -> kalibrasi -> diterbitkan` plus terminal
  `tidak_dinilai` beralasan. Nilai aspek/goals/terhitung/resmi
  desimal 2; nilai diri tidak masuk nilai akhir. Komentar
  keseluruhan diri/atasan disimpan di baris ini (satu tempat),
  nilai per aspek/goal di `appraisal_scores`.
  """
  use Ecto.Schema

  @stages ~w(goals penilaian_diri penilaian_atasan tinjauan_hr kalibrasi diterbitkan tidak_dinilai)
  @goals_statuses ~w(belum draf diajukan disetujui dikembalikan tanpa_goals)

  schema "appraisal_participants" do
    field :employee_status_snapshot, :string
    field :department_id_snapshot, :integer
    field :department_name_snapshot, :string
    field :position_name_snapshot, :string
    field :without_supervisor, :boolean, default: false
    field :added_manually, :boolean, default: false
    field :self_skipped_without_account, :boolean, default: false
    field :late_filling_open, :boolean, default: false
    field :stage, :string, default: "goals"
    field :goals_status, :string, default: "belum"
    field :goals_awaiting, :string
    field :goals_return_reason, :string
    field :goals_decided_at, :utc_datetime
    field :goals_reopen_snapshot, :map
    field :self_comment, :string
    field :self_submitted_at, :utc_datetime
    field :supervisor_comment, :string
    field :supervisor_submitted_at, :utc_datetime
    field :supervisor_filled_by_hr, :boolean, default: false
    field :aspect_score, :decimal
    field :goals_score, :decimal
    field :computed_score, :decimal
    field :official_score, :decimal
    field :category, :string
    field :calibrated, :boolean, default: false
    field :without_goals, :boolean, default: false
    field :recommendation_category, :string
    field :recommendation_text, :string
    field :not_rated_reason, :string
    field :published_at, :utc_datetime
    field :response_text, :string
    field :response_updated_at, :utc_datetime
    field :last_stage_at, :utc_datetime

    belongs_to :cycle, Hris.Appraisal.Cycle
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :rater_employee, Hris.Employees.Employee
    belongs_to :goals_author_user, Hris.Accounts.User
    belongs_to :goals_decided_by, Hris.Accounts.User
    belongs_to :supervisor_submitted_by, Hris.Accounts.User
    belongs_to :published_by, Hris.Accounts.User
    belongs_to :last_stage_by, Hris.Accounts.User
    has_many :goals, Hris.Appraisal.Goal, preload_order: [asc: :position, asc: :id]
    has_many :scores, Hris.Appraisal.Score
    has_many :stage_history, Hris.Appraisal.StageHistory
    has_many :calibrations, Hris.Appraisal.Calibration

    timestamps(type: :utc_datetime)
  end

  def stages, do: @stages
  def goals_statuses, do: @goals_statuses

  def stage_label("goals"), do: "Penyusunan goals"
  def stage_label("penilaian_diri"), do: "Penilaian diri"
  def stage_label("penilaian_atasan"), do: "Penilaian atasan"
  def stage_label("tinjauan_hr"), do: "Tinjauan HR"
  def stage_label("kalibrasi"), do: "Kalibrasi"
  def stage_label("diterbitkan"), do: "Hasil diterbitkan"
  def stage_label("tidak_dinilai"), do: "Tidak dinilai"
  def stage_label(other), do: other

  def goals_status_label("belum"), do: "Belum disusun"
  def goals_status_label("draf"), do: "Draf"
  def goals_status_label("diajukan"), do: "Diajukan"
  def goals_status_label("disetujui"), do: "Disetujui"
  def goals_status_label("dikembalikan"), do: "Dikembalikan"
  def goals_status_label("tanpa_goals"), do: "Tanpa goals"
  def goals_status_label(other), do: other
end
