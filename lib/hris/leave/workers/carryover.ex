defmodule Hris.Leave.Workers.Carryover do
  @moduledoc """
  Job Oban saldo cuti (FR-06): rollover awal tahun dan kedaluwarsa
  bawaan awal Juli.

  Dijadwalkan plugin Cron Oban (lihat `config/config.exs`, zona
  waktu Asia/Jakarta): 1 Januari 01.00 `rollover` membuat baris
  saldo tahun baru (jatah 12 + carryover maks 12 dari sisa jatah
  tahun berjalan sebelumnya), 1 Juli 01.00 `expire` melaporkan
  bawaan yang hangus lewat 30 Juni. Kedaluwarsa sendiri ditegakkan
  dari tanggal di hitungan saldo `Hris.Leave`, jadi job yang telat
  jalan tidak membuat bawaan hangus bisa dipakai lagi.
  """
  use Oban.Worker, queue: :default, max_attempts: 3

  alias Hris.Attendance
  alias Hris.Leave

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"action" => "rollover"} = args}) do
    year = args["year"] || Attendance.jakarta_today().year
    created = Leave.rollover_year(year)
    {:ok, %{action: "rollover", year: year, created: created}}
  end

  def perform(%Oban.Job{args: %{"action" => "expire"} = args}) do
    today =
      case args["today"] do
        nil -> Attendance.jakarta_today()
        iso -> Date.from_iso8601!(iso)
      end

    result = Leave.expire_carryover(today)
    {:ok, Map.merge(%{action: "expire"}, result)}
  end
end
