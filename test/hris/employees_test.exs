defmodule Hris.EmployeesTest do
  use Hris.DataCase

  alias Hris.Employees
  alias Hris.Employees.Employee

  import Hris.EmployeesFixtures

  describe "departments" do
    test "create/list/update/delete, name unique" do
      assert {:ok, dept} = Employees.create_department(%{name: "Produksi"})
      assert Employees.list_departments() |> Enum.map(& &1.name) == ["Produksi"]
      assert {:error, changeset} = Employees.create_department(%{name: "Produksi"})
      assert %{name: ["has already been taken"]} = errors_on(changeset)

      assert {:ok, dept} = Employees.update_department(dept, %{name: "Produksi A"})
      assert dept.name == "Produksi A"
      assert {:ok, _} = Employees.delete_department(dept)
      assert Employees.list_departments() == []
    end

    test "name required" do
      assert {:error, changeset} = Employees.create_department(%{})
      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "positions" do
    test "create with department, list preloads department" do
      dept = department_fixture()
      assert {:ok, pos} = Employees.create_position(%{name: "Operator", department_id: dept.id})
      assert [%{name: "Operator", department: %{id: dept_id}}] = Employees.list_positions()
      assert dept_id == dept.id
      assert {:ok, _} = Employees.delete_position(pos)
    end
  end

  describe "employees" do
    test "UAT-01: calon Tetap dengan probation 3 bulan tampil; Kontrak tanpa probation" do
      assert {:ok, calon} =
               Employees.create_employee(
                 valid_employee_attributes(%{
                   name: "Calon Tetap",
                   status: "tetap",
                   hire_date: ~D[2026-12-01],
                   probation_until: ~D[2027-03-01]
                 })
               )

      assert Employee.in_probation?(calon, ~D[2026-12-14])
      refute Employee.in_probation?(calon, ~D[2027-03-02])

      assert {:ok, kontrak} =
               Employees.create_employee(
                 valid_employee_attributes(%{
                   name: "Karyawan Kontrak",
                   status: "kontrak",
                   contract_until: ~D[2027-12-01]
                 })
               )

      assert kontrak.probation_until == nil
      refute Employee.in_probation?(kontrak)

      names = Employees.list_employees() |> Enum.map(& &1.name)
      assert "Calon Tetap" in names
      assert "Karyawan Kontrak" in names
    end

    test "probation hanya untuk tetap" do
      for status <- ["kontrak", "harian"] do
        assert {:error, changeset} =
                 Employees.create_employee(
                   valid_employee_attributes(%{status: status, probation_until: ~D[2027-03-01]})
                 )

        assert %{probation_until: [_]} = errors_on(changeset)
      end
    end

    test "contract_until hanya untuk kontrak" do
      for status <- ["tetap", "harian"] do
        assert {:error, changeset} =
                 Employees.create_employee(
                   valid_employee_attributes(%{status: status, contract_until: ~D[2027-12-01]})
                 )

        assert %{contract_until: [_]} = errors_on(changeset)
      end
    end

    test "status harus tetap/kontrak/harian" do
      assert {:error, changeset} =
               Employees.create_employee(valid_employee_attributes(%{status: "magang"}))

      assert %{status: ["is invalid"]} = errors_on(changeset)
    end

    test "employee_code unik" do
      employee = employee_fixture()

      assert {:error, changeset} =
               Employees.create_employee(
                 valid_employee_attributes(%{employee_code: employee.employee_code})
               )

      assert %{employee_code: ["has already been taken"]} = errors_on(changeset)
    end

    test "atasan tidak boleh diri sendiri" do
      employee = employee_fixture()

      assert {:error, changeset} =
               Employees.update_employee(employee, %{supervisor_id: employee.id})

      assert %{supervisor_id: [_]} = errors_on(changeset)
    end

    test "atasan langsung tersimpan dan ter-preload" do
      supervisor = employee_fixture(%{name: "Atasan"})
      employee = employee_fixture(%{supervisor_id: supervisor.id})
      assert Employees.get_employee!(employee.id).supervisor.name == "Atasan"
    end

    test "search dan filter status/departemen" do
      dept = department_fixture()
      employee_fixture(%{name: "Budi Santoso", status: "harian", department_id: dept.id})
      employee_fixture(%{name: "Sari Wulandari", status: "tetap"})

      assert [%{name: "Budi Santoso"}] = Employees.list_employees(search: "budi")
      assert [%{name: "Sari Wulandari"}] = Employees.list_employees(status: "tetap")
      assert [%{name: "Budi Santoso"}] = Employees.list_employees(department_id: dept.id)
      assert Employees.list_employees(search: "tidak-ada") == []
    end

    test "satu akun login hanya untuk satu karyawan" do
      user = Hris.AccountsFixtures.user_fixture()
      employee_fixture(%{user_id: user.id})

      assert {:error, changeset} =
               Employees.create_employee(valid_employee_attributes(%{user_id: user.id}))

      assert %{user_id: ["has already been taken"]} = errors_on(changeset)
    end
  end

  describe "role assignment (Setting System Admin)" do
    test "System Admin mengubah role user lain; HR tidak bisa; role sendiri terkunci" do
      admin = user_with_role_fixture("system_admin")
      hr = user_with_role_fixture("hr")
      other = user_with_role_fixture("karyawan")
      atasan = Hris.Roles.get_role_by_slug!("atasan")

      assert {:error, :unauthorized} =
               Hris.Setting.change_user_role(hr, other, atasan.id)

      assert {:ok, updated} = Hris.Setting.change_user_role(admin, other, atasan.id)
      assert updated.role.slug == "atasan"

      assert {:error, :cannot_change_own_role} =
               Hris.Setting.change_user_role(admin, admin, atasan.id)
    end
  end
end
