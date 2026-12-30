defmodule Hris.Reimbursements.AccessLog do
  @moduledoc """
  Audit akses bukti klaim reimbursement (FR-24, pola dokumen
  FR-11): ditulis controller sebelum byte dikirim; gagal audit
  = berkas tidak terkirim. Snapshot nama/kode pemilik.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "reimbursement_access_logs" do
    field :employee_name, :string
    field :employee_code, :string
    field :kind, :string
    field :action, :string

    belongs_to :claim, Hris.Reimbursements.Claim
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(log, attrs) do
    log
    |> cast(attrs, [
      :claim_id,
      :employee_id,
      :employee_name,
      :employee_code,
      :kind,
      :action,
      :actor_id
    ])
    |> validate_required([:claim_id, :kind, :action])
    |> validate_inclusion(:kind, ~w(bukti bukti_transfer))
    |> validate_inclusion(:action, ~w(lihat unduh))
    |> assoc_constraint(:claim)
  end
end
