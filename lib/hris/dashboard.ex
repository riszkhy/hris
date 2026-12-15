defmodule Hris.Dashboard do
  @moduledoc """
  Ringkasan KPI dashboard HR (Sprint 9, porting design prototipe
  v0.3). Murni baca data asli — tidak ada angka demo dan tidak ada
  aturan bisnis baru: hadir/terlambat memakai `attendance_date`
  hari ini Asia/Jakarta, antrean memakai status tahap HR yang sama
  dengan halaman antrean masing-masing, panel Harian 21 memakai
  `Hris.Overtime.daily_monitoring/1` yang sudah ada.
  """

  import Ecto.Query, warn: false

  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Attendance.Correction
  alias Hris.Employees.Employee
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Overtime
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Repo

  @doc """
  KPI dashboard untuk `today` (tanggal Jakarta, default hari ini).

  Mengembalikan map: `:active_employees`, `:present_today`,
  `:late_today`, `:pending_overtime`, `:pending_leave`,
  `:pending_corrections`, `:pending_total`, `:daily_approaching`
  (mendekati batas 21 hari), `:daily_over` (melewati batas /
  risiko konversi PKWTT), dan `:today`.
  """
  def summary(today \\ Attendance.jakarta_today()) do
    pending_overtime = count_where(OvertimeRequest, status: "menunggu_hr")
    pending_leave = count_where(LeaveRequest, status: "menunggu_hr")
    pending_corrections = count_where(Correction, status: "diajukan")

    daily = Overtime.daily_monitoring(today)

    %{
      today: today,
      active_employees: Repo.aggregate(from(e in Employee, where: e.active == true), :count),
      present_today:
        Repo.aggregate(
          from(a in AttendanceRecord, where: a.attendance_date == ^today),
          :count
        ),
      late_today:
        Repo.aggregate(
          from(a in AttendanceRecord,
            where: a.attendance_date == ^today and a.status == "terlambat"
          ),
          :count
        ),
      pending_overtime: pending_overtime,
      pending_leave: pending_leave,
      pending_corrections: pending_corrections,
      pending_total: pending_overtime + pending_leave + pending_corrections,
      daily_approaching: Enum.count(daily, &(&1.level == :approaching)),
      daily_over: Enum.count(daily, &(&1.level in [:over, :conversion_risk]))
    }
  end

  defp count_where(schema, status: status) do
    Repo.aggregate(from(r in schema, where: r.status == ^status), :count)
  end
end
