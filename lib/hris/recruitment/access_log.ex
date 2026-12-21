defmodule Hris.Recruitment.AccessLog do
  @moduledoc "Audit akses CV pelamar + hapus pelamar, ditulis sebelum berkas dikirim."
  use Ecto.Schema
  import Ecto.Changeset

  @actions ~w(lihat_cv unduh_cv hapus_pelamar)

  schema "recruitment_access_logs" do
    field :applicant_name, :string
    field :job_title, :string
    field :action, :string
    field :reason, :string

    belongs_to :actor, Hris.Accounts.User
    belongs_to :application, Hris.Recruitment.Application
    belongs_to :applicant, Hris.Recruitment.Applicant

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def actions, do: @actions

  def action_label("lihat_cv"), do: "Lihat CV"
  def action_label("unduh_cv"), do: "Unduh CV"
  def action_label("hapus_pelamar"), do: "Hapus pelamar"
  def action_label(other), do: other

  def changeset(log, attrs) do
    log
    |> cast(attrs, [
      :actor_id,
      :application_id,
      :applicant_id,
      :applicant_name,
      :job_title,
      :action,
      :reason
    ])
    |> validate_required([:action])
    |> validate_inclusion(:action, @actions)
    |> assoc_constraint(:actor)
    |> assoc_constraint(:application)
    |> assoc_constraint(:applicant)
    |> check_constraint(:action, name: :recruitment_access_logs_action_must_be_valid)
  end
end
