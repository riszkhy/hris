defmodule Hris.Reports.Pdf do
  @moduledoc """
  Formatter PDF laporan (Sprint 11) lewat library `pdf` murni
  Elixir: A4 portrait/landscape per laporan, kepala berisi judul,
  ringkasan filter, waktu unduh (WIB) dan pengunduh; baris judul
  tabel diulang tiap halaman; nomor halaman "Halaman X dari Y"
  (render dua pass: pass pertama menghitung halaman); catatan
  laporan di kaki halaman pertama dataset terkait.

  Font bawaan Helvetica (WinAnsi): karakter di luar Latin-1 diganti
  aman (`—` menjadi `-`, lainnya `?`) supaya nama/alasan berkarakter
  non-ASCII tidak membuat formatter gagal.
  """

  alias Hris.Payroll
  alias Hris.Reports.Dataset

  @margin 36
  @footer_y 24

  @doc """
  Render daftar dataset menjadi binary PDF.

  Opsi: `:title`, `:orientation` (`:portrait`/`:landscape`),
  `:filter_summary` (teks), `:downloaded_at` (NaiveDateTime Jakarta),
  `:actor` (email pengunduh), `:note` (catatan kaki laporan).
  """
  def render(datasets, opts) when is_list(datasets) do
    {_binary, page_count} = build(datasets, opts, nil)
    {binary, _page_count} = build(datasets, opts, page_count)
    binary
  end

  defp build(datasets, opts, total_pages) do
    orientation = Keyword.get(opts, :orientation, :portrait)
    size = if orientation == :landscape, do: {:a4, :landscape}, else: :a4
    {page_width, page_height} = page_size(orientation)

    Pdf.build([size: size, compress: true], fn pdf ->
      state = %{
        page: 1,
        total_pages: total_pages,
        size: size,
        width: page_width,
        height: page_height
      }

      {pdf, state} =
        datasets
        |> Enum.with_index()
        |> Enum.reduce({pdf, state}, fn {dataset, index}, {pdf, state} ->
          {pdf, state} =
            if index == 0 do
              {pdf, state}
            else
              {Pdf.add_page(pdf, size), %{state | page: state.page + 1}}
            end

          render_dataset(pdf, state, dataset, opts, index == 0)
        end)

      {Pdf.export(pdf), state.page}
    end)
  end

  defp page_size(:landscape), do: {842, 595}
  defp page_size(_portrait), do: {595, 842}

  defp render_dataset(pdf, state, %Dataset{} = dataset, opts, first?) do
    top = state.height - @margin

    pdf =
      pdf
      |> Pdf.set_font("Helvetica", 14)
      |> Pdf.text_at({@margin, top}, sanitize(Keyword.fetch!(opts, :title)))

    header_lines =
      [
        if(first?, do: Keyword.get(opts, :filter_summary)),
        "Diunduh: #{format_datetime_id(Keyword.fetch!(opts, :downloaded_at))} WIB oleh #{Keyword.fetch!(opts, :actor)}",
        dataset.sheet_name
      ]
      |> Enum.reject(&(&1 in [nil, ""]))

    pdf =
      header_lines
      |> Enum.with_index()
      |> Enum.reduce(pdf, fn {line, index}, pdf ->
        pdf
        |> Pdf.set_font("Helvetica", 9)
        |> Pdf.text_at({@margin, top - 18 - index * 13}, sanitize(line))
      end)

    table_top = top - 18 - length(header_lines) * 13 - 8
    table_height = table_top - (@footer_y + 18)
    columns = pdf_columns(dataset)
    rows = pdf_rows(dataset, columns)

    table =
      Pdf.Table.new(rows,
        repeat_header: 1,
        font_size: font_size(length(columns)),
        padding: 3,
        border: 0.5,
        columns: column_widths(columns, state.width - @margin * 2),
        encoding_replacement_character: "?"
      )

    {pdf, state} = render_table_pages(pdf, state, table, table_top, table_height)
    pdf = footer(pdf, state, opts, first?)
    {pdf, state}
  end

  defp render_table_pages(pdf, state, table, table_top, table_height) do
    case Pdf.render_table(
           pdf,
           {@margin, table_top},
           {state.width - @margin * 2, table_height},
           table
         ) do
      {pdf, :complete} ->
        {pdf, state}

      {pdf, {:continue, rest}} ->
        pdf = footer(pdf, state, [], false)
        state = %{state | page: state.page + 1}
        pdf = pdf |> Pdf.add_page(state.size) |> Pdf.set_font("Helvetica", 9)
        full_top = state.height - @margin
        render_table_pages(pdf, state, rest, full_top, full_top - (@footer_y + 18))
    end
  end

  defp footer(pdf, state, opts, first?) do
    total = state.total_pages || "-"

    pdf =
      pdf
      |> Pdf.set_font("Helvetica", 8)
      |> Pdf.text_at({@margin, @footer_y}, "Halaman #{state.page} dari #{total}")

    case first? && Keyword.get(opts, :note) do
      note when is_binary(note) and note != "" ->
        pdf
        |> Pdf.set_font("Helvetica", 8)
        |> Pdf.text_at({@margin + 110, @footer_y}, sanitize(note))

      _ ->
        pdf
    end
  end

  # Kolom PDF: subset indeks `pdf_columns` bila ditetapkan (laporan
  # ringkas), selain itu semua kolom.
  defp pdf_columns(%Dataset{pdf_columns: nil, columns: columns}), do: columns

  defp pdf_columns(%Dataset{pdf_columns: indexes, columns: columns}),
    do: Enum.map(indexes, &Enum.at(columns, &1))

  defp pdf_rows(%Dataset{} = dataset, columns) do
    indexes =
      case dataset.pdf_columns do
        nil -> Enum.to_list(0..(length(dataset.columns) - 1))
        indexes -> indexes
      end

    header = Enum.map(columns, &sanitize(&1.label))

    body =
      Enum.map(dataset.rows, fn row ->
        indexes
        |> Enum.map(&Enum.at(row, &1))
        |> Enum.zip(columns)
        |> Enum.map(fn {value, column} -> cell(column.type, value) end)
      end)

    total =
      case dataset.total_row do
        nil ->
          []

        total_row ->
          [
            indexes
            |> Enum.map(&Enum.at(total_row, &1))
            |> Enum.zip(columns)
            |> Enum.map(fn {value, column} -> cell(column.type, value) end)
          ]
      end

    [header] ++ body ++ total
  end

  defp cell(_type, nil), do: ""
  defp cell(:date, %Date{} = date), do: format_date_id(date)
  defp cell(:datetime, %NaiveDateTime{} = dt), do: format_datetime_id(dt)
  defp cell(:time, %NaiveDateTime{} = dt), do: format_time(dt)
  defp cell(:money, value) when is_integer(value), do: Payroll.format_rupiah(value)

  defp cell(:decimal, value) when is_number(value),
    do: :erlang.float_to_binary(value / 1, decimals: 2)

  defp cell(:integer, value) when is_integer(value), do: Integer.to_string(value)
  defp cell(_type, value), do: sanitize(to_string(value))

  defp font_size(column_count) when column_count <= 8, do: 8
  defp font_size(column_count) when column_count <= 12, do: 7
  defp font_size(_column_count), do: 6

  defp column_widths(columns, available) do
    weights = Enum.map(columns, &(&1.width || default_weight(&1.type)))
    total = Enum.sum(weights)

    Enum.map(weights, fn weight ->
      Pdf.Table.Column.new(width: available * weight / total)
    end)
  end

  defp default_weight(type) when type in [:money, :integer, :decimal], do: 14
  defp default_weight(type) when type in [:date, :datetime, :time], do: 16
  defp default_weight(_type), do: 20

  defp format_date_id(%Date{} = date) do
    "#{pad(date.day)}/#{pad(date.month)}/#{date.year}"
  end

  defp format_datetime_id(%NaiveDateTime{} = dt) do
    "#{format_date_id(NaiveDateTime.to_date(dt))} #{format_time(dt)}"
  end

  defp format_time(%NaiveDateTime{} = dt), do: "#{pad(dt.hour)}:#{pad(dt.minute)}"

  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")

  @doc "Ganti karakter di luar WinAnsi/Latin-1 dengan pengganti aman."
  def sanitize(text) when is_binary(text) do
    text
    |> String.replace(["—", "–"], "-")
    |> String.replace(["“", "”"], "\"")
    |> String.replace(["‘", "’"], "'")
    |> String.replace("…", "...")
    |> String.codepoints()
    |> Enum.map(fn
      <<codepoint::utf8>> when codepoint <= 255 -> <<codepoint::utf8>>
      _other -> "?"
    end)
    |> Enum.join()
  end
end
