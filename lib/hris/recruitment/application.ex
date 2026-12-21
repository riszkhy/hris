defmodule Hris.Recruitment.Application do
  @moduledoc """
  Satu lamaran pelamar ke satu lowongan (FR-12 Sprint 14).
  Pipeline baku OI-26: lamar -> screening -> interview -> tes ->
  offer -> diterima; ditolak dari tahap mana pun beralasan.
  Field CV/consent/konversi ditetapkan konteks, tidak di-cast form.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @stages ~w(lamar screening interview tes offer diterima ditolak)
  @pipeline ~w(lamar screening interview tes offer diterima)
  @sources ~w(halaman_publik referensi_karyawan walk_in portal_lowongan media_sosial lainnya)
  @rejection_categories ~w(
    tidak_memenuhi_kualifikasi pengalaman_kurang gaji_tidak_sesuai
    tidak_hadir mengundurkan_diri posisi_terisi spam lainnya
  )

  schema "applications" do
    field :stage, :string, default: "lamar"
    field :source, :string
    field :cover_note, :string
    field :cv_storage_key, :string
    field :cv_original_filename, :string
    field :cv_content_type, :string
    field :cv_byte_size, :integer
    field :consent_at, :utc_datetime
    field :consent_text_version, :string
    field :consent_source, :string
    field :rejection_category, :string
    field :rejection_note, :string
    field :converted_at, :utc_datetime

    belongs_to :applicant, Hris.Recruitment.Applicant
    belongs_to :job_opening, Hris.Recruitment.JobOpening
    belongs_to :consent_by, Hris.Accounts.User
    belongs_to :converted_employee, Hris.Employees.Employee
    belongs_to :created_by, Hris.Accounts.User
    has_many :stage_history, Hris.Recruitment.StageHistory
    has_many :interviews, Hris.Recruitment.Interview
    has_many :tests, Hris.Recruitment.ApplicationTest
    has_many :offers, Hris.Recruitment.JobOffer

    timestamps(type: :utc_datetime)
  end

  def stages, do: @stages
  def pipeline, do: @pipeline
  def sources, do: @sources
  def rejection_categories, do: @rejection_categories

  def stage_label("lamar"), do: "Lamar"
  def stage_label("screening"), do: "Screening"
  def stage_label("interview"), do: "Interview"
  def stage_label("tes"), do: "Tes"
  def stage_label("offer"), do: "Offer"
  def stage_label("diterima"), do: "Diterima"
  def stage_label("ditolak"), do: "Ditolak"
  def stage_label(other), do: other

  def source_label("halaman_publik"), do: "Halaman publik"
  def source_label("referensi_karyawan"), do: "Referensi karyawan"
  def source_label("walk_in"), do: "Walk-in"
  def source_label("portal_lowongan"), do: "Portal lowongan"
  def source_label("media_sosial"), do: "Media sosial"
  def source_label("lainnya"), do: "Lainnya"
  def source_label(other), do: other

  def rejection_category_label("tidak_memenuhi_kualifikasi"),
    do: "Tidak memenuhi kualifikasi"

  def rejection_category_label("pengalaman_kurang"), do: "Pengalaman kurang"
  def rejection_category_label("gaji_tidak_sesuai"), do: "Gaji tidak sesuai"
  def rejection_category_label("tidak_hadir"), do: "Tidak hadir"
  def rejection_category_label("mengundurkan_diri"), do: "Mengundurkan diri"
  def rejection_category_label("posisi_terisi"), do: "Posisi terisi"
  def rejection_category_label("spam"), do: "Spam"
  def rejection_category_label("lainnya"), do: "Lainnya"
  def rejection_category_label(other), do: other

  def changeset(application, attrs) do
    application
    |> cast(attrs, [:source, :cover_note])
    |> update_change(:cover_note, &trim_or_nil/1)
    |> validate_required([:source])
    |> validate_inclusion(:source, @sources)
    |> validate_length(:cover_note, max: 2_000)
    |> unique_constraint([:applicant_id, :job_opening_id],
      name: :applications_one_active_per_applicant_opening
    )
    |> unique_constraint(:converted_employee_id,
      name: :applications_converted_employee_unique
    )
    |> unique_constraint(:cv_storage_key, name: :applications_cv_storage_key_unique)
    |> assoc_constraint(:applicant)
    |> assoc_constraint(:job_opening)
    |> check_constraint(:stage, name: :applications_stage_must_be_valid)
    |> check_constraint(:source, name: :applications_source_must_be_valid)
    |> check_constraint(:rejection_category,
      name: :applications_rejection_category_must_be_valid
    )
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
