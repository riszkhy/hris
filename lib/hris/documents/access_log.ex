defmodule Hris.Documents.AccessLog do
  @moduledoc """
  Audit satu akses dokumen karyawan (FR-11 Sprint 13): lihat, unduh,
  upload, ganti versi, hapus. Ditulis sebelum berkas dikirim; gagal
  audit = akses gagal (pola `report_export_logs` Sprint 11).
  Snapshot nama/kode karyawan + jenis supaya audit tetap terbaca
  walau data berubah. Tidak menyimpan isi berkas, kunci storage,
  atau nama berkas asli.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @actions ~w(lihat unduh upload ganti hapus)

  schema "document_access_logs" do
    field :employee_name, :string
    field :employee_code, :string
    field :kind, :string
    field :action, :string
    field :reason, :string

    belongs_to :actor, Hris.Accounts.User
    belongs_to :employee_document, Hris.Documents.EmployeeDocument
    belongs_to :employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def actions, do: @actions

  def action_label("lihat"), do: "Lihat"
  def action_label("unduh"), do: "Unduh"
  def action_label("upload"), do: "Upload"
  def action_label("ganti"), do: "Ganti versi"
  def action_label("hapus"), do: "Hapus"
  def action_label(other), do: other

  def changeset(log, attrs) do
    log
    |> cast(attrs, [
      :actor_id,
      :employee_document_id,
      :employee_id,
      :employee_name,
      :employee_code,
      :kind,
      :action,
      :reason
    ])
    |> validate_required([:action])
    |> validate_inclusion(:action, @actions)
    |> assoc_constraint(:actor)
    |> assoc_constraint(:employee_document)
    |> assoc_constraint(:employee)
    |> check_constraint(:action, name: :document_access_logs_action_must_be_valid)
  end
end
