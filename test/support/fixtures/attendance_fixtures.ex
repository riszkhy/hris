defmodule Hris.AttendanceFixtures do
  @moduledoc "Test helpers for Hris.Attendance (FR-03/FR-04)."

  alias Hris.Attendance

  # JPEG minimal (header saja cukup untuk validasi tipe/ukuran kita;
  # konten tidak didekode server).
  def selfie_fixture(attrs \\ %{}) do
    Map.merge(
      %{binary: <<0xFF, 0xD8, 0xFF, 0xE0>> <> "selfie-test", content_type: "image/jpeg"},
      attrs
    )
  end

  @doc """
  Karyawan + penugasan shift Pagi mulai 2026-12-01.
  Mengembalikan %{employee, shift, assignment}.
  """
  def employee_with_pagi_shift(attrs \\ %{}) do
    employee = Hris.EmployeesFixtures.employee_fixture(Map.get(attrs, :employee, %{}))
    [pagi, _sore, _malam] = Hris.Scheduling.seed_production_shifts!()

    {:ok, assignment} =
      Hris.Scheduling.create_assignment(%{
        employee_id: employee.id,
        shift_id: pagi.id,
        effective_from: ~D[2026-12-01]
      })

    %{employee: employee, shift: pagi, assignment: assignment}
  end

  @doc "DateTime UTC dari waktu dinding Jakarta."
  def jakarta_utc(date, time) do
    date |> NaiveDateTime.new!(time) |> Attendance.jakarta_to_utc()
  end

  def check_in_fixture(employee, attrs \\ %{}) do
    {:ok, attendance} =
      Attendance.check_in(
        employee,
        Map.merge(
          %{
            gps_lat: -7.75,
            gps_lng: 110.37,
            selfie: selfie_fixture(),
            now: jakarta_utc(~D[2026-12-14], ~T[07:05:00])
          },
          attrs
        )
      )

    attendance
  end
end
