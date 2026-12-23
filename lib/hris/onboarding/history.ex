defmodule Hris.Onboarding.History do
  @moduledoc """
  Riwayat perubahan onboarding (FR-15 Sprint 17 §4.4): aktor,
  waktu, dari->ke, alasan. Pola riwayat peserta pelatihan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "onboarding_history" do
    field :action, :string
    field :from_status, :string
    field :to_status, :string
    field :detail, :string
    field :reason, :string

    belongs_to :onboarding, Hris.Onboarding.EmployeeOnboarding
    belongs_to :task, Hris.Onboarding.Task
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def action_label("dimulai"), do: "Onboarding dimulai"
  def action_label("tugas_selesai"), do: "Tugas selesai"
  def action_label("tugas_dilewati"), do: "Tugas dilewati"
  def action_label("tugas_dibuka_kembali"), do: "Tugas dibuka kembali"
  def action_label("tugas_otomatis_terpenuhi"), do: "Tugas otomatis terpenuhi"
  def action_label("penunjuk_diubah"), do: "Penunjuk akun diubah"
  def action_label("selesai"), do: "Onboarding selesai"
  def action_label("selesai_manual"), do: "Onboarding ditandai selesai manual"
  def action_label("dibatalkan"), do: "Onboarding dibatalkan"
  def action_label("dibuka_kembali"), do: "Onboarding dibuka kembali"
  def action_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :onboarding_id,
      :task_id,
      :actor_id,
      :action,
      :from_status,
      :to_status,
      :detail,
      :reason
    ])
    |> validate_required([:onboarding_id, :action])
    |> assoc_constraint(:onboarding)
    |> assoc_constraint(:task)
    |> assoc_constraint(:actor)
  end
end
