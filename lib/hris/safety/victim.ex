defmodule Hris.Safety.Victim do
  @moduledoc """
  Korban laporan K3 (FR-19 §5): hanya kategori kasar — nama/
  karyawan, bagian tubuh kategori, tindakan pertama, hari kerja
  hilang manual HR (OI-64), status kembali bekerja. Diagnosis,
  rekam medis, dan surat dokter TIDAK dicatat di modul ini.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @body_parts ~w(kepala mata tangan_lengan kaki badan lainnya)
  @first_actions ~w(p3k rujuk_rs pulang lainnya)
  @return_statuses ~w(belum_kembali kembali_terbatas kembali_penuh)

  schema "k3_report_victims" do
    field :external_name, :string
    field :external_note, :string
    field :body_part, :string
    field :first_action, :string
    field :lost_workdays, :integer
    field :return_status, :string, default: "belum_kembali"

    belongs_to :report, Hris.Safety.Report
    belongs_to :employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  def body_parts, do: @body_parts
  def first_actions, do: @first_actions
  def return_statuses, do: @return_statuses

  def body_part_label("kepala"), do: "Kepala"
  def body_part_label("mata"), do: "Mata"
  def body_part_label("tangan_lengan"), do: "Tangan/lengan"
  def body_part_label("kaki"), do: "Kaki"
  def body_part_label("badan"), do: "Badan"
  def body_part_label("lainnya"), do: "Lainnya"
  def body_part_label(nil), do: "-"
  def body_part_label(other), do: other

  def first_action_label("p3k"), do: "P3K di tempat"
  def first_action_label("rujuk_rs"), do: "Dirujuk ke RS/faskes"
  def first_action_label("pulang"), do: "Pulang/istirahat"
  def first_action_label("lainnya"), do: "Lainnya"
  def first_action_label(nil), do: "-"
  def first_action_label(other), do: other

  def return_label("belum_kembali"), do: "Belum kembali bekerja"
  def return_label("kembali_terbatas"), do: "Kembali bekerja terbatas"
  def return_label("kembali_penuh"), do: "Kembali bekerja penuh"
  def return_label(other), do: other || "-"

  def display_name(%__MODULE__{employee: %Hris.Employees.Employee{name: name}}), do: name
  def display_name(%__MODULE__{external_name: name}), do: name || "-"

  def changeset(victim, attrs) do
    victim
    |> cast(attrs, [
      :employee_id,
      :external_name,
      :external_note,
      :body_part,
      :first_action,
      :lost_workdays,
      :return_status
    ])
    |> validate_inclusion(:body_part, @body_parts)
    |> validate_inclusion(:first_action, @first_actions)
    |> validate_inclusion(:return_status, @return_statuses)
    |> validate_number(:lost_workdays, greater_than_or_equal_to: 0)
    |> validate_length(:external_name, max: 255)
    |> validate_length(:external_note, max: 255)
    |> validate_identity()
    |> assoc_constraint(:employee)
    |> check_constraint(:employee_id, name: :k3_victims_identity_present)
  end

  defp validate_identity(changeset) do
    if get_field(changeset, :employee_id) ||
         present?(get_field(changeset, :external_name)) do
      changeset
    else
      add_error(changeset, :employee_id, "pilih karyawan atau isi nama pihak luar")
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
