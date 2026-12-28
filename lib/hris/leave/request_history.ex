defmodule Hris.Leave.RequestHistory do
  @moduledoc """
  Riwayat pengajuan cuti (FR-21): dibuat/dicatat HR atas nama,
  keputusan, ubah tanggal mulai, bukti menyusul dilengkapi,
  pembatalan. Detail tanpa isi bukti/alasan medis.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "leave_request_history" do
    field :action, :string
    field :detail, :string

    belongs_to :leave_request, Hris.Leave.Request
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:leave_request_id, :action, :detail, :actor_id])
    |> validate_required([:leave_request_id, :action])
    |> validate_length(:detail, max: 1000)
    |> assoc_constraint(:leave_request)
  end
end
