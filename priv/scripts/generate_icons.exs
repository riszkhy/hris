# Generator ikon HRIS — skrip Elixir standalone, hanya stdlib.
#
# Ikon PWA/favicon tidak disimpan sebagai biner di repo (snapshot push
# GitHub hanya menerima teks), jadi digenerate dari kode ini:
#
#     elixir priv/scripts/generate_icons.exs [root_dir]
#
# Tanpa argumen, output ditulis ke priv/static/ proyek ini. Dipanggil
# otomatis oleh `mix setup` dan Dockerfile. Hasil generate di-gitignore.
#
# Desain (ruang desain 512x512): kotak hijau tua #0b3d2e sudut membulat
# radius 83, huruf H kuning #facc15, garis bawah membulat. Varian
# maskable memakai latar inset 61 supaya aman di safe zone maskable.
# Encoder PNG manual (IHDR/IDAT/IEND + :zlib + CRC32); favicon.ico
# adalah PNG 64x64 di dalam kontainer ICO.

defmodule HrisIcons.Generate do
  @green {11, 61, 46, 255}
  @yellow {250, 204, 21, 255}
  @transparent {0, 0, 0, 0}

  # Bentuk kuning: {x1, y1, x2, y2, radius} dalam ruang desain 512.
  @yellow_shapes [
    # Batang kiri dan kanan huruf H.
    {170, 154, 219, 348, 0},
    {294, 154, 343, 348, 0},
    # Palang tengah H.
    {170, 228, 343, 266, 0},
    # Garis bawah membulat.
    {153, 397, 359, 426, 14}
  ]

  @icons [
    {"priv/static/images/icons/icon-192.png", 192, :normal},
    {"priv/static/images/icons/icon-512.png", 512, :normal},
    {"priv/static/images/icons/icon-maskable-512.png", 512, :maskable},
    {"priv/static/images/icons/apple-touch-icon.png", 180, :normal}
  ]

  def main(argv) do
    root =
      case argv do
        [dir | _] -> Path.expand(dir)
        [] -> Path.expand("../..", __DIR__)
      end

    for {relative, size, variant} <- @icons do
      path = Path.join(root, relative)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, png(size, variant))
      IO.puts("generate #{relative} (#{size}x#{size})")
    end

    favicon = Path.join(root, "priv/static/favicon.ico")
    File.mkdir_p!(Path.dirname(favicon))
    File.write!(favicon, ico(64, :normal))
    IO.puts("generate priv/static/favicon.ico (64x64)")
  end

  # --- Rendering ---

  # Klasifikasi satu titik dalam ruang desain 512.
  defp classify(x, y, variant) do
    cond do
      Enum.any?(@yellow_shapes, &inside_rounded_rect?(x, y, &1)) -> @yellow
      inside_rounded_rect?(x, y, background(variant)) -> @green
      true -> @transparent
    end
  end

  defp background(:normal), do: {0, 0, 512, 512, 83}
  defp background(:maskable), do: {61, 61, 451, 451, 83}

  defp inside_rounded_rect?(x, y, {x1, y1, x2, y2, radius}) do
    cond do
      x < x1 or x >= x2 or y < y1 or y >= y2 ->
        false

      radius == 0 ->
        true

      true ->
        # Jarak ke persegi dalam (pusat lengkung sudut).
        cx = min(max(x, x1 + radius), x2 - radius)
        cy = min(max(y, y1 + radius), y2 - radius)
        dx = x - cx
        dy = y - cy
        dx * dx + dy * dy <= radius * radius
    end
  end

  # Warna satu piksel output: supersampling 4x4 hanya bila piksel
  # dilewati tepi bentuk (keempat sudutnya tidak sewarna).
  defp pixel(px, py, size, variant) do
    scale = 512 / size
    x0 = px * scale
    y0 = py * scale
    x1 = x0 + scale
    y1 = y0 + scale

    corners = [
      classify(x0, y0, variant),
      classify(x1, y0, variant),
      classify(x0, y1, variant),
      classify(x1, y1, variant)
    ]

    case Enum.uniq(corners) do
      [single] ->
        single

      _ ->
        samples =
          for sy <- 0..3, sx <- 0..3 do
            classify(x0 + (sx + 0.5) * scale / 4, y0 + (sy + 0.5) * scale / 4, variant)
          end

        average(samples)
    end
  end

  defp average(samples) do
    {r, g, b, a} =
      Enum.reduce(samples, {0, 0, 0, 0}, fn {sr, sg, sb, sa}, {r, g, b, a} ->
        {r + sr, g + sg, b + sb, a + sa}
      end)

    n = length(samples)
    {round(r / n), round(g / n), round(b / n), round(a / n)}
  end

  defp rgba_rows(size, variant) do
    for py <- 0..(size - 1) do
      row =
        for px <- 0..(size - 1), into: <<>> do
          {r, g, b, a} = pixel(px, py, size, variant)
          <<r, g, b, a>>
        end

      # Filter type 0 (None) di awal setiap scanline.
      <<0, row::binary>>
    end
  end

  # --- Encoder PNG / ICO ---

  defp png(size, variant) do
    ihdr = <<size::32, size::32, 8, 6, 0, 0, 0>>
    idat = :zlib.compress(IO.iodata_to_binary(rgba_rows(size, variant)))

    IO.iodata_to_binary([
      <<137, 80, 78, 71, 13, 10, 26, 10>>,
      chunk("IHDR", ihdr),
      chunk("IDAT", idat),
      chunk("IEND", <<>>)
    ])
  end

  defp chunk(type, data) do
    crc = :erlang.crc32(type <> data)
    <<byte_size(data)::32, type::binary, data::binary, crc::32>>
  end

  defp ico(size, variant) do
    png_data = png(size, variant)

    header = <<0::16-little, 1::16-little, 1::16-little>>

    entry =
      <<size, size, 0, 0, 1::16-little, 32::16-little, byte_size(png_data)::32-little,
        22::32-little>>

    header <> entry <> png_data
  end
end

HrisIcons.Generate.main(System.argv())
