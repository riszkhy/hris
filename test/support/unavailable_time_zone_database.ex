defmodule Hris.UnavailableTimeZoneDatabase do
  @moduledoc """
  Time zone database yang selalu gagal, mensimulasikan tzdata yang
  belum start saat release eval/bootstrap boot (crash live
  28 Des 2026: `ArgumentError :time_zone_not_found` dari
  `DateTime.add/4` di `Attendance.to_jakarta/1`).
  """

  @behaviour Calendar.TimeZoneDatabase

  @impl true
  def time_zone_period_from_utc_iso_days(_iso_days, _time_zone),
    do: {:error, :time_zone_not_found}

  @impl true
  def time_zone_periods_from_wall_datetime(_naive_datetime, _time_zone),
    do: {:error, :time_zone_not_found}
end
