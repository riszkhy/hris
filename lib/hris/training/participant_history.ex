defmodule Hris.Training.ParticipantHistory do
  @moduledoc """
  Riwayat perubahan peserta pelatihan (FR-14 Sprint 16, §12):
  pendaftaran, daftar tunggu, promosi, pembatalan, kehadiran,
  nilai, penyelesaian, sertifikat — aktor, waktu, dari/ke status,
  rincian, dan alasan (wajib untuk koreksi sesudah sesi selesai).
  Pola riwayat tahap rekrutmen Sprint 14.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "training_participant_history" do
    field :action, :string
    field :from_status, :string
    field :to_status, :string
    field :detail, :string
    field :reason, :string

    belongs_to :participant, Hris.Training.Participant
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def action_label("terdaftar"), do: "Terdaftar"
  def action_label("daftar_tunggu"), do: "Masuk daftar tunggu"
  def action_label("naik_daftar_tunggu"), do: "Naik dari daftar tunggu"
  def action_label("batal"), do: "Pendaftaran dibatalkan"
  def action_label("dibatalkan_sesi"), do: "Sesi dibatalkan"
  def action_label("kehadiran"), do: "Kehadiran dicatat"
  def action_label("nilai"), do: "Nilai dicatat"
  def action_label("penyelesaian"), do: "Penyelesaian dicatat"
  def action_label("sertifikat"), do: "Sertifikat diarsipkan"
  def action_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :participant_id,
      :action,
      :from_status,
      :to_status,
      :detail,
      :reason,
      :actor_id
    ])
    |> validate_required([:participant_id, :action])
    |> validate_length(:detail, max: 1_000)
    |> validate_length(:reason, max: 1_000)
    |> assoc_constraint(:participant)
  end
end
