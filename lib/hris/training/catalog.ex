defmodule Hris.Training.Catalog do
  @moduledoc """
  Katalog pelatihan (FR-14 Sprint 16, spesifikasi §3): judul,
  kategori tetap 6, penyelenggara internal/eksternal, bersertifikat
  + masa berlaku (bulan), penanda wajib + cakupan departemen/jabatan
  (OI-31), aktif/nonaktif. Tanpa seed katalog karangan — judul
  pelatihan nyata adalah data perusahaan.

  `certificate_validity_months` untuk katalog bersertifikat adalah
  masa berlaku sertifikat; untuk katalog tanpa sertifikat labelnya
  di UI menjadi "masa berlaku kepatuhan (bulan)" (§7.2). Kosong =
  tanpa kedaluwarsa / sekali selesai patuh selamanya.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @categories ~w(keselamatan_k3 teknis_produksi kualitas kepemimpinan administrasi lainnya)
  @provider_kinds ~w(internal eksternal)

  schema "training_catalogs" do
    field :title, :string
    field :category, :string
    field :provider_kind, :string, default: "internal"
    field :provider_name, :string
    field :description, :string
    field :has_certificate, :boolean, default: false
    field :certificate_validity_months, :integer
    field :is_mandatory, :boolean, default: false
    field :active, :boolean, default: true

    belongs_to :created_by, Hris.Accounts.User
    belongs_to :updated_by, Hris.Accounts.User
    has_many :sessions, Hris.Training.Session
    has_many :mandatory_departments, Hris.Training.MandatoryDepartment
    has_many :mandatory_positions, Hris.Training.MandatoryPosition

    timestamps(type: :utc_datetime)
  end

  def categories, do: @categories
  def provider_kinds, do: @provider_kinds

  def category_label("keselamatan_k3"), do: "Keselamatan & K3"
  def category_label("teknis_produksi"), do: "Teknis Produksi"
  def category_label("kualitas"), do: "Kualitas"
  def category_label("kepemimpinan"), do: "Kepemimpinan"
  def category_label("administrasi"), do: "Administrasi"
  def category_label("lainnya"), do: "Lainnya"
  def category_label(other), do: other

  def category_options, do: Enum.map(@categories, &{category_label(&1), &1})

  def provider_kind_label("internal"), do: "Internal"
  def provider_kind_label("eksternal"), do: "Eksternal"
  def provider_kind_label(other), do: other

  @doc "Nama penyelenggara tampil: nama lembaga eksternal, atau \"Internal\"."
  def provider_label(%__MODULE__{provider_kind: "eksternal", provider_name: name}),
    do: name || "Eksternal"

  def provider_label(%__MODULE__{}), do: "Internal"

  def changeset(catalog, attrs) do
    catalog
    |> cast(attrs, [
      :title,
      :category,
      :provider_kind,
      :provider_name,
      :description,
      :has_certificate,
      :certificate_validity_months,
      :is_mandatory,
      :active
    ])
    |> update_change(:title, &trim_or_nil/1)
    |> update_change(:provider_name, &trim_or_nil/1)
    |> update_change(:description, &trim_or_nil/1)
    |> normalize_provider_name()
    |> validate_required([:title, :category, :provider_kind])
    |> validate_length(:title, max: 200)
    |> validate_length(:provider_name, max: 200)
    |> validate_length(:description, max: 2_000)
    |> validate_inclusion(:category, @categories)
    |> validate_inclusion(:provider_kind, @provider_kinds)
    |> validate_number(:certificate_validity_months, greater_than: 0)
    |> validate_provider_name()
    |> check_constraint(:category, name: :training_catalogs_category_valid)
    |> check_constraint(:provider_kind, name: :training_catalogs_provider_kind_valid)
    |> check_constraint(:provider_name, name: :training_catalogs_provider_name_valid)
    |> check_constraint(:certificate_validity_months,
      name: :training_catalogs_validity_positive
    )
  end

  # Internal tidak punya nama lembaga; eksternal wajib nama lembaga.
  defp normalize_provider_name(changeset) do
    if get_field(changeset, :provider_kind) == "internal" do
      put_change(changeset, :provider_name, nil)
    else
      changeset
    end
  end

  defp validate_provider_name(changeset) do
    if get_field(changeset, :provider_kind) == "eksternal" and
         get_field(changeset, :provider_name) in [nil, ""] do
      add_error(changeset, :provider_name, "nama lembaga penyelenggara wajib diisi")
    else
      changeset
    end
  end

  defp trim_or_nil(nil), do: nil

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(value), do: value
end
