defmodule Hris.SchedulingFixtures do
  @moduledoc "Test helpers for Hris.Scheduling (FR-02)."

  alias Hris.Scheduling

  def shift_fixture(attrs \\ %{}) do
    {:ok, shift} =
      attrs
      |> Enum.into(%{
        name: "Shift #{System.unique_integer([:positive])}",
        kind: "produksi",
        start_time: ~T[07:00:00],
        end_time: ~T[15:00:00],
        break_minutes: 60
      })
      |> Scheduling.create_shift()

    shift
  end

  def assignment_fixture(attrs \\ %{}) do
    employee = attrs[:employee] || Hris.EmployeesFixtures.employee_fixture()
    shift = attrs[:shift] || shift_fixture()

    {:ok, assignment} =
      attrs
      |> Map.drop([:employee, :shift])
      |> Enum.into(%{
        employee_id: employee.id,
        shift_id: shift.id,
        effective_from: ~D[2026-12-01]
      })
      |> Scheduling.create_assignment()

    assignment
  end
end
