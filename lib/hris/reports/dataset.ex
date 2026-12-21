defmodule Hris.Reports.Dataset do
  @moduledoc """
  Satu dataset laporan (Sprint 11 FR-09): judul kolom Bahasa
  Indonesia + baris bertipe. Dataset adalah satu-satunya sumber
  untuk tiga format (CSV/XLSX/PDF) supaya angka file selalu sama
  antar-format dan sama dengan layar (NFR-09).

  Tipe kolom: `:text`, `:integer`, `:money` (rupiah bulat),
  `:decimal` (mis. total jam 2 angka), `:date`, `:datetime`
  (NaiveDateTime waktu dinding Asia/Jakarta), `:time`
  (NaiveDateTime, tampil jam saja di CSV/PDF; XLSX sel tanggal-jam).
  Nilai kosong = `nil` (sel kosong, bukan "-" dan bukan 0).
  """

  @enforce_keys [:key, :sheet_name, :columns, :rows]
  defstruct [
    :key,
    :sheet_name,
    :columns,
    :rows,
    total_row: nil,
    pdf_columns: nil,
    note: nil
  ]

  @type column :: %{label: String.t(), type: atom(), width: number() | nil}
  @type t :: %__MODULE__{}

  @doc "Buat kolom dari daftar {label, type} atau {label, type, width}."
  def columns(specs) do
    Enum.map(specs, fn
      {label, type} -> %{label: label, type: type, width: nil}
      {label, type, width} -> %{label: label, type: type, width: width}
    end)
  end

  @doc "Jumlah baris data (tanpa judul dan tanpa baris TOTAL)."
  def row_count(%__MODULE__{rows: rows}), do: length(rows)
end
