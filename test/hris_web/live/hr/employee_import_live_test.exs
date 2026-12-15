defmodule HrisWeb.Hr.EmployeeImportLiveTest do
  @moduledoc """
  Test halaman impor karyawan (Sprint 8): akses HR saja, alur
  unggah -> pratinjau dry-run -> konfirmasi, dan unduhan template.
  CSV di sini data uji berlabel TEST.
  """
  use HrisWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures

  alias Hris.Employees.Employee
  alias Hris.Repo

  @csv """
  employee_code,name,department,position,status,hire_date,probation_until,contract_until,supervisor_code,email
  TEST-001,Nama Uji,Produksi,Operator,tetap,2026-01-05,2026-04-05,,,
  TEST-002,Baris Rusak,Produksi,Operator,pegawai,2026-01-05,,,,
  """

  defp log_in_hr(conn) do
    hr = user_with_role_fixture("hr")
    {log_in_user(conn, hr), hr}
  end

  defp upload_csv(view, content \\ @csv) do
    upload =
      file_input(view, "#import-upload-form", :csv, [
        %{name: "karyawan-uji.csv", content: content, type: "text/csv"}
      ])

    render_upload(upload, "karyawan-uji.csv")
    view |> form("#import-upload-form") |> render_submit()
  end

  describe "akses /hr/impor-karyawan" do
    test "tanpa login diarahkan ke login", %{conn: conn} do
      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/hr/impor-karyawan")
      assert path == ~p"/users/log-in"
    end

    test "peran karyawan dan atasan ditolak server-side", %{conn: conn} do
      for role <- ["karyawan", "atasan"] do
        conn = log_in_user(conn, user_with_role_fixture(role))

        assert {:error, {:redirect, %{to: "/", flash: flash}}} =
                 live(conn, ~p"/hr/impor-karyawan")

        assert flash["error"] =~ "tidak memiliki izin"
      end
    end

    test "HR melihat halaman, instruksi CSV, dan tombol template", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      {:ok, view, html} = live(conn, ~p"/hr/impor-karyawan")

      assert html =~ "Impor Karyawan"
      assert html =~ "Save As"
      assert has_element?(view, "#download-template")
      assert has_element?(view, "#import-upload-form")
      # Link nav HR tampil untuk peran hr.
      assert has_element?(view, "a[href='/hr/impor-karyawan']")
    end
  end

  describe "unduhan template" do
    test "HR mengunduh template berisi header saja", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      conn = get(conn, ~p"/hr/impor-karyawan/template")

      assert response(conn, 200) ==
               "employee_code,name,department,position,status,hire_date," <>
                 "probation_until,contract_until,supervisor_code,email\r\n"

      assert get_resp_header(conn, "content-disposition") |> hd() =~
               "template-impor-karyawan.csv"
    end

    test "peran karyawan ditolak mengunduh template", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("karyawan"))
      conn = get(conn, ~p"/hr/impor-karyawan/template")

      assert redirected_to(conn) == "/"
    end
  end

  describe "alur unggah -> pratinjau -> impor" do
    test "pratinjau dry-run tidak menulis, konfirmasi mengimpor baris valid saja",
         %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/impor-karyawan")

      html = upload_csv(view)

      assert has_element?(view, "#import-preview")
      assert html =~ "1 baru"
      assert html =~ "1 error"
      assert has_element?(view, "#preview-row-3", "status harus")
      # Dry-run: belum ada karyawan tersimpan.
      assert Repo.aggregate(Employee, :count) == 0

      html = view |> element("#confirm-import") |> render_click()

      assert has_element?(view, "#import-result")
      assert html =~ "1 dibuat"
      assert html =~ "1 gagal"
      assert Repo.get_by!(Employee, employee_code: "TEST-001").name == "Nama Uji"
      refute Repo.get_by(Employee, employee_code: "TEST-002")
    end

    test "mode duplikat update dipilih dari pratinjau", %{conn: conn} do
      employee_fixture(%{employee_code: "TEST-001", name: "Nama Lama"})
      {conn, _hr} = log_in_hr(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/impor-karyawan")

      html = upload_csv(view)
      assert html =~ "1 duplikat"

      view
      |> form("#duplicate-mode-form", %{duplicate_mode: "update"})
      |> render_change()

      html = view |> element("#confirm-import") |> render_click()
      assert html =~ "1 diperbarui"
      assert Repo.get_by!(Employee, employee_code: "TEST-001").name == "Nama Uji"
    end

    test "file dengan header salah menampilkan error file, bukan crash", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/impor-karyawan")

      html = upload_csv(view, "kolom,salah\n1,2\n")

      assert has_element?(view, "#preview-errors")
      assert html =~ "kolom tidak dikenal"
      assert Repo.aggregate(Employee, :count) == 0
    end
  end
end
