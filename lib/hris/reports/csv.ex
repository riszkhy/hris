defmodule Hris.Reports.Csv do
  @moduledoc """
  Formatter CSV laporan (Sprint 11): UTF-8 dengan BOM (Excel membaca
  Bahasa Indonesia dengan benar), pemisah koma, akhir baris CRLF,
  quoting RFC 4180 lewat NimbleCSV, pengaman formula injection untuk
  sel teks diawali `=`, `+`, `-`, `@` (nama/alasan adalah input
  pengguna, tidak boleh dieksekusi Excel sebagai formula).
  """

  alias Hris.Reports.Dataset

  NimbleCSV.define(__MODULE__.Parser, separator: ",", escape: "\"")

  @bom "\uFEFF"

  @doc "Render satu dataset menjadi binary CSV (termasuk BOM + baris TOTAL bila ada)."
  def render(%Dataset{} = dataset) do
    rows =
      [Enum.map(dataset.columns, & &1.label)] ++
        Enum.map(dataset.rows, &row_values(dataset.columns, &1)) ++
        total_values(dataset)

    @bom <>
      (rows
       |> __MODULE__.Parser.dump_to_iodata()
       |> IO.iodata_to_binary()
       |> String.replace("\n", "\r\n"))
  end

  defp total_values(%Dataset{total_row: nil}), do: []

  defp total_values(%Dataset{} = dataset),
    do: [row_values(dataset.columns, dataset.total_row)]

  defp row_values(columns, row) do
    columns
    |> Enum.zip(row)
    |> Enum.map(fn {column, value} -> cell(column.type, value) end)
  end

  defp cell(_type, nil), do: ""
  defp cell(:date, %Date{} = date), do: Date.to_iso8601(date)
  defp cell(:datetime, %NaiveDateTime{} = dt), do: format_datetime(dt)
  defp cell(:time, %NaiveDateTime{} = dt), do: format_time(dt)

  defp cell(:decimal, value) when is_number(value),
    do: :erlang.float_to_binary(value / 1, decimals: 2)

  defp cell(type, value) when type in [:integer, :money] and is_integer(value),
    do: Integer.to_string(value)

  defp cell(_type, value) when is_binary(value), do: guard_formula(value)
  defp cell(_type, value), do: guard_formula(to_string(value))

  defp format_datetime(dt) do
    "#{Date.to_iso8601(NaiveDateTime.to_date(dt))} #{format_time(dt)}"
  end

  defp format_time(dt) do
    "#{pad(dt.hour)}:#{pad(dt.minute)}"
  end

  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")

  @doc "Awalan `'` untuk sel teks yang bisa dibaca Excel sebagai formula."
  def guard_formula(<<first, _rest::binary>> = value) when first in [?=, ?+, ?-, ?@],
    do: "'" <> value

  def guard_formula(value), do: value
end
