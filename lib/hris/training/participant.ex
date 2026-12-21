defmodule Hris.Training.Participant do
  @moduledoc """
  Peserta satu sesi pelatihan (FR-14 Sprint 16, spesifikasi §5-§6).

  Status: `daftar_tunggu -> terdaftar -> hadir | tidak_hadir ->
  selesai | tidak_selesai`, plus `batal` (dibatalkan HR beralasan)
  dan `dibatalkan_sesi` (sesi dibatalkan). Kolom `attendance`/
  `completion`/`score` menyimpan rincian tahap akhir; status
  diturunkan darinya oleh konteks supaya satu sumber kebenaran.
  "Belum dicatat" = status `terdaftar` + `attendance` kosong,
  dibedakan dari `tidak_hadir` di UI dan laporan.

  Satu karyawan satu baris aktif per sesi (partial unique index);
  baris batal tetap tersimpan dan karyawan boleh didaftarkan lagi
  sebagai baris baru. `certificate_document_id` menautkan peserta
  ke dokumen karyawan jenis sertifikat (FR-11).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(daftar_tunggu terdaftar hadir tidak_hadir selesai tidak_selesai batal dibatalkan_sesi)
  @seat_statuses ~w(terdaftar hadir tidak_hadir selesai tidak_selesai)
  @cancelled_statuses ~w(batal dibatalkan_sesi)

  schema "training_participants" do
    field :status, :string
    field :registered_at, :utc_datetime
    field :waitlist_position, :integer
    field :conflict_note, :string
    field :note, :string
    field :attendance, :string
    field :score, :integer
    field :completion, :string
    field :completion_reason, :string
    field :cancelled_reason, :string
    field :cancelled_at, :utc_datetime

    belongs_to :session, Hris.Training.Session
    belongs_to :employee, Hris.Employees.Employee
    belongs_to :registered_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User
    belongs_to :certificate_document, Hris.Documents.EmployeeDocument
    has_many :history, Hris.Training.ParticipantHistory

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc "Status yang menempati kursi kapasitas sesi."
  def seat_statuses, do: @seat_statuses

  def cancelled_statuses, do: @cancelled_statuses

  def status_label("daftar_tunggu"), do: "Daftar Tunggu"
  def status_label("terdaftar"), do: "Terdaftar"
  def status_label("hadir"), do: "Hadir"
  def status_label("tidak_hadir"), do: "Tidak Hadir"
  def status_label("selesai"), do: "Selesai"
  def status_label("tidak_selesai"), do: "Tidak Selesai"
  def status_label("batal"), do: "Batal"
  def status_label("dibatalkan_sesi"), do: "Sesi Dibatalkan"
  def status_label(other), do: other

  def attendance_label("hadir"), do: "Hadir"
  def attendance_label("tidak_hadir"), do: "Tidak hadir"
  def attendance_label(nil), do: "Belum dicatat"
  def attendance_label(other), do: other

  def completion_label("selesai"), do: "Selesai"
  def completion_label("tidak_selesai"), do: "Tidak selesai"
  def completion_label(nil), do: "Belum dicatat"
  def completion_label(other), do: other

  @doc "True bila peserta menempati kursi (bukan daftar tunggu/batal)."
  def seat?(%__MODULE__{status: status}), do: status in @seat_statuses

  @doc "True bila baris peserta masih aktif (bukan batal/dibatalkan sesi)."
  def active?(%__MODULE__{status: status}), do: status not in @cancelled_statuses

  def changeset(participant, attrs) do
    participant
    |> cast(attrs, [
      :session_id,
      :employee_id,
      :status,
      :registered_by_id,
      :registered_at,
      :waitlist_position,
      :conflict_note,
      :note,
      :attendance,
      :score,
      :completion,
      :completion_reason,
      :certificate_document_id,
      :cancelled_reason,
      :cancelled_by_id,
      :cancelled_at
    ])
    |> validate_required([:session_id, :employee_id, :status, :registered_at])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:attendance, ~w(hadir tidak_hadir))
    |> validate_inclusion(:completion, ~w(selesai tidak_selesai))
    |> validate_number(:score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_completion_needs_attendance()
    |> validate_score_needs_attendance()
    |> assoc_constraint(:session)
    |> assoc_constraint(:employee)
    |> unique_constraint([:session_id, :employee_id],
      name: :training_participants_one_active_per_session,
      message: "karyawan sudah terdaftar aktif di sesi ini"
    )
    |> check_constraint(:status, name: :training_participants_status_valid)
    |> check_constraint(:attendance, name: :training_participants_attendance_valid)
    |> check_constraint(:completion, name: :training_participants_completion_valid)
    |> check_constraint(:score, name: :training_participants_score_range)
    |> check_constraint(:completion,
      name: :training_participants_completion_needs_attendance
    )
    |> check_constraint(:score, name: :training_participants_score_needs_attendance)
    |> check_constraint(:cancelled_reason,
      name: :training_participants_cancelled_needs_reason
    )
  end

  defp validate_completion_needs_attendance(changeset) do
    if get_field(changeset, :completion) && get_field(changeset, :attendance) != "hadir" do
      add_error(changeset, :completion, "penyelesaian mensyaratkan peserta hadir")
    else
      changeset
    end
  end

  defp validate_score_needs_attendance(changeset) do
    if get_field(changeset, :score) && get_field(changeset, :attendance) != "hadir" do
      add_error(changeset, :score, "nilai hanya untuk peserta hadir")
    else
      changeset
    end
  end
end
