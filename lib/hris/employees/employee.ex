defmodule Hris.Employees.Employee do
  @moduledoc """
  Data karyawan (FR-01, BRD §4.5).

  Status: `tetap` | `kontrak` | `harian`. Status `tetap` mencakup jalur
  calon Tetap/PKWTT yang memakai probation 3 bulan; `kontrak` (PKWT,
  1 tahun) tidak memakai probation (PP 35/2021 Pasal 12). Karena itu
  `probation_until` hanya boleh terisi untuk status `tetap`, dan
  `contract_until` hanya untuk status `kontrak`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(tetap kontrak harian)

  schema "employees" do
    field :name, :string
    field :employee_code, :string
    field :status, :string, default: "tetap"
    field :hire_date, :date
    field :probation_until, :date
    field :contract_until, :date
    field :active, :boolean, default: true

    belongs_to :department, Hris.Employees.Department
    belongs_to :position, Hris.Employees.Position
    belongs_to :supervisor, __MODULE__
    belongs_to :user, Hris.Accounts.User
    has_many :subordinates, __MODULE__, foreign_key: :supervisor_id
    has_many :shift_assignments, Hris.Scheduling.ShiftAssignment

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("tetap"), do: "Tetap"
  def status_label("kontrak"), do: "Kontrak"
  def status_label("harian"), do: "Harian"
  def status_label(other), do: other

  @doc "True bila karyawan calon Tetap masih dalam masa probation pada `today`."
  def in_probation?(employee, today \\ Date.utc_today())

  def in_probation?(%__MODULE__{status: "tetap", probation_until: %Date{} = until}, today) do
    Date.compare(today, until) != :gt
  end

  def in_probation?(%__MODULE__{}, _today), do: false

  def changeset(employee, attrs) do
    employee
    |> cast(attrs, [
      :name,
      :employee_code,
      :status,
      :hire_date,
      :probation_until,
      :contract_until,
      :active,
      :department_id,
      :position_id,
      :supervisor_id,
      :user_id
    ])
    |> validate_required([:name, :employee_code, :status, :hire_date])
    |> validate_length(:name, max: 150)
    |> validate_length(:employee_code, max: 50)
    |> validate_inclusion(:status, @statuses)
    |> validate_probation_only_for_tetap()
    |> validate_contract_only_for_kontrak()
    |> validate_supervisor_not_self()
    |> unique_constraint(:employee_code)
    |> unique_constraint(:user_id)
    |> assoc_constraint(:department)
    |> assoc_constraint(:position)
    |> assoc_constraint(:supervisor)
    |> assoc_constraint(:user)
    |> check_constraint(:status, name: :employees_status_must_be_valid)
    |> check_constraint(:probation_until, name: :employees_probation_only_for_tetap)
    |> check_constraint(:contract_until, name: :employees_contract_only_for_kontrak)
    |> check_constraint(:supervisor_id, name: :employees_supervisor_not_self)
  end

  defp validate_probation_only_for_tetap(changeset) do
    if get_field(changeset, :probation_until) && get_field(changeset, :status) != "tetap" do
      add_error(
        changeset,
        :probation_until,
        "probation hanya untuk calon Tetap (PKWTT), bukan Kontrak/Harian"
      )
    else
      changeset
    end
  end

  defp validate_contract_only_for_kontrak(changeset) do
    if get_field(changeset, :contract_until) && get_field(changeset, :status) != "kontrak" do
      add_error(
        changeset,
        :contract_until,
        "tanggal akhir kontrak hanya untuk status Kontrak"
      )
    else
      changeset
    end
  end

  defp validate_supervisor_not_self(changeset) do
    supervisor_id = get_field(changeset, :supervisor_id)
    id = get_field(changeset, :id)

    if supervisor_id && id && supervisor_id == id do
      add_error(changeset, :supervisor_id, "atasan langsung tidak boleh diri sendiri")
    else
      changeset
    end
  end
end
