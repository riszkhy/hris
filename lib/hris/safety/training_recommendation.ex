defmodule Hris.Safety.TrainingRecommendation do
  @moduledoc """
  Usulan pelatihan ulang K3 (FR-19 §8): menunjuk katalog kategori
  `keselamatan_k3` yang ada + karyawan/departemen sasaran. Tidak
  otomatis mendaftarkan peserta (OI-32: HR mendaftarkan); tertandai
  `sudah_ditindaklanjuti` bila sasaran terdaftar sesi katalog itu
  sesudah usulan, atau manual HR beralasan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(diusulkan sudah_ditindaklanjuti)

  schema "k3_training_recommendations" do
    field :status, :string, default: "diusulkan"
    field :note, :string
    field :followed_up_at, :utc_datetime
    field :follow_up_reason, :string

    belongs_to :report, Hris.Safety.Report
    belongs_to :catalog, Hris.Training.Catalog
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :department, Hris.Employees.Department
    belongs_to :created_by, Hris.Accounts.User
    belongs_to :followed_up_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("diusulkan"), do: "Diusulkan — menunggu tindak lanjut HR pelatihan"
  def status_label("sudah_ditindaklanjuti"), do: "Sudah ditindaklanjuti"
  def status_label(other), do: other || "-"

  def changeset(recommendation, attrs) do
    recommendation
    |> cast(attrs, [:catalog_id, :employee_id, :department_id, :note])
    |> validate_required([:catalog_id], message: "wajib diisi")
    |> validate_length(:note, max: 2_000)
    |> validate_target()
    |> assoc_constraint(:employee)
    |> assoc_constraint(:department)
    |> check_constraint(:catalog_id, name: :k3_training_rec_target_present)
  end

  defp validate_target(changeset) do
    if get_field(changeset, :employee_id) || get_field(changeset, :department_id) do
      changeset
    else
      add_error(changeset, :employee_id, "pilih karyawan atau departemen sasaran")
    end
  end
end
