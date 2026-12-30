defmodule Hris.Loans.AccessLog do
  @moduledoc """
  Audit akses berkas kasbon (FR-25, pola dokumen FR-11):
  ringkasan kesepakatan, tanda tangan, bukti cair, bukti
  bayar. Ditulis controller sebelum byte dikirim; gagal audit
  = berkas tidak terkirim. Snapshot nama/kode pemilik.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(kesepakatan tanda_tangan bukti_cair bukti_bayar)

  schema "loan_access_logs" do
    field :employee_name, :string
    field :employee_code, :string
    field :kind, :string
    field :action, :string

    belongs_to :loan, Hris.Loans.Loan
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def kinds, do: @kinds

  def changeset(log, attrs) do
    log
    |> cast(attrs, [
      :loan_id,
      :employee_id,
      :employee_name,
      :employee_code,
      :kind,
      :action,
      :actor_id
    ])
    |> validate_required([:loan_id, :kind, :action])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:action, ~w(lihat unduh))
    |> assoc_constraint(:loan)
  end
end
