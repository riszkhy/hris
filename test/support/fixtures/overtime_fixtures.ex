defmodule Hris.OvertimeFixtures do
  @moduledoc "Test helpers for Hris.Overtime (FR-05)."

  alias Hris.Attendance
  alias Hris.EmployeesFixtures
  alias Hris.Overtime

  @doc """
  Atasan (akun peran atasan) + bawahan langsung (akun peran karyawan).
  Mengembalikan %{supervisor, supervisor_user, employee, employee_user}.
  """
  def supervisor_and_employee(attrs \\ %{}) do
    supervisor_user = EmployeesFixtures.user_with_role_fixture("atasan")

    supervisor =
      EmployeesFixtures.employee_fixture(
        Map.merge(
          %{name: "Atasan Uji", user_id: supervisor_user.id},
          Map.get(attrs, :supervisor, %{})
        )
      )

    employee_user = EmployeesFixtures.user_with_role_fixture("karyawan")

    employee =
      EmployeesFixtures.employee_fixture(
        Map.merge(
          %{name: "Bawahan Uji", user_id: employee_user.id, supervisor_id: supervisor.id},
          Map.get(attrs, :employee, %{})
        )
      )

    %{
      supervisor: supervisor,
      supervisor_user: supervisor_user,
      employee: employee,
      employee_user: employee_user
    }
  end

  @doc "User HR + data karyawannya. Mengembalikan %{hr_user, hr_employee}."
  def hr_user_and_employee(attrs \\ %{}) do
    hr_user = EmployeesFixtures.user_with_role_fixture("hr")

    hr_employee =
      EmployeesFixtures.employee_fixture(Map.merge(%{name: "HR Uji", user_id: hr_user.id}, attrs))

    %{hr_user: hr_user, hr_employee: hr_employee}
  end

  @doc "DateTime UTC dari waktu dinding Jakarta."
  def jakarta_utc(date, time) do
    date |> NaiveDateTime.new!(time) |> Attendance.jakarta_to_utc()
  end

  def valid_overtime_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      planned_start_at: jakarta_utc(~D[2026-12-15], ~T[16:00:00]),
      planned_end_at: jakarta_utc(~D[2026-12-15], ~T[18:00:00]),
      reason: "Mengejar target produksi",
      rate_mode: "per_jam",
      day_type: "biasa"
    })
  end

  def overtime_request_fixture(employee, attrs \\ %{}) do
    {:ok, request} =
      employee
      |> Overtime.create_request(valid_overtime_attributes(attrs))

    request
  end

  @doc "Catat absensi langsung (untuk panel 21 hari) pada tanggal-tanggal tertentu."
  def attendance_days_fixture(employee, dates) do
    for date <- dates do
      {:ok, attendance} =
        %Hris.Attendance.Attendance{}
        |> Hris.Attendance.Attendance.changeset(%{
          employee_id: employee.id,
          attendance_date: date,
          check_in_at: jakarta_utc(date, ~T[07:05:00]),
          check_out_at: jakarta_utc(date, ~T[15:05:00]),
          status: "tepat_waktu",
          gps_status: "not_configured"
        })
        |> Hris.Repo.insert()

      attendance
    end
  end

  @doc "Daftar tanggal 1..n pada bulan tertentu."
  def month_days(year, month, count) do
    for day <- 1..count, do: Date.new!(year, month, day)
  end
end
