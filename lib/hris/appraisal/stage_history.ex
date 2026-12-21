defmodule Hris.Appraisal.StageHistory do
  @moduledoc """
  Riwayat tahap peserta appraisal (FR-13 Sprint 15): perpindahan
  tahap, penggantian penilai, pengembalian HR, pembukaan kembali
  hasil/goals, penandaan tidak dinilai — aktor + alasan + waktu.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "appraisal_stage_history" do
    field :action, :string
    field :from_stage, :string
    field :to_stage, :string
    field :reason_category, :string
    field :reason, :string

    belongs_to :participant, Hris.Appraisal.Participant
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:action, :from_stage, :to_stage, :reason_category, :reason])
    |> validate_required([:action])
  end

  def action_label("snapshot"), do: "Peserta masuk snapshot siklus"
  def action_label("ditambah_manual"), do: "Ditambahkan manual oleh HR"
  def action_label("goals_diajukan"), do: "Goals diajukan"
  def action_label("goals_disetujui"), do: "Goals disetujui"
  def action_label("goals_dikembalikan"), do: "Goals dikembalikan"
  def action_label("goals_ditetapkan"), do: "Goals ditetapkan sepihak"
  def action_label("goals_dibuka_kembali"), do: "Goals dibuka kembali oleh HR"
  def action_label("goals_dilewati"), do: "Tanpa goals (keputusan HR)"
  def action_label("diri_dilewati"), do: "Penilaian diri dilewati (tanpa akun)"
  def action_label("diri_diaktifkan"), do: "Penilaian diri diaktifkan kembali"
  def action_label("diri_dikirim"), do: "Penilaian diri terkirim"
  def action_label("atasan_dikirim"), do: "Penilaian atasan terkirim"
  def action_label("dikembalikan_hr"), do: "Dikembalikan HR ke penilai"
  def action_label("tinjauan_selesai"), do: "Tinjauan HR selesai"
  def action_label("kalibrasi"), do: "Nilai akhir dikalibrasi HR"
  def action_label("diterbitkan"), do: "Hasil diterbitkan"
  def action_label("dibuka_kembali"), do: "Hasil dibuka kembali oleh HR"
  def action_label("tidak_dinilai"), do: "Ditandai tidak dinilai"
  def action_label("penilai_diganti"), do: "Penilai diganti HR"
  def action_label("pengisian_susulan"), do: "Pengisian susulan dibuka HR"
  def action_label(other), do: other
end
