defmodule Hris.Loans.History do
  @moduledoc """
  Riwayat kasbon (FR-25): siapa/kapan/alasan tiap perubahan
  status + peristiwa run payroll (cicilan masuk run, dilepas,
  terpotong, batas 50% terpicu) + kesepakatan/pencairan/
  pelunasan/penghapusan/penyelesaian keluar. Append-only.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @events ~w(diajukan diperiksa disetujui ditolak
             kesepakatan_disetujui tanda_tangan_diunggah
             siap_cair dicairkan dibatalkan
             cicilan_masuk_run cicilan_dilepas_dari_run
             cicilan_terpotong batas50_terpicu menunggak_jadwal
             pembayaran_luar potong_lebih_besar
             penghapusan_diajukan dihapuskan lunas
             penyelesaian_keluar)

  schema "loan_history" do
    field :event, :string
    field :from_status, :string
    field :to_status, :string
    field :reason, :string

    belongs_to :loan, Hris.Loans.Loan
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def events, do: @events

  def event_label("diajukan"), do: "Diajukan"
  def event_label("diperiksa"), do: "Diperiksa HR"
  def event_label("disetujui"), do: "Disetujui penyetuju kedua"
  def event_label("ditolak"), do: "Ditolak"
  def event_label("kesepakatan_disetujui"), do: "Kesepakatan disetujui karyawan"
  def event_label("tanda_tangan_diunggah"), do: "Tanda tangan diunggah"
  def event_label("siap_cair"), do: "Siap cair"
  def event_label("dicairkan"), do: "Dicairkan"
  def event_label("dibatalkan"), do: "Dibatalkan sebelum cair"
  def event_label("cicilan_masuk_run"), do: "Cicilan masuk run payroll"
  def event_label("cicilan_dilepas_dari_run"), do: "Cicilan dilepas dari run"
  def event_label("cicilan_terpotong"), do: "Cicilan terpotong (run terbit)"
  def event_label("batas50_terpicu"), do: "Cicilan dikurangi batas 50% Pasal 65"
  def event_label("menunggak_jadwal"), do: "Jadwal memanjang (menunggak jadwal)"
  def event_label("pembayaran_luar"), do: "Pembayaran di luar slip"
  def event_label("potong_lebih_besar"), do: "Potong lebih besar run berikut"
  def event_label("penghapusan_diajukan"), do: "Penghapusan diajukan"
  def event_label("dihapuskan"), do: "Dihapuskan (persetujuan kedua)"
  def event_label("lunas"), do: "Lunas"
  def event_label("penyelesaian_keluar"), do: "Penyelesaian karyawan keluar dicatat"
  def event_label(other), do: other

  def changeset(history, attrs) do
    history
    |> cast(attrs, [:loan_id, :event, :from_status, :to_status, :reason, :actor_id])
    |> validate_required([:loan_id, :event])
    |> validate_inclusion(:event, @events)
    |> assoc_constraint(:loan)
  end
end
