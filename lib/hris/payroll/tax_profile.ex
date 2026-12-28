defmodule Hris.Payroll.TaxProfile do
  @moduledoc """
  Profil pajak karyawan per tahun pajak (Sprint 19 FR-17 §4).

  Status PTKP awal tahun + klasifikasi pajak + status NPWP/NIK
  (tanpa nomor penuh, §4.3) + saldo awal tahun berjalan (§4.4) +
  zakat tahunan via pemberi kerja. Kategori TER dan nilai PTKP
  diturunkan kode dari `ptkp_status`, tidak diisi bebas. Profil
  kosong berarti belum diisi HR — bukan default TK/0; slip
  karyawan itu incomplete dan run tidak bisa diterbitkan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Hris.Payroll.Tax

  @money_fields [
    :opening_gross,
    :opening_pph21,
    :opening_employee_contributions,
    :opening_zakat,
    :annual_zakat
  ]

  schema "employee_tax_profiles" do
    field :tax_year, :integer
    field :ptkp_status, :string
    field :tax_class, :string
    field :npwp_status, :string, default: "belum_dicek"
    field :npwp_checked_on, :date
    field :opening_gross, :integer, default: 0
    field :opening_pph21, :integer, default: 0
    field :opening_employee_contributions, :integer, default: 0
    field :opening_months, :integer, default: 0
    field :opening_zakat, :integer, default: 0
    field :annual_zakat, :integer, default: 0
    field :opening_source, :string
    field :opening_confirmed_at, :utc_datetime

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :npwp_checked_by, Hris.Accounts.User
    belongs_to :opening_confirmed_by, Hris.Accounts.User
    has_many :history, Hris.Payroll.TaxProfileHistory, foreign_key: :tax_profile_id

    timestamps(type: :utc_datetime)
  end

  def money_fields, do: @money_fields

  def changeset(profile, attrs) do
    profile
    |> cast(
      attrs,
      [
        :tax_year,
        :ptkp_status,
        :tax_class,
        :npwp_status,
        :npwp_checked_on,
        :opening_months,
        :opening_source
      ] ++ @money_fields
    )
    |> validate_required([:tax_year, :ptkp_status, :tax_class, :npwp_status])
    |> validate_number(:tax_year, greater_than_or_equal_to: 2024, less_than_or_equal_to: 2100)
    |> validate_inclusion(:ptkp_status, Tax.ptkp_statuses())
    |> validate_inclusion(:tax_class, Tax.tax_classes())
    |> validate_inclusion(:npwp_status, Tax.npwp_statuses())
    |> validate_number(:opening_months, greater_than_or_equal_to: 0, less_than_or_equal_to: 12)
    |> default_blank_amounts()
    |> validate_money_non_negative()
    |> unique_constraint([:employee_id, :tax_year],
      name: :employee_tax_profiles_employee_year_unique
    )
    |> assoc_constraint(:employee)
    |> check_constraint(:ptkp_status, name: :employee_tax_profiles_ptkp_valid)
    |> check_constraint(:tax_class, name: :employee_tax_profiles_class_valid)
    |> check_constraint(:npwp_status, name: :employee_tax_profiles_npwp_valid)
  end

  # Field nominal dikosongkan di form = 0, bukan nil ke kolom
  # NOT NULL.
  defp default_blank_amounts(changeset) do
    Enum.reduce(@money_fields ++ [:opening_months], changeset, fn field, changeset ->
      if is_nil(get_field(changeset, field)),
        do: put_change(changeset, field, 0),
        else: changeset
    end)
  end

  defp validate_money_non_negative(changeset) do
    Enum.reduce(@money_fields, changeset, fn field, changeset ->
      validate_number(changeset, field, greater_than_or_equal_to: 0)
    end)
  end

  @doc "True bila saldo awal sudah dikonfirmasi HR (termasuk nol eksplisit, Sprint 22 §6.1)."
  def opening_confirmed?(%__MODULE__{opening_confirmed_at: %DateTime{}}), do: true
  def opening_confirmed?(%__MODULE__{}), do: false

  @doc "True bila saldo awal tercatat (salah satu komponen bukan nol)."
  def opening_recorded?(%__MODULE__{} = profile) do
    profile.opening_gross > 0 or profile.opening_pph21 > 0 or
      profile.opening_employee_contributions > 0 or profile.opening_months > 0 or
      profile.opening_zakat > 0
  end
end
