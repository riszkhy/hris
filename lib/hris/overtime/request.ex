defmodule Hris.Overtime.Request do
  @moduledoc """
  Pengajuan lembur (FR-05, SRS §4.2).

  Lembur hanya dari pengajuan sebelum dilaksanakan, approval dua tahap
  berurutan atasan langsung → HR. Status:
  `menunggu_atasan → menunggu_hr → disetujui | ditolak`; penolakan di
  tahap mana pun mengakhiri pengajuan dengan `rejection_reason` wajib.
  Karyawan tanpa atasan langsung langsung masuk `menunggu_hr` dengan
  penanda tanpa atasan (`supervisor_id` kosong), tidak terblokir.

  Sprint 4 menyimpan jam rencana + mode tarif, bukan rupiah: angka
  tarif/kelipatan/batas akumulasi masih TBD (OI-05/OI-06/OI-09) dan
  dihitung Sprint 7 dari konfigurasi. Karyawan Harian dipaksa mode
  `flat` (flat per jam, angka berbeda — angkanya TBD).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(menunggu_atasan menunggu_hr disetujui ditolak)
  @rate_modes ~w(per_jam flat)
  @day_types ~w(biasa libur)

  schema "overtime_requests" do
    field :planned_start_at, :utc_datetime
    field :planned_end_at, :utc_datetime
    field :reason, :string
    field :rate_mode, :string, default: "per_jam"
    field :day_type, :string, default: "biasa"
    field :status, :string
    field :supervisor_decided_at, :utc_datetime
    field :hr_decided_at, :utc_datetime
    field :rejection_reason, :string

    belongs_to :employee, Hris.Employees.Employee
    # Snapshot atasan saat pengajuan dibuat: antrean approval tidak
    # berpindah diam-diam bila atasan karyawan berganti di tengah jalan.
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :supervisor_decided_by, Hris.Accounts.User
    belongs_to :hr_decided_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def rate_modes, do: @rate_modes
  def day_types, do: @day_types

  def status_label("menunggu_atasan"), do: "Menunggu Atasan"
  def status_label("menunggu_hr"), do: "Menunggu HR"
  def status_label("disetujui"), do: "Disetujui"
  def status_label("ditolak"), do: "Ditolak"
  def status_label(other), do: other

  def rate_mode_label("per_jam"), do: "Per jam"
  def rate_mode_label("flat"), do: "Flat"
  def rate_mode_label(other), do: other

  def day_type_label("biasa"), do: "Hari biasa"
  def day_type_label("libur"), do: "Hari libur/Minggu"
  def day_type_label(other), do: other

  @doc "Durasi rencana dalam menit, dihitung dari kedua datetime (aman menyeberang tengah malam)."
  def planned_minutes(%__MODULE__{planned_start_at: start_at, planned_end_at: end_at}) do
    div(DateTime.diff(end_at, start_at, :second), 60)
  end

  @doc "True bila pengajuan masuk antrean HR tanpa tahap atasan (karyawan tanpa atasan langsung)."
  def without_supervisor?(%__MODULE__{supervisor_id: nil}), do: true
  def without_supervisor?(%__MODULE__{}), do: false

  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :employee_id,
      :supervisor_id,
      :planned_start_at,
      :planned_end_at,
      :reason,
      :rate_mode,
      :day_type,
      :status,
      :supervisor_decided_by_id,
      :supervisor_decided_at,
      :hr_decided_by_id,
      :hr_decided_at,
      :rejection_reason
    ])
    |> validate_required([
      :employee_id,
      :planned_start_at,
      :planned_end_at,
      :reason,
      :rate_mode,
      :day_type,
      :status
    ])
    |> validate_length(:reason, max: 500)
    |> validate_length(:rejection_reason, max: 500)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:rate_mode, @rate_modes)
    |> validate_inclusion(:day_type, @day_types)
    |> validate_end_after_start()
    |> validate_rejection_reason_when_rejected()
    |> assoc_constraint(:employee)
    |> assoc_constraint(:supervisor)
    |> check_constraint(:status, name: :overtime_requests_status_must_be_valid)
    |> check_constraint(:rate_mode, name: :overtime_requests_rate_mode_must_be_valid)
    |> check_constraint(:day_type, name: :overtime_requests_day_type_must_be_valid)
    |> check_constraint(:planned_end_at, name: :overtime_requests_end_after_start)
    |> check_constraint(:rejection_reason, name: :overtime_requests_rejection_reason_required)
    |> exclusion_constraint(:planned_start_at,
      name: :overtime_requests_no_overlap,
      message: "pengajuan lembur tumpang tindih dengan pengajuan lain"
    )
  end

  defp validate_end_after_start(changeset) do
    start_at = get_field(changeset, :planned_start_at)
    end_at = get_field(changeset, :planned_end_at)

    if start_at && end_at && DateTime.compare(end_at, start_at) != :gt do
      add_error(changeset, :planned_end_at, "jam selesai harus setelah jam mulai")
    else
      changeset
    end
  end

  defp validate_rejection_reason_when_rejected(changeset) do
    reason = get_field(changeset, :rejection_reason)

    if get_field(changeset, :status) == "ditolak" and
         (is_nil(reason) or String.trim(reason) == "") do
      add_error(changeset, :rejection_reason, "alasan penolakan wajib diisi")
    else
      changeset
    end
  end
end
