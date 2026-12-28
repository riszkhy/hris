defmodule Hris.Bpjs.RecapHistory do
  @moduledoc """
  Audit rekap BPJS (FR-23 Sprint 23 §5.3): tandai terbayar, batal
  terbayar beralasan, unggah bukti, dan akses bukti (lihat/unduh)
  tercatat sebelum berkas dikirim. `detail` menyimpan konteks saat
  kejadian (tanggal bayar, catatan, nama berkas, snapshot total)
  supaya riwayat tetap terbaca sesudah status dibatalkan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @actions ~w(terbayar batal_terbayar bukti_diunggah bukti_dilihat bukti_diunduh)

  schema "bpjs_recap_history" do
    field :action, :string
    field :reason, :string
    field :detail, :map, default: %{}

    belongs_to :bpjs_recap, Hris.Bpjs.Recap
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def actions, do: @actions

  def action_label("terbayar"), do: "Ditandai terbayar"
  def action_label("batal_terbayar"), do: "Tanda terbayar dibatalkan"
  def action_label("bukti_diunggah"), do: "Bukti bayar diunggah"
  def action_label("bukti_dilihat"), do: "Bukti bayar dilihat"
  def action_label("bukti_diunduh"), do: "Bukti bayar diunduh"
  def action_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:bpjs_recap_id, :action, :reason, :detail, :actor_id])
    |> validate_required([:bpjs_recap_id, :action])
    |> validate_inclusion(:action, @actions)
    |> validate_cancel_reason()
    |> assoc_constraint(:bpjs_recap)
    |> check_constraint(:action, name: :bpjs_recap_history_action_must_be_valid)
    |> check_constraint(:reason, name: :bpjs_recap_history_cancel_reason_required)
  end

  defp validate_cancel_reason(changeset) do
    if get_field(changeset, :action) == "batal_terbayar" do
      reason = get_field(changeset, :reason)

      if is_binary(reason) and String.trim(reason) != "" do
        changeset
      else
        add_error(changeset, :reason, "alasan pembatalan wajib diisi")
      end
    else
      changeset
    end
  end
end
