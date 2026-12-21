defmodule Hris.Payroll.Workers.CutoffReminder do
  @moduledoc """
  Pengingat cut-off payroll (FR-07, SRS §8): dijalankan plugin Cron
  Oban tiap tanggal 21 pukul 08.00 Asia/Jakarta — awal jendela
  koreksi 21–25. Melaporkan run draf yang menunggu generate/koreksi/
  terbit untuk gajian tanggal 25 bulan itu.

  Sprint 12 (FR-10 P2): selain log + return, mengabari pemegang
  `payroll.manage` lewat notifikasi in-app + email, dedupe per
  tanggal gajian supaya cron terpicu ulang tidak menggandakan.
  """
  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Notifications.Events
  alias Hris.Payroll
  alias Hris.Payroll.Run
  alias Hris.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    today =
      case args["today"] do
        nil -> Attendance.jakarta_today()
        iso -> Date.from_iso8601!(iso)
      end

    period = Payroll.period_for_payday(today.year, today.month)

    draft_runs =
      Repo.all(
        from r in Run,
          where: r.status == "draft" and r.payday_date >= ^today,
          order_by: [asc: r.payday_date],
          select: r.payday_date
      )

    notified = Events.payroll_cutoff(period, draft_runs)

    Logger.info(
      "Pengingat cut-off payroll: periode #{period.period_start} s.d. #{period.period_end}, " <>
        "gajian #{period.payday_date}, run draf menunggu: #{inspect(draft_runs)}, " <>
        "notifikasi dibuat: #{notified.created}"
    )

    {:ok,
     %{
       action: "cutoff_reminder",
       period_start: Date.to_iso8601(period.period_start),
       period_end: Date.to_iso8601(period.period_end),
       payday_date: Date.to_iso8601(period.payday_date),
       draft_paydays: Enum.map(draft_runs, &Date.to_iso8601/1),
       notifications_created: notified.created,
       notifications_skipped_duplicate: notified.skipped_duplicate
     }}
  end
end
