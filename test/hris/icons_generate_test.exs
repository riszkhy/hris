defmodule Hris.IconsGenerateTest do
  @moduledoc """
  Ikon PWA/favicon digenerate dari `priv/scripts/generate_icons.exs`
  (biner tidak disimpan di repo). Test ini menjalankan skripnya
  sungguhan ke direktori sementara dan memvalidasi outputnya,
  termasuk bahwa semua ikon yang dirujuk manifest + precache
  service worker benar-benar dihasilkan.
  """
  use ExUnit.Case, async: false

  @expected %{
    "priv/static/images/icons/icon-192.png" => 192,
    "priv/static/images/icons/icon-512.png" => 512,
    "priv/static/images/icons/icon-maskable-512.png" => 512,
    "priv/static/images/icons/apple-touch-icon.png" => 180
  }

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "hris-icons-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)

    script = Path.expand("../../priv/scripts/generate_icons.exs", __DIR__)
    {output, 0} = System.cmd("elixir", [script, tmp], stderr_to_stdout: true)

    {:ok, tmp: tmp, output: output}
  end

  test "menghasilkan PNG valid dengan dimensi IHDR yang benar", %{tmp: tmp} do
    for {relative, size} <- @expected do
      path = Path.join(tmp, relative)
      assert File.exists?(path), "ikon tidak dihasilkan: #{relative}"
      assert png_dimensions(File.read!(path)) == {size, size}
    end
  end

  test "favicon.ico berisi PNG 64x64 sungguhan, bukan transparan", %{tmp: tmp} do
    ico = File.read!(Path.join(tmp, "priv/static/favicon.ico"))

    assert <<0::16-little, 1::16-little, 1::16-little, 64, 64, _::binary>> = ico
    <<_header::binary-size(22), png::binary>> = ico
    assert png_dimensions(png) == {64, 64}

    # Piksel tengah harus kuning H, bukan placeholder transparan.
    assert center_pixel(png, 64) == {250, 204, 21, 255}
  end

  test "semua ikon di manifest dan precache service worker dihasilkan", %{tmp: tmp} do
    manifest =
      "../../priv/static/pwa/manifest.webmanifest"
      |> Path.expand(__DIR__)
      |> File.read!()
      |> Jason.decode!()

    sw = File.read!(Path.expand("../../priv/static/pwa/sw.js", __DIR__))

    manifest_icons = Enum.map(manifest["icons"], & &1["src"])

    precache_icons =
      ~r{"/images/icons/[^"]+"}
      |> Regex.scan(sw)
      |> List.flatten()
      |> Enum.map(&String.trim(&1, "\""))

    for src <- Enum.uniq(manifest_icons ++ precache_icons) do
      generated = Path.join(tmp, "priv/static" <> src)
      assert File.exists?(generated), "ikon dirujuk tapi tidak dihasilkan: #{src}"
    end
  end

  # --- Helper parsing PNG minimal ---

  defp png_dimensions(
         <<137, 80, 78, 71, 13, 10, 26, 10, _len::32, "IHDR", width::32, height::32, _::binary>>
       ) do
    {width, height}
  end

  defp center_pixel(png, size) do
    raw = png |> idat() |> :zlib.uncompress()
    stride = 1 + size * 4
    offset = div(size, 2) * stride + 1 + div(size, 2) * 4
    <<_::binary-size(offset), r, g, b, a, _::binary>> = raw
    {r, g, b, a}
  end

  defp idat(<<137, 80, 78, 71, 13, 10, 26, 10, rest::binary>>), do: idat_chunks(rest, [])

  defp idat_chunks(<<len::32, type::binary-size(4), rest::binary>>, acc) do
    <<data::binary-size(len), _crc::32, tail::binary>> = rest

    if type == "IDAT" do
      idat_chunks(tail, [data | acc])
    else
      idat_chunks(tail, acc)
    end
  end

  defp idat_chunks(<<>>, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()
end
