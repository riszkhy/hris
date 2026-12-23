defmodule Hris.Safety.Investigation do
  @moduledoc """
  Investigasi laporan K3 (FR-19 §6): kronologi, akar masalah
  kategori (boleh lebih dari satu, satu utama), faktor penyumbang,
  kesimpulan. Kategori `manusia` tidak otomatis berarti
  menyalahkan korban — fokus perbaikan sistem.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @root_causes ~w(manusia mesin_alat material metode_prosedur lingkungan_area manajemen_sistem belum_diketahui)

  schema "k3_investigations" do
    field :chronology, :string
    field :root_causes, {:array, :string}, default: []
    field :primary_root_cause, :string
    field :contributing_factors, :string
    field :conclusion, :string
    field :needs_retraining, :boolean, default: false
    field :completed_at, :utc_datetime

    belongs_to :report, Hris.Safety.Report
    belongs_to :investigator_user, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def root_causes, do: @root_causes

  def root_cause_label("manusia"), do: "Manusia (kompetensi/kelelahan/prosedur)"
  def root_cause_label("mesin_alat"), do: "Mesin/alat"
  def root_cause_label("material"), do: "Material"
  def root_cause_label("metode_prosedur"), do: "Metode/prosedur"
  def root_cause_label("lingkungan_area"), do: "Lingkungan/area"
  def root_cause_label("manajemen_sistem"), do: "Manajemen/sistem"
  def root_cause_label("belum_diketahui"), do: "Belum diketahui"
  def root_cause_label(nil), do: "-"
  def root_cause_label(other), do: other

  def changeset(investigation, attrs) do
    investigation
    |> cast(attrs, [
      :chronology,
      :root_causes,
      :primary_root_cause,
      :contributing_factors,
      :conclusion,
      :needs_retraining
    ])
    |> validate_length(:chronology, max: 10_000)
    |> validate_length(:contributing_factors, max: 5_000)
    |> validate_length(:conclusion, max: 10_000)
    |> validate_subset(:root_causes, @root_causes)
    |> validate_inclusion(:primary_root_cause, @root_causes)
    |> validate_primary_in_causes()
    |> unique_constraint(:report_id)
    |> check_constraint(:primary_root_cause, name: :k3_investigations_primary_valid)
  end

  defp validate_primary_in_causes(changeset) do
    primary = get_field(changeset, :primary_root_cause)
    causes = get_field(changeset, :root_causes) || []

    if primary && causes != [] && primary not in causes do
      add_error(changeset, :primary_root_cause, "akar masalah utama harus termasuk yang dipilih")
    else
      changeset
    end
  end
end
