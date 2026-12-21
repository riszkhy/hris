defmodule Hris.Reports.Xlsx do
  @moduledoc """
  Formatter XLSX laporan (Sprint 11) lewat Elixlsx (OpenXML murni
  Elixir): satu sheet per dataset, baris judul tebal, freeze pane di
  bawah judul, autofilter, lebar kolom per laporan, sel angka dan
  tanggal bertipe (bisa diolah Excel), rupiah berformat `#,##0`,
  baris TOTAL payroll tebal, pengaman formula injection sama
  seperti CSV.

  Elixlsx 0.6 tidak punya autofilter, jadi elemen `<autoFilter>`
  disisipkan ke XML sheet sesudah penulisan (posisi sesudah
  `</sheetData>`, sebelum `<pageMargins>`, sesuai urutan skema
  CT_Worksheet).
  """

  alias Elixlsx.{Sheet, Workbook}
  alias Hris.Reports.{Csv, Dataset}

  @doc "Render daftar dataset menjadi binary XLSX (satu sheet per dataset)."
  def render(datasets) when is_list(datasets) do
    sheets = Enum.map(datasets, &sheet/1)

    {:ok, {_name, binary}} =
      Elixlsx.write_to_memory(%Workbook{sheets: sheets}, "laporan.xlsx")

    add_autofilters(binary, datasets)
  end

  defp sheet(%Dataset{} = dataset) do
    sheet =
      dataset.sheet_name
      |> Sheet.with_name()
      |> Sheet.set_pane_freeze(1, 0)

    sheet =
      dataset.columns
      |> Enum.with_index()
      |> Enum.reduce(sheet, fn {column, index}, sheet ->
        sheet
        |> Sheet.set_at(0, index, column.label, bold: true)
        |> Sheet.set_col_width(column_letter(index), column.width || default_width(column))
      end)

    sheet =
      dataset.rows
      |> Enum.with_index(1)
      |> Enum.reduce(sheet, fn {row, row_index}, sheet ->
        put_row(sheet, dataset.columns, row, row_index, [])
      end)

    case dataset.total_row do
      nil ->
        sheet

      total_row ->
        put_row(sheet, dataset.columns, total_row, length(dataset.rows) + 1, bold: true)
    end
  end

  defp put_row(sheet, columns, row, row_index, opts) do
    columns
    |> Enum.zip(row)
    |> Enum.with_index()
    |> Enum.reduce(sheet, fn {{column, value}, col_index}, sheet ->
      case cell_value(column.type, value) do
        {content, cell_opts} ->
          Sheet.set_at(sheet, row_index, col_index, content, Keyword.merge(opts, cell_opts))

        nil ->
          sheet
      end
    end)
  end

  defp cell_value(_type, nil), do: nil
  defp cell_value(:date, %Date{} = date), do: {datetime_tuple(date, ~T[00:00:00]), yyyymmdd: true}

  defp cell_value(type, %NaiveDateTime{} = dt) when type in [:datetime, :time],
    do: {datetime_tuple(NaiveDateTime.to_date(dt), NaiveDateTime.to_time(dt)), datetime: true}

  defp cell_value(:money, value) when is_integer(value), do: {value, num_format: "#,##0"}
  defp cell_value(:decimal, value) when is_number(value), do: {value / 1, num_format: "0.00"}
  defp cell_value(:integer, value) when is_integer(value), do: {value, []}
  defp cell_value(_type, value) when is_binary(value), do: {Csv.guard_formula(value), []}
  defp cell_value(_type, value), do: {Csv.guard_formula(to_string(value)), []}

  defp datetime_tuple(%Date{} = date, %Time{} = time) do
    {{date.year, date.month, date.day}, {time.hour, time.minute, time.second}}
  end

  defp default_width(%{type: type}) when type in [:money, :integer, :decimal], do: 16
  defp default_width(%{type: type}) when type in [:date, :datetime, :time], do: 18
  defp default_width(_column), do: 22

  @doc "Huruf kolom Excel dari indeks 0 (0 -> A, 26 -> AA)."
  def column_letter(index) when is_integer(index) and index >= 0 do
    letter = <<?A + rem(index, 26)>>

    if index < 26 do
      letter
    else
      column_letter(div(index, 26) - 1) <> letter
    end
  end

  defp add_autofilters(binary, datasets) do
    {:ok, files} = :zip.unzip(binary, [:memory])

    files =
      Enum.map(files, fn {name, content} ->
        case sheet_index(to_string(name)) do
          nil ->
            {name, content}

          index ->
            case Enum.at(datasets, index - 1) do
              nil -> {name, content}
              dataset -> {name, insert_autofilter(content, dataset)}
            end
        end
      end)

    {:ok, {_name, zipped}} = :zip.create(~c"laporan.xlsx", files, [:memory])
    zipped
  end

  defp sheet_index("xl/worksheets/sheet" <> rest) do
    case Integer.parse(rest) do
      {index, ".xml"} -> index
      _ -> nil
    end
  end

  defp sheet_index(_name), do: nil

  defp insert_autofilter(xml, %Dataset{} = dataset) do
    last_column = column_letter(length(dataset.columns) - 1)
    last_row = length(dataset.rows) + 1 + if(dataset.total_row, do: 1, else: 0)
    filter = ~s(<autoFilter ref="A1:#{last_column}#{last_row}"/>)

    String.replace(xml, "</sheetData>", "</sheetData>" <> filter, global: false)
  end
end
