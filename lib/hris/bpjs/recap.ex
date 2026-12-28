defmodule Hris.Bpjs.Recap do
  @moduledoc """
  Status terbayar rekap BPJS satu run payroll terbit per lembaga
  (FR-23 Sprint 23 §5.3). Angka rekap TIDAK disalin ke tabel ini —
  selalu dibaca dari rincian `bpjs_*` slip terbit; yang disimpan
  hanya status bayar manual, tanggal/pelaku/catatan, bukti bayar
  privat, penanda dicatat susulan, dan snapshot total saat
  ditandai terbayar untuk deteksi selisih sesudahnya.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @institutions ~w(kesehatan ketenagakerjaan)
  @statuses ~w(belum_dibayar terbayar)

  schema "bpjs_recaps" do
    field :institution, :string
    field :status, :string, default: "belum_dibayar"
    field :paid_on, :date
    field :note, :string
    field :recorded_late, :boolean, default: false
    field :proof_storage_key, :string
    field :proof_filename, :string
    field :proof_content_type, :string
    field :proof_byte_size, :integer
    field :totals_snapshot, :map, default: %{}

    belongs_to :payroll_run, Hris.Payroll.Run
    belongs_to :paid_by, Hris.Accounts.User
    has_many :history, Hris.Bpjs.RecapHistory, foreign_key: :bpjs_recap_id

    timestamps(type: :utc_datetime)
  end

  def institutions, do: @institutions
  def statuses, do: @statuses

  def institution_label("kesehatan"), do: "BPJS Kesehatan"
  def institution_label("ketenagakerjaan"), do: "BPJS Ketenagakerjaan"
  def institution_label(other), do: other

  def status_label("belum_dibayar"), do: "Belum dibayar"
  def status_label("terbayar"), do: "Terbayar"
  def status_label(other), do: other

  def changeset(recap, attrs) do
    recap
    |> cast(attrs, [
      :payroll_run_id,
      :institution,
      :status,
      :paid_on,
      :paid_by_id,
      :note,
      :recorded_late,
      :proof_storage_key,
      :proof_filename,
      :proof_content_type,
      :proof_byte_size,
      :totals_snapshot
    ])
    |> validate_required([:payroll_run_id, :institution, :status])
    |> validate_inclusion(:institution, @institutions)
    |> validate_inclusion(:status, @statuses)
    |> validate_paid_fields()
    |> unique_constraint([:payroll_run_id, :institution],
      name: :bpjs_recaps_run_institution_unique
    )
    |> assoc_constraint(:payroll_run)
    |> check_constraint(:institution, name: :bpjs_recaps_institution_must_be_valid)
    |> check_constraint(:status, name: :bpjs_recaps_status_must_be_valid)
    |> check_constraint(:paid_on, name: :bpjs_recaps_paid_fields_consistent)
  end

  defp validate_paid_fields(changeset) do
    case get_field(changeset, :status) do
      "terbayar" -> validate_required(changeset, [:paid_on, :paid_by_id])
      "belum_dibayar" -> changeset
      _other -> changeset
    end
  end
end
