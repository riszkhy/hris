defmodule Hris.Attendance.Gps do
  @moduledoc """
  Validasi GPS check-in terhadap area pabrik (FR-03).

  Koordinat + radius pabrik masih TBD (OI-11) dan **tidak pernah**
  di-hardcode. Konfigurasi dibaca dari application config
  `:hris, :factory` (`lat`, `lng`, `radius_m`), diisi dari env
  `FACTORY_LAT` / `FACTORY_LNG` / `FACTORY_RADIUS_M` di
  `config/runtime.exs`.

  Bila belum dikonfigurasi: koordinat tetap dicatat, status
  `not_configured`, check-in diizinkan, dan UI HR menampilkan
  peringatan bahwa validasi GPS belum dikonfigurasi. Bila sudah
  dikonfigurasi: jarak haversine dihitung; di luar radius ditolak.
  """

  @earth_radius_m 6_371_000

  @doc "Konfigurasi area pabrik, atau `nil` bila belum dikonfigurasi (OI-11 TBD)."
  def factory_config do
    config = Application.get_env(:hris, :factory, [])
    lat = Keyword.get(config, :lat)
    lng = Keyword.get(config, :lng)
    radius = Keyword.get(config, :radius_m)

    if is_number(lat) and is_number(lng) and is_number(radius) and radius > 0 do
      %{lat: lat * 1.0, lng: lng * 1.0, radius_m: radius * 1.0}
    else
      nil
    end
  end

  def configured?, do: factory_config() != nil

  @doc "Jarak haversine dalam meter antara dua koordinat."
  def haversine_m(lat1, lng1, lat2, lng2) do
    d_lat = deg2rad(lat2 - lat1)
    d_lng = deg2rad(lng2 - lng1)

    a =
      :math.sin(d_lat / 2) ** 2 +
        :math.cos(deg2rad(lat1)) * :math.cos(deg2rad(lat2)) * :math.sin(d_lng / 2) ** 2

    @earth_radius_m * 2 * :math.atan2(:math.sqrt(a), :math.sqrt(1 - a))
  end

  defp deg2rad(deg), do: deg * :math.pi() / 180

  @doc """
  Validasi koordinat check-in.

  Mengembalikan `{:ok, %{gps_status, gps_valid, gps_distance_m}}` atau
  `{:error, :outside_factory_area, distance_m}`.
  """
  def validate(lat, lng) when is_number(lat) and is_number(lng) do
    case factory_config() do
      nil ->
        {:ok, %{gps_status: "not_configured", gps_valid: nil, gps_distance_m: nil}}

      %{lat: flat, lng: flng, radius_m: radius} ->
        distance = haversine_m(lat, lng, flat, flng)

        if distance <= radius do
          {:ok, %{gps_status: "valid", gps_valid: true, gps_distance_m: distance}}
        else
          {:error, :outside_factory_area, distance}
        end
    end
  end
end
