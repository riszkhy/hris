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

  @doc "Creates a user with the given role slug for tests (Sprint 10 RBAC)."
  def user_with_role_fixture(slug) do
    Hris.Roles.seed_builtin!()
    role = Hris.Roles.get_role_by_slug!(slug)
    user = Hris.AccountsFixtures.user_fixture()

    {:ok, user} =
      user
      |> Hris.Accounts.User.role_id_changeset(%{role_id: role.id})
      |> Hris.Repo.update()

    Hris.Authorization.preload_user(user)
  end
end
