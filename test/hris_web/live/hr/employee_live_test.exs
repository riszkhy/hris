defmodule HrisWeb.Hr.EmployeeLiveTest do
  use HrisWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures

  alias Hris.Employees

  defp log_in_hr(conn) do
    hr = user_with_role_fixture("hr")
    {log_in_user(conn, hr), hr}
  end

  describe "akses /hr/*" do
    test "tanpa login diarahkan ke login", %{conn: conn} do
      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/hr/karyawan")
      assert path == ~p"/users/log-in"
    end

    test "peran karyawan ditolak server-side", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("karyawan"))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/hr/karyawan")
      assert flash["error"] =~ "hanya untuk HR"
    end

    test "peran atasan ditolak server-side", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("atasan"))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/hr/departemen")
      assert flash["error"] =~ "hanya untuk HR"
    end
  end

  describe "HR CRUD karyawan (UAT-01)" do
    test "HR menambah calon Tetap probation, tampil di daftar dan detail", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)

      {:ok, view, _html} = live(conn, ~p"/hr/karyawan/baru")

      assert {:error, {:live_redirect, %{to: path}}} =
               view
               |> form("#employee-form",
                 employee: %{
                   name: "Calon Tetap",
                   employee_code: "EMP-UAT01",
                   status: "tetap",
                   hire_date: "2026-12-01",
                   probation_until: "2027-03-01"
                 }
               )
               |> render_submit()

      {:ok, show, html} = live(conn, path)
      assert html =~ "Calon Tetap"
      assert has_element?(show, "*", "Dalam probation")

      {:ok, index, html} = live(conn, ~p"/hr/karyawan")
      assert html =~ "Calon Tetap"
      assert has_element?(index, "#employees")
    end

    test "HR menambah Kontrak tanpa probation", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)

      {:ok, view, _html} = live(conn, ~p"/hr/karyawan/baru")

      # Ganti status ke kontrak: field probation hilang, kontrak muncul.
      html =
        view
        |> form("#employee-form", employee: %{status: "kontrak"})
        |> render_change()

      assert html =~ "Kontrak sampai"
      refute html =~ "Probation sampai"

      assert {:error, {:live_redirect, %{to: path}}} =
               view
               |> form("#employee-form",
                 employee: %{
                   name: "Karyawan Kontrak",
                   employee_code: "EMP-K01",
                   status: "kontrak",
                   hire_date: "2026-12-01",
                   contract_until: "2027-12-01"
                 }
               )
               |> render_submit()

      {:ok, _show, html} = live(conn, path)
      assert html =~ "Karyawan Kontrak"
      refute html =~ "Dalam probation"
    end

    test "edit dan hapus karyawan", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      employee = employee_fixture(%{name: "Nama Lama"})

      {:ok, view, _html} = live(conn, ~p"/hr/karyawan/#{employee}/edit")

      assert {:error, {:live_redirect, %{to: path}}} =
               view
               |> form("#employee-form", employee: %{name: "Nama Baru"})
               |> render_submit()

      {:ok, _show, html} = live(conn, path)
      assert html =~ "Nama Baru"

      {:ok, index, _html} = live(conn, ~p"/hr/karyawan")

      _html =
        index
        |> element("#employees-#{employee.id} button", "Hapus")
        |> render_click()

      refute has_element?(index, "#employees-#{employee.id}")
      assert Employees.list_employees() == []
    end

    test "pencarian dan filter status", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      employee_fixture(%{name: "Budi Santoso", status: "harian"})
      employee_fixture(%{name: "Sari Wulandari", status: "tetap"})

      {:ok, view, html} = live(conn, ~p"/hr/karyawan")
      assert html =~ "Budi Santoso"
      assert html =~ "Sari Wulandari"

      html =
        view
        |> form("#employee-filter", filter: %{search: "budi", status: "", department_id: ""})
        |> render_change()

      assert html =~ "Budi Santoso"
      refute html =~ "Sari Wulandari"

      html =
        view
        |> form("#employee-filter", filter: %{search: "", status: "tetap", department_id: ""})
        |> render_change()

      assert html =~ "Sari Wulandari"
      refute html =~ "Budi Santoso"
    end
  end

  describe "HR departemen & jabatan" do
    test "CRUD departemen dari UI", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/departemen")

      html =
        view
        |> form("#department-form", department: %{name: "Produksi"})
        |> render_submit()

      assert html =~ "Produksi"
      assert [%{name: "Produksi"}] = Employees.list_departments()
    end

    test "CRUD jabatan dari UI", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      dept = department_fixture(%{name: "Produksi"})
      {:ok, view, _html} = live(conn, ~p"/hr/jabatan")

      html =
        view
        |> form("#position-form", position: %{name: "Operator", department_id: dept.id})
        |> render_submit()

      assert html =~ "Operator"
      assert [%{name: "Operator"}] = Employees.list_positions()
    end
  end

  describe "HR penetapan peran" do
    test "HR mengubah peran user lain; peran sendiri terkunci", %{conn: conn} do
      {conn, hr} = log_in_hr(conn)
      other = user_with_role_fixture("karyawan")

      {:ok, view, html} = live(conn, ~p"/hr/peran")
      assert html =~ other.email
      assert has_element?(view, "#role-form-#{hr.id} select[disabled]")

      html =
        view
        |> form("#role-form-#{other.id}", %{})
        |> render_submit(%{"user_id" => to_string(other.id), "role" => "atasan"})

      assert html =~ "diubah menjadi atasan"
      assert Hris.Accounts.get_user!(other.id).role == "atasan"
    end

    test "mengubah peran sendiri lewat event ditolak", %{conn: conn} do
      {conn, hr} = log_in_hr(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/peran")

      html =
        render_submit(view, "change_role", %{
          "user_id" => to_string(hr.id),
          "role" => "karyawan"
        })

      assert html =~ "tidak dapat mengubah peran Anda sendiri"
      assert Hris.Accounts.get_user!(hr.id).role == "hr"
    end
  end
end
