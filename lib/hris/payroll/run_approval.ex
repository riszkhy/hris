defmodule Hris.Payroll.RunApproval do
  @moduledoc """
  Riwayat maker-checker run payroll (Sprint 22 FR-20 §3.2):
  diajukan/disetujui/ditolak/ditarik/diterbitkan, pelaku, alasan,
  snapshot total saat peristiwa itu.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @events ~w(diajukan disetujui ditolak ditarik diterbitkan)

  schema "payroll_run_approvals" do
    field :event, :string
    field :reason, :string
    field :totals, :map

    belongs_to :payroll_run, Hris.Payroll.Run
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def events, do: @events

  def event_label("diajukan"), do: "Diajukan untuk persetujuan"
  def event_label("disetujui"), do: "Disetujui pemeriksa"
  def event_label("ditolak"), do: "Ditolak pemeriksa"
  def event_label("ditarik"), do: "Ditarik pengaju"
  def event_label("diterbitkan"), do: "Diterbitkan"
  def event_label(other), do: other

  def changeset(approval, attrs) do
    approval
    |> cast(attrs, [:payroll_run_id, :event, :actor_id, :reason, :totals])
    |> validate_required([:payroll_run_id, :event])
    |> validate_inclusion(:event, @events)
    |> validate_length(:reason, max: 500)
    |> assoc_constraint(:payroll_run)
    |> check_constraint(:event, name: :payroll_run_approvals_event_valid)
  end
end
