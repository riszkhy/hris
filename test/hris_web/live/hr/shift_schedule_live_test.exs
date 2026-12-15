defmodule HrisWeb.Hr.ShiftScheduleLiveTest do
  use HrisWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.SchedulingFixtures

  alias Hris.Scheduling

  defp log_in_hr(conn) do
    hr = user_with_role_fixture("hr")
    {log_in_user(conn, hr), hr}
  end

  describe "akses /hr/shift dan /hr/jadwal" do
    test "tanpa login diarahkan ke login", %{conn: conn} do
      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/hr/shift")
      assert path == ~p"/users/log-in"

      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/hr/jadwal")
      assert path == ~p"/users/log-in"
    end

    test "peran karyawan dan atasan ditolak server-side", %{conn: conn} do
      conn_karyawan = log_in_user(conn, user_with_role_fixture("karyawan"))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn_karyawan, ~p"/hr/shift")
      assert flash["error"] =~ "tidak memiliki izin"

      conn_atasan = log_in_user(build_conn(), user_with_role_fixture("atasan"))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn_atasan, ~p"/hr/jadwal")
      assert flash["error"] =~ "tidak memiliki izin"
    end
  end

  describe "HR kelola shift" do
    test "seed tampil, tambah shift non-shift TBD, nonaktifkan", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      Scheduling.seed_production_shifts!()

      {:ok, view, html} = live(conn, ~p"/hr/shift")
      assert html =~ "Pagi"
      assert html =~ "07.00–15.00"
      assert html =~ "Malam"
      assert html =~ "23.00–07.00"
      assert html =~ "Menyeberang tengah malam"
      assert html =~ "7 jam"
      assert html =~ "TBD (OI-02)"

      html =
        view
        |> form("#shift-form",
          shift: %{name: "Kantor", kind: "non_shift", start_time: "", end_time: ""}
        )
        |> render_submit()

      assert html =~ "Kantor"
      assert html =~ "Jam TBD (OI-02)"

      kantor = Enum.find(Scheduling.list_shifts(), &(&1.name == "Kantor"))

      html =
        view
        |> element("#shifts-#{kantor.id} button", "Nonaktifkan")
        |> render_click()

      assert html =~ "dinonaktifkan"
      refute Scheduling.get_shift!(kantor.id).active
    end

    test "shift produksi tanpa jam ditolak form", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/shift")

      html =
        view
        |> form("#shift-form", shift: %{name: "Tanpa Jam", kind: "produksi"})
        |> render_submit()

      assert html =~ "wajib untuk shift produksi"
      assert Scheduling.list_shifts() == []
    end
  end

  describe "HR kelola jadwal" do
    test "peringatan belum ada shift, buat penugasan, tumpang tindih ditolak", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      employee = employee_fixture(%{name: "Karyawan Jadwal"})
      [pagi | _] = Scheduling.seed_production_shifts!()
      today = Date.utc_today()

      {:ok, view, html} = live(conn, ~p"/hr/jadwal")
      assert has_element?(view, "#without-shift-warning")
      assert html =~ "Karyawan Jadwal"
      assert html =~ "Belum ada shift"

      html =
        view
        |> form("#assignment-form",
          shift_assignment: %{
            employee_id: employee.id,
            shift_id: pagi.id,
            effective_from: Date.to_iso8601(today),
            effective_until: "",
            replace: "false"
          }
        )
        |> render_submit()

      assert html =~ "disimpan"
      assert html =~ "Berjalan"
      refute has_element?(view, "#without-shift-warning")
      assert has_element?(view, "#assignments")

      # Penugasan kedua yang tumpang tindih ditolak dengan pesan jelas.
      html =
        view
        |> form("#assignment-form",
          shift_assignment: %{
            employee_id: employee.id,
            shift_id: pagi.id,
            effective_from: Date.to_iso8601(Date.add(today, 7)),
            effective_until: "",
            replace: "false"
          }
        )
        |> render_submit()

      assert html =~ "tumpang tindih"
      assert length(Scheduling.list_assignments_for_employee(employee.id)) == 1
    end

    test "ganti shift menutup penugasan lama dan riwayat tampil", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      employee = employee_fixture(%{name: "Karyawan Ganti"})
      [pagi, sore, _malam] = Scheduling.seed_production_shifts!()
      today = Date.utc_today()
      from = Date.add(today, -30)

      {:ok, old} =
        Scheduling.create_assignment(%{
          employee_id: employee.id,
          shift_id: pagi.id,
          effective_from: from
        })

      {:ok, view, _html} = live(conn, ~p"/hr/jadwal")

      html =
        view
        |> form("#assignment-form",
          shift_assignment: %{
            employee_id: employee.id,
            shift_id: sore.id,
            effective_from: Date.to_iso8601(Date.add(today, 1)),
            effective_until: "",
            replace: "true"
          }
        )
        |> render_submit()

      assert html =~ "disimpan"
      assert Scheduling.get_assignment!(old.id).effective_until == today
      assert length(Scheduling.list_assignments_for_employee(employee.id)) == 2
      # Penugasan baru mulai besok: status Mendatang; hari ini karyawan
      # masih tercakup penugasan lama yang ditutup per hari ini.
      assert html =~ "Mendatang"
    end

    test "tutup penugasan lewat UI", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      employee = employee_fixture()
      assignment = assignment_fixture(%{employee: employee, effective_from: Date.utc_today()})

      {:ok, view, _html} = live(conn, ~p"/hr/jadwal")

      html =
        view
        |> element("#assignments-#{assignment.id} button", "Tutup")
        |> render_click()

      assert html =~ "Tutup penugasan"

      until = Date.add(Date.utc_today(), 14)

      html =
        view
        |> form("#close-form", close: %{until_date: Date.to_iso8601(until)})
        |> render_submit()

      assert html =~ "ditutup"
      assert Scheduling.get_assignment!(assignment.id).effective_until == until
    end

    test "pencarian dan filter jadwal", %{conn: conn} do
      {conn, _hr} = log_in_hr(conn)
      dept = department_fixture()
      employee = employee_fixture(%{name: "Filter Jadwal", department_id: dept.id})
      other = employee_fixture(%{name: "Orang Lain"})
      shift = shift_fixture()

      _a =
        assignment_fixture(%{employee: employee, shift: shift, effective_from: Date.utc_today()})

      _b = assignment_fixture(%{employee: other, shift: shift, effective_from: Date.utc_today()})

      {:ok, view, html} = live(conn, ~p"/hr/jadwal")
      assert html =~ "Filter Jadwal"
      assert html =~ "Orang Lain"

      html =
        view
        |> form("#schedule-filter",
          filter: %{search: "Filter Jadwal", department_id: dept.id, shift_id: shift.id}
        )
        |> render_change()

      assert html =~ "Filter Jadwal"
      # Nama lain masih ada di pilihan dropdown karyawan; yang difilter tabelnya.
      table_html = view |> element("#assignments") |> render()
      assert table_html =~ "Filter Jadwal"
      refute table_html =~ "Orang Lain"
    end
  end

  describe "Shift Saya" do
    test "tanpa login diarahkan ke login", %{conn: conn} do
      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/shift-saya")
      assert path == ~p"/users/log-in"
    end

    test "karyawan melihat shiftnya sendiri, bukan orang lain", %{conn: conn} do
      user = user_with_role_fixture("karyawan")
      employee = employee_fixture(%{name: "Pemilik Jadwal", user_id: user.id})
      colleague = employee_fixture(%{name: "Rekan Kerja"})
      [pagi, _sore, malam] = Scheduling.seed_production_shifts!()
      today = Date.utc_today()

      {:ok, _mine} =
        Scheduling.create_assignment(%{
          employee_id: employee.id,
          shift_id: pagi.id,
          effective_from: today
        })

      {:ok, _theirs} =
        Scheduling.create_assignment(%{
          employee_id: colleague.id,
          shift_id: malam.id,
          effective_from: today
        })

      conn = log_in_user(conn, user)
      {:ok, view, html} = live(conn, ~p"/shift-saya")

      assert has_element?(view, "#current-shift")
      assert html =~ "Pemilik Jadwal"
      assert html =~ "Pagi"
      assert html =~ "07.00–15.00"
      refute html =~ "Rekan Kerja"
      refute html =~ "Malam"
    end

    test "karyawan tanpa penugasan melihat Belum ada shift", %{conn: conn} do
      user = user_with_role_fixture("karyawan")
      _employee = employee_fixture(%{user_id: user.id})

      conn = log_in_user(conn, user)
      {:ok, view, html} = live(conn, ~p"/shift-saya")

      assert has_element?(view, "#no-active-shift")
      assert html =~ "Belum ada shift"
      assert html =~ "TBD (OI-02)"
    end

    test "akun belum terhubung ke data karyawan melihat pesan jelas", %{conn: conn} do
      user = user_with_role_fixture("karyawan")
      _someone_else = employee_fixture(%{name: "Bukan Saya"})
      shift = shift_fixture()
      _assignment = assignment_fixture(%{shift: shift, effective_from: Date.utc_today()})

      conn = log_in_user(conn, user)
      {:ok, view, html} = live(conn, ~p"/shift-saya")

      assert has_element?(view, "#no-employee-record")
      assert html =~ "belum terhubung ke data karyawan"
      refute html =~ "Bukan Saya"
    end
  end
end
