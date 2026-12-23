defmodule Hris.ShiftSwaps.History do
  @moduledoc """
  Riwayat transisi tukar shift (FR-18 Sprint 20 §8/§13): pelaku
  (karyawan/HR/sistem), status asal -> tujuan, alasan bila ada.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "shift_swap_history" do
    field :actor_kind, :string, default: "karyawan"
    field :action, :string
    field :from_status, :string
    field :to_status, :string
    field :reason, :string
    field :detail, :string

    belongs_to :request, Hris.ShiftSwaps.Request
    belongs_to :actor_user, Hris.Accounts.User
    belongs_to :actor_employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def action_label("diajukan"), do: "Diajukan"
  def action_label("tawaran_dipasang"), do: "Tawaran dipasang"
  def action_label("tawaran_diklaim"), do: "Tawaran diklaim"
  def action_label("rekan_setuju"), do: "Rekan setuju"
  def action_label("rekan_menolak"), do: "Rekan menolak"
  def action_label("atasan_setuju"), do: "Atasan/HR setuju"
  def action_label("atasan_menolak"), do: "Atasan/HR menolak"
  def action_label("disetujui"), do: "Tukar disetujui, jadwal diperbarui"
  def action_label("dibatalkan_pengaju"), do: "Dibatalkan pengaju"
  def action_label("dibatalkan_hr"), do: "Dibatalkan HR"
  def action_label("kedaluwarsa"), do: "Kedaluwarsa"
  def action_label("selesai"), do: "Selesai"
  def action_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :request_id,
      :actor_user_id,
      :actor_employee_id,
      :actor_kind,
      :action,
      :from_status,
      :to_status,
      :reason,
      :detail
    ])
    |> validate_required([:request_id, :actor_kind, :action])
    |> validate_inclusion(:actor_kind, ~w(karyawan hr sistem))
    |> assoc_constraint(:request)
    |> check_constraint(:actor_kind, name: :shift_swap_history_actor_kind_valid)
  end
end
