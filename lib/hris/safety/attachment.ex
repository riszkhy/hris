defmodule Hris.Safety.Attachment do
  @moduledoc """
  Lampiran foto/dokumen K3 (FR-19 §4-§6): IS3 private jalur
  dokumen FR-11, kunci acak, hanya `k3.manage` + investigator,
  akses teraudit (`k3_attachment_access_logs`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @contexts ~w(laporan investigasi capa)

  schema "k3_attachments" do
    field :context, :string, default: "laporan"
    field :storage_key, :string
    field :content_type, :string
    field :byte_size, :integer
    field :original_filename, :string

    belongs_to :report, Hris.Safety.Report
    belongs_to :corrective_action, Hris.Safety.CorrectiveAction
    belongs_to :uploaded_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def contexts, do: @contexts

  def context_label("laporan"), do: "Foto laporan"
  def context_label("investigasi"), do: "Lampiran investigasi"
  def context_label("capa"), do: "Bukti CAPA"
  def context_label(other), do: other || "-"

  def changeset(attachment, attrs) do
    attachment
    |> cast(attrs, [
      :report_id,
      :corrective_action_id,
      :context,
      :storage_key,
      :content_type,
      :byte_size,
      :original_filename,
      :uploaded_by_id
    ])
    |> validate_required([:report_id, :context, :storage_key, :content_type, :byte_size])
    |> validate_inclusion(:context, @contexts)
    |> unique_constraint(:storage_key)
    |> check_constraint(:context, name: :k3_attachments_context_valid)
  end
end
