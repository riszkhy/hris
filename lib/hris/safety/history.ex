defmodule Hris.Safety.History do
  @moduledoc "Riwayat status/klasifikasi/CAPA laporan K3 (FR-19 §7): siapa, kapan, alasan."
  use Ecto.Schema
  import Ecto.Changeset

  schema "k3_history" do
    field :action, :string
    field :from_status, :string
    field :to_status, :string
    field :reason, :string
    field :detail, :string

    belongs_to :report, Hris.Safety.Report
    belongs_to :actor_user, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :report_id,
      :actor_user_id,
      :action,
      :from_status,
      :to_status,
      :reason,
      :detail
    ])
    |> validate_required([:report_id, :action])
    |> validate_length(:action, max: 100)
  end
end
