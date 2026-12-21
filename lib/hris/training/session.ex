defmodule Hris.Training.Session do
  @moduledoc """
  Sesi/jadwal pelatihan (FR-14 Sprint 16, spesifikasi §4): satu
  katalog banyak sesi, tanggal+jam tersimpan UTC ditampilkan
  Asia/Jakarta, tempat/media teks bebas, pemateri internal
  (karyawan) dan/atau eksternal (nama bebas), kapasitas wajib
  (> 0, supaya daftar tunggu punya arti), biaya opsional hanya HR,
  status `terjadwal -> berjalan -> selesai | dibatalkan` beralasan.
  Sesi berulang dibuat satu per satu dari katalog yang sama.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(terjadwal berjalan selesai dibatalkan)

  schema "training_sessions" do
    field :starts_at, :utc_datetime
    field :ends_at, :utc_datetime
    field :location, :string
    field :trainer_name, :string
    field :capacity, :integer
    field :cost_per_participant, :integer
    field :total_cost, :integer
    field :status, :string, default: "terjadwal"
    field :cancelled_reason, :string
    field :cancelled_at, :utc_datetime

    belongs_to :catalog, Hris.Training.Catalog
    belongs_to :trainer_employee, Hris.Employees.Employee
    belongs_to :cancelled_by, Hris.Accounts.User
    belongs_to :created_by, Hris.Accounts.User
    belongs_to :updated_by, Hris.Accounts.User
    has_many :participants, Hris.Training.Participant

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def status_label("terjadwal"), do: "Terjadwal"
  def status_label("berjalan"), do: "Berjalan"
  def status_label("selesai"), do: "Selesai"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label(other), do: other

  @doc """
  Status tampil: sesi terjadwal yang jamnya sedang berlangsung
  terbaca "Berjalan" dari jam (§4.2), status tersimpan tetap diubah
  manual HR. Sesi lewat jadwal belum ditutup diberi penanda
  terpisah `overdue?/2`.
  """
  def display_status(%__MODULE__{status: "terjadwal"} = session, now) do
    if DateTime.compare(session.starts_at, now) != :gt and
         DateTime.compare(now, session.ends_at) == :lt do
      "berjalan"
    else
      "terjadwal"
    end
  end

  def display_status(%__MODULE__{status: status}, _now), do: status

  @doc "True bila sesi terjadwal/berjalan sudah lewat jam selesai tapi belum ditutup HR."
  def overdue?(%__MODULE__{status: status} = session, now)
      when status in ["terjadwal", "berjalan"] do
    DateTime.compare(session.ends_at, now) != :gt
  end

  def overdue?(%__MODULE__{}, _now), do: false

  def changeset(session, attrs) do
    session
    |> cast(attrs, [
      :catalog_id,
      :starts_at,
      :ends_at,
      :location,
      :trainer_employee_id,
      :trainer_name,
      :capacity,
      :cost_per_participant,
      :total_cost
    ])
    |> update_change(:location, &trim_or_nil/1)
    |> update_change(:trainer_name, &trim_or_nil/1)
    |> validate_required([:catalog_id, :starts_at, :ends_at, :location, :capacity])
    |> validate_length(:location, max: 500)
    |> validate_length(:trainer_name, max: 200)
    |> validate_number(:capacity, greater_than: 0)
    |> validate_number(:cost_per_participant, greater_than_or_equal_to: 0)
    |> validate_number(:total_cost, greater_than_or_equal_to: 0)
    |> validate_ends_after_starts()
    |> assoc_constraint(:catalog)
    |> assoc_constraint(:trainer_employee)
    |> check_constraint(:ends_at, name: :training_sessions_ends_after_starts)
    |> check_constraint(:capacity, name: :training_sessions_capacity_positive)
    |> check_constraint(:cost_per_participant,
      name: :training_sessions_costs_non_negative
    )
    |> check_constraint(:status, name: :training_sessions_status_valid)
  end

  defp validate_ends_after_starts(changeset) do
    starts_at = get_field(changeset, :starts_at)
    ends_at = get_field(changeset, :ends_at)

    if starts_at && ends_at && DateTime.compare(ends_at, starts_at) != :gt do
      add_error(changeset, :ends_at, "jam selesai harus sesudah jam mulai")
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
