defmodule Hris.Thr.RunApproval do
  @moduledoc """
  Riwayat maker-checker run THR (FR-22 §4.1, pola
  `payroll_run_approvals` Sprint 22): diajukan/disetujui/ditolak/
  ditarik/diterbitkan + status bayar manual dibayar/batal_bayar,
  pelaku, alasan, snapshot total saat peristiwa itu.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @events ~w(diajukan disetujui ditolak ditarik diterbitkan dibayar batal_bayar)

  schema "thr_run_approvals" do
    field :event, :string
    field :reason, :string
    field :totals, :map

    belongs_to :thr_run, Hris.Thr.Run
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def events, do: @events

  def event_label("diajukan"), do: "Diajukan untuk persetujuan"
  def event_label("disetujui"), do: "Disetujui pemeriksa"
  def event_label("ditolak"), do: "Ditolak pemeriksa"
  def event_label("ditarik"), do: "Ditarik pengaju"
  def event_label("diterbitkan"), do: "Diterbitkan"
  def event_label("dibayar"), do: "Ditandai terbayar"
  def event_label("batal_bayar"), do: "Tanda terbayar dibatalkan"
  def event_label(other), do: other

  def changeset(approval, attrs) do
    approval
    |> cast(attrs, [:thr_run_id, :event, :actor_id, :reason, :totals])
    |> validate_required([:thr_run_id, :event])
    |> validate_inclusion(:event, @events)
    |> validate_length(:reason, max: 500)
    |> assoc_constraint(:thr_run)
    |> check_constraint(:event, name: :thr_run_approvals_event_valid)
  end
end
