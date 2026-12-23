defmodule Hris.Offboarding.History do
  @moduledoc """
  Riwayat perubahan offboarding (FR-16 Sprint 18 §5): aktor,
  waktu, dari->ke, alasan. Detail tidak pernah memuat jenis
  keluar/rincian alasan supaya riwayat aman tampil ke atasan;
  alasan hanya tampil ke `offboarding.manage` di UI.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "offboarding_history" do
    field :action, :string
    field :from_status, :string
    field :to_status, :string
    field :detail, :string
    field :reason, :string

    belongs_to :offboarding, Hris.Offboarding.EmployeeOffboarding
    belongs_to :task, Hris.Offboarding.Task
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def action_label("dimulai"), do: "Offboarding dimulai"
  def action_label("tugas_selesai"), do: "Tugas selesai"
  def action_label("tugas_dilewati"), do: "Tugas dilewati"
  def action_label("tugas_dibuka_kembali"), do: "Tugas dibuka kembali"
  def action_label("tugas_otomatis_terpenuhi"), do: "Tugas otomatis terpenuhi"
  def action_label("penunjuk_diubah"), do: "Penunjuk akun diubah"
  def action_label("jenis_diubah"), do: "Jenis keluar diubah HR"
  def action_label("rincian_diubah"), do: "Rincian proses keluar diubah HR"
  def action_label("akun_dinonaktifkan"), do: "Akun HRIS dinonaktifkan"
  def action_label("karyawan_dinonaktifkan"), do: "Data karyawan dinonaktifkan"
  def action_label("shift_ditutup"), do: "Penugasan shift ditutup"
  def action_label("cuti_dicatat"), do: "Snapshot sisa cuti dicatat"
  def action_label("selesai"), do: "Offboarding selesai"
  def action_label("selesai_manual"), do: "Offboarding ditandai selesai manual"
  def action_label("dibatalkan"), do: "Offboarding dibatalkan"
  def action_label("dibuka_kembali"), do: "Offboarding dibuka kembali"
  def action_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :offboarding_id,
      :task_id,
      :actor_id,
      :action,
      :from_status,
      :to_status,
      :detail,
      :reason
    ])
    |> validate_required([:offboarding_id, :action])
    |> assoc_constraint(:offboarding)
    |> assoc_constraint(:task)
    |> assoc_constraint(:actor)
  end
end
