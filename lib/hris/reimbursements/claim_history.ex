defmodule Hris.Reimbursements.ClaimHistory do
  @moduledoc """
  Riwayat klaim reimbursement (FR-24): siapa/kapan/alasan tiap
  perubahan status + peristiwa run payroll (masuk run, dilepas
  dari run, cair). Append-only.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @events ~w(diajukan disetujui_atasan ditolak_atasan disetujui_hr
             ditolak_hr dibatalkan masuk_run dilepas_dari_run
             cair_payroll cair_transfer)

  schema "reimbursement_claim_history" do
    field :event, :string
    field :from_status, :string
    field :to_status, :string
    field :reason, :string

    belongs_to :claim, Hris.Reimbursements.Claim
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def events, do: @events

  def event_label("diajukan"), do: "Diajukan"
  def event_label("disetujui_atasan"), do: "Disetujui atasan"
  def event_label("ditolak_atasan"), do: "Ditolak atasan"
  def event_label("disetujui_hr"), do: "Disetujui HR"
  def event_label("ditolak_hr"), do: "Ditolak HR"
  def event_label("dibatalkan"), do: "Dibatalkan pengaju"
  def event_label("masuk_run"), do: "Masuk run payroll"
  def event_label("dilepas_dari_run"), do: "Dilepas dari run payroll"
  def event_label("cair_payroll"), do: "Cair via payroll"
  def event_label("cair_transfer"), do: "Cair transfer manual"
  def event_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:claim_id, :event, :from_status, :to_status, :reason, :actor_id])
    |> validate_required([:claim_id, :event])
    |> validate_inclusion(:event, @events)
    |> assoc_constraint(:claim)
  end
end
