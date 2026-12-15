defmodule Hris.EmployeesFixtures do
  @moduledoc "Test helpers for Hris.Employees (FR-01)."

  alias Hris.Employees

  def unique_department_name, do: "Departemen #{System.unique_integer([:positive])}"
  def unique_employee_code, do: "EMP-#{System.unique_integer([:positive])}"

  def department_fixture(attrs \\ %{}) do
    {:ok, department} =
      attrs
      |> Enum.into(%{name: unique_department_name()})
      |> Employees.create_department()

    department
  end

  def position_fixture(attrs \\ %{}) do
    {:ok, position} =
      attrs
      |> Enum.into(%{name: "Jabatan #{System.unique_integer([:positive])}"})
      |> Employees.create_position()

    position
  end

  def valid_employee_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      name: "Karyawan #{System.unique_integer([:positive])}",
      employee_code: unique_employee_code(),
      status: "tetap",
      hire_date: ~D[2026-12-01]
    })
  end

  def employee_fixture(attrs \\ %{}) do
    {:ok, employee} =
      attrs
      |> valid_employee_attributes()
      |> Employees.create_employee()

    employee
  end

  @doc "Creates a user with the given role (hr/atasan/karyawan) for tests."
  def user_with_role_fixture(role) do
    user = Hris.AccountsFixtures.user_fixture()
    {:ok, user} = Hris.Repo.update(Hris.Accounts.User.role_changeset(user, %{"role" => role}))
    user
  end
end
