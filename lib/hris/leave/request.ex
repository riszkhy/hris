defmodule Hris.Leave.Request do
  @moduledoc """
  Pengajuan cuti & izin (FR-06) + cuti khusus (FR-21 Sprint 23).

  Jenis lama: `tahunan` (atasan → HR, memotong saldo), `sakit`
  (atasan → HR, wajib surat dokter), `izin_mendadak` (cukup atasan).
  Jenis khusus FR-21 tidak memotong saldo tahunan, tidak terblokir
  probation/Harian, durasi maksimum dari `leave_type_configs`
  (snapshot di `config_snapshot` saat diajukan), bukti per jenis
  (`evidence_status`), perpanjangan melahirkan/keguguran tertaut
  `parent_request_id` ber-surat dokter, tahap upah di `pay_stage`,
  berduka/pendampingan boleh diajukan sesudah kejadian
  (`submitted_late`, maks 7 hari, cukup atasan sesuai konfigurasi).
  Status: `menunggu_atasan → menunggu_hr → disetujui | ditolak`,
  plus `dibatalkan` (cuti khusus, beralasan).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(menunggu_atasan menunggu_hr disetujui ditolak dibatalkan)
  @base_types ~w(tahunan sakit izin_mendadak)
  @special_types ~w(
    melahirkan keguguran pendampingan_persalinan pendampingan_keguguran
    menikah menikahkan_anak mengkhitankan_anak membaptiskan_anak
    berduka_keluarga_inti berduka_serumah
  )
  @leave_types @base_types ++ @special_types
  # Jenis sensitif: notifikasi/email hanya menyebut "cuti khusus".
  @sensitive_types ~w(keguguran pendampingan_keguguran berduka_keluarga_inti berduka_serumah)
  @evidence_statuses ~w(lengkap menyusul tidak_wajib)

  schema "leave_requests" do
    field :leave_type, :string
    field :start_date, :date
    field :end_date, :date
    field :days, :integer
    field :reason, :string
    field :attachment_key, :string
    field :attachment_content_type, :string
    field :status, :string
    field :supervisor_decided_at, :utc_datetime
    field :hr_decided_at, :utc_datetime
    field :rejection_reason, :string
    field :carryover_days_used, :integer, default: 0
    field :entitlement_days_used, :integer, default: 0
    field :config_snapshot, :map, default: %{}
    field :evidence_status, :string, default: "tidak_wajib"
    field :pay_stage, :map, default: %{}
    field :submitted_late, :boolean, default: false
    field :agreed_extra_days, :integer, default: 0
    field :cancelled_at, :utc_datetime
    field :cancellation_reason, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :supervisor, Hris.Employees.Employee
    belongs_to :supervisor_decided_by, Hris.Accounts.User
    belongs_to :hr_decided_by, Hris.Accounts.User
    belongs_to :parent_request, __MODULE__
    belongs_to :created_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User
    has_many :history, Hris.Leave.RequestHistory, foreign_key: :leave_request_id

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def leave_types, do: @leave_types
  def base_types, do: @base_types
  def special_types, do: @special_types
  def evidence_statuses, do: @evidence_statuses

  def special?(leave_type), do: leave_type in @special_types
  def sensitive?(leave_type), do: leave_type in @sensitive_types

  def status_label("menunggu_atasan"), do: "Menunggu Atasan"
  def status_label("menunggu_hr"), do: "Menunggu HR"
  def status_label("disetujui"), do: "Disetujui"
  def status_label("ditolak"), do: "Ditolak"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label(other), do: other

  def leave_type_label("tahunan"), do: "Cuti tahunan"
  def leave_type_label("sakit"), do: "Cuti sakit"
  def leave_type_label("izin_mendadak"), do: "Izin mendadak"
  def leave_type_label("melahirkan"), do: "Cuti melahirkan"
  def leave_type_label("keguguran"), do: "Istirahat keguguran"
  def leave_type_label("pendampingan_persalinan"), do: "Cuti pendampingan istri melahirkan"
  def leave_type_label("pendampingan_keguguran"), do: "Cuti pendampingan istri keguguran"
  def leave_type_label("menikah"), do: "Izin menikah"
  def leave_type_label("menikahkan_anak"), do: "Izin menikahkan anak"
  def leave_type_label("mengkhitankan_anak"), do: "Izin mengkhitankan anak"
  def leave_type_label("membaptiskan_anak"), do: "Izin membaptiskan anak"
  def leave_type_label("berduka_keluarga_inti"), do: "Izin berduka — keluarga inti"
  def leave_type_label("berduka_serumah"), do: "Izin berduka — anggota keluarga serumah"
  def leave_type_label(other), do: other

  @doc "Label netral untuk laporan absensi/umum: cuti khusus tanpa jenis persis."
  def neutral_label(leave_type) do
    if special?(leave_type), do: "Cuti khusus", else: leave_type_label(leave_type)
  end

  def evidence_status_label("lengkap"), do: "Bukti lengkap"
  def evidence_status_label("menyusul"), do: "Bukti menyusul"
  def evidence_status_label("tidak_wajib"), do: "Bukti tidak wajib"
  def evidence_status_label(other), do: other

  @doc "True bila pengajuan masuk antrean HR tanpa tahap atasan (karyawan tanpa atasan langsung)."
  def without_supervisor?(%__MODULE__{supervisor_id: nil}), do: true
  def without_supervisor?(%__MODULE__{}), do: false

  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :employee_id,
      :supervisor_id,
      :leave_type,
      :start_date,
      :end_date,
      :days,
      :reason,
      :attachment_key,
      :attachment_content_type,
      :status,
      :supervisor_decided_by_id,
      :supervisor_decided_at,
      :hr_decided_by_id,
      :hr_decided_at,
      :rejection_reason,
      :carryover_days_used,
      :entitlement_days_used,
      :config_snapshot,
      :evidence_status,
      :parent_request_id,
      :pay_stage,
      :submitted_late,
      :agreed_extra_days,
      :created_by_id,
      :cancelled_by_id,
      :cancelled_at,
      :cancellation_reason
    ])
    |> validate_required([
      :employee_id,
      :leave_type,
      :start_date,
      :end_date,
      :days,
      :reason,
      :status
    ])
    |> validate_length(:reason, max: 500)
    |> validate_length(:rejection_reason, max: 500)
    |> validate_length(:cancellation_reason, max: 500)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:leave_type, @leave_types)
    |> validate_inclusion(:evidence_status, @evidence_statuses)
    |> validate_number(:days, greater_than: 0)
    |> validate_number(:agreed_extra_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 3)
    |> validate_end_not_before_start()
    |> validate_sick_note()
    |> validate_rejection_reason_when_rejected()
    |> validate_cancellation_reason_when_cancelled()
    |> assoc_constraint(:employee)
    |> assoc_constraint(:supervisor)
    |> assoc_constraint(:parent_request)
    |> check_constraint(:leave_type, name: :leave_requests_type_must_be_valid)
    |> check_constraint(:status, name: :leave_requests_status_must_be_valid)
    |> check_constraint(:end_date, name: :leave_requests_end_not_before_start)
    |> check_constraint(:rejection_reason, name: :leave_requests_rejection_reason_required)
    |> check_constraint(:attachment_key, name: :leave_requests_sick_note_required)
    |> check_constraint(:evidence_status,
      name: :leave_requests_evidence_status_must_be_valid
    )
    |> check_constraint(:agreed_extra_days, name: :leave_requests_agreed_extra_days_valid)
    |> check_constraint(:cancellation_reason,
      name: :leave_requests_cancellation_reason_required
    )
    |> exclusion_constraint(:start_date,
      name: :leave_requests_no_overlap,
      message: "pengajuan cuti/izin tumpang tindih dengan pengajuan lain"
    )
  end

  defp validate_end_not_before_start(changeset) do
    start_date = get_field(changeset, :start_date)
    end_date = get_field(changeset, :end_date)

    if start_date && end_date && Date.compare(end_date, start_date) == :lt do
      add_error(changeset, :end_date, "tanggal selesai tidak boleh sebelum tanggal mulai")
    else
      changeset
    end
  end

  defp validate_sick_note(changeset) do
    if get_field(changeset, :leave_type) == "sakit" and
         is_nil(get_field(changeset, :attachment_key)) do
      add_error(changeset, :attachment_key, "surat dokter wajib dilampirkan untuk cuti sakit")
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

  defp validate_cancellation_reason_when_cancelled(changeset) do
    reason = get_field(changeset, :cancellation_reason)

    if get_field(changeset, :status) == "dibatalkan" and
         (is_nil(reason) or String.trim(reason) == "") do
      add_error(changeset, :cancellation_reason, "alasan pembatalan wajib diisi")
    else
      changeset
    end
  end
end
