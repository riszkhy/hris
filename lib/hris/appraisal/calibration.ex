defmodule Hris.Appraisal.Calibration do
  @moduledoc """
  Kalibrasi nilai akhir resmi (FR-13 Sprint 15): kategori alasan +
  catatan wajib, terlihat karyawan sesudah hasil terbit. Nilai
  asli atasan dan nilai terhitung tidak ditimpa.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @reason_categories ~w(konsistensi_antar_atasan capaian_luar_biasa keadaan_khusus koreksi_kesalahan lainnya)

  schema "appraisal_calibrations" do
    field :previous_score, :decimal
    field :new_score, :decimal
    field :reason_category, :string
    field :note, :string

    belongs_to :participant, Hris.Appraisal.Participant
    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def reason_categories, do: @reason_categories

  def reason_category_label("konsistensi_antar_atasan"), do: "Konsistensi antar-atasan"
  def reason_category_label("capaian_luar_biasa"), do: "Capaian luar biasa"
  def reason_category_label("keadaan_khusus"), do: "Keadaan khusus"
  def reason_category_label("koreksi_kesalahan"), do: "Koreksi kesalahan"
  def reason_category_label("lainnya"), do: "Lainnya"
  def reason_category_label(other), do: other

  def changeset(calibration, attrs) do
    calibration
    |> cast(attrs, [:previous_score, :new_score, :reason_category, :note])
    |> validate_required([:previous_score, :new_score, :reason_category, :note])
    |> validate_inclusion(:reason_category, @reason_categories)
    |> check_constraint(:new_score, name: :appraisal_calibrations_scores_valid)
    |> check_constraint(:reason_category, name: :appraisal_calibrations_reason_valid)
  end
end
