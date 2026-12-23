defmodule Hris.Safety.AttachmentAccessLog do
  @moduledoc "Audit akses lampiran K3, pola dokumen FR-11: ditulis sebelum berkas dikirim."
  use Ecto.Schema
  import Ecto.Changeset

  schema "k3_attachment_access_logs" do
    field :action, :string

    belongs_to :attachment, Hris.Safety.Attachment
    belongs_to :report, Hris.Safety.Report
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(log, attrs) do
    log
    |> cast(attrs, [:attachment_id, :report_id, :actor_id, :action])
    |> validate_required([:attachment_id, :report_id, :action])
    |> validate_inclusion(:action, ~w(lihat unduh upload))
  end
end
