defmodule Hris.Documents.EmployeeDocument do
  @moduledoc """
  Satu versi berkas dokumen karyawan (FR-11 Sprint 13). Mengganti
  dokumen membuat baris baru dalam seri (`series_id`) yang sama;
  baris lama tetap tersimpan sebagai riwayat dan ditandai bukan
  berlaku (`is_current: false`). Hapus adalah tombstone
  (`deleted_at/by/reason`), berkas di storage dihapus konteks.

  Field internal (kunci storage, ukuran, pengunggah, seri/versi)
  tidak pernah di-cast dari form — ditetapkan `Hris.Documents`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  # paklaring (Sprint 18 OI-45): surat keterangan kerja, upload HR
  # saja, tidak terlihat atasan, tidak wajib karyawan aktif.
  @kinds ~w(ktp kk ijazah kontrak sertifikat paklaring lainnya)

  schema "employee_documents" do
    field :series_id, :integer
    field :version, :integer, default: 1
    field :is_current, :boolean, default: true
    field :kind, :string
    field :title, :string
    field :original_filename, :string
    field :storage_key, :string
    field :content_type, :string
    field :byte_size, :integer
    field :expires_on, :date
    field :note, :string
    field :deleted_at, :utc_datetime
    field :delete_reason, :string

    belongs_to :employee, Hris.Employees.Employee
    belongs_to :uploaded_by, Hris.Accounts.User
    belongs_to :deleted_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds

  @doc """
  Changeset metadata dari form HR: hanya jenis/judul/kedaluwarsa/
  catatan yang boleh datang dari pengguna.
  """
  def changeset(document, attrs) do
    document
    |> cast(attrs, [:kind, :title, :expires_on, :note])
    |> update_change(:title, &trim_or_nil/1)
    |> update_change(:note, &trim_or_nil/1)
    |> validate_required([:kind])
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:title, max: 200)
    |> validate_length(:note, max: 1_000)
    |> validate_title_for_lainnya()
    |> unique_constraint(:storage_key)
    |> unique_constraint([:series_id, :version],
      name: :employee_documents_series_id_version_index
    )
    |> unique_constraint(:series_id, name: :employee_documents_one_current_per_series)
    |> assoc_constraint(:employee)
    |> assoc_constraint(:uploaded_by)
    |> check_constraint(:kind, name: :employee_documents_kind_must_be_valid)
    |> check_constraint(:title, name: :employee_documents_lainnya_needs_title)
  end

  defp validate_title_for_lainnya(changeset) do
    if get_field(changeset, :kind) == "lainnya" and
         get_field(changeset, :title) in [nil, ""] do
      add_error(changeset, :title, "judul wajib diisi untuk dokumen Lainnya")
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
