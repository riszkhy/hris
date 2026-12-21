defmodule HrisWeb.AttendanceLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.AttendanceFixtures
  import Hris.EmployeesFixtures

  alias Hris.Attendance

  setup do
    previous = Application.get_env(:hris, :factory)
    Application.put_env(:hris, :factory, lat: nil, lng: nil, radius_m: nil)
    on_exit(fn -> Application.put_env(:hris, :factory, previous) end)
    :ok
  end

  # Karyawan terhubung akun login + shift Pagi mencakup hari ini.
  defp employee_user_with_shift_today(name) do
    user = user_with_role_fixture("karyawan")
    employee = employee_fixture(%{name: name, user_id: user.id})
    [pagi, _sore, _malam] = Hris.Scheduling.seed_production_shifts!()
    today = Attendance.jakarta_today()

    {:ok, _assignment} =
      Hris.Scheduling.create_assignment(%{
        employee_id: employee.id,
        shift_id: pagi.id,
        # Harus mencakup tanggal check_in_fixture (2026-12-14) dan hari ini;
        # Date.add(today, -1) saja gagal setelah 15 Des 2026.
        effective_from: Enum.min([Date.add(today, -1), ~D[2026-12-01]], Date)
      })

    {user, employee}
  end

  # Pagar pengaman penyimpanan: paksa keadaan produksi + adapter tertentu.
  defp with_storage(storage) do
    previous_storage = Application.get_env(:hris, :selfie_storage)
    previous_env = Application.get_env(:hris, :env)
    Application.put_env(:hris, :selfie_storage, storage)
    Application.put_env(:hris, :env, :prod)

    on_exit(fn ->
      Application.put_env(:hris, :selfie_storage, previous_storage)
      Application.put_env(:hris, :env, previous_env)
    end)
  end

  describe "akses" do
    test "tanpa login diarahkan ke login untuk Absensi Saya dan rekap HR", %{conn: conn} do
      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/absensi-saya")
      assert path == ~p"/users/log-in"

      assert {:error, {:redirect, %{to: path}}} = live(conn, ~p"/hr/absensi")
      assert path == ~p"/users/log-in"
    end

    test "karyawan dan atasan ditolak dari rekap HR server-side", %{conn: conn} do
      conn_karyawan = log_in_user(conn, user_with_role_fixture("karyawan"))

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn_karyawan, ~p"/hr/absensi")

      assert flash["error"] =~ "tidak memiliki izin"

      conn_atasan = log_in_user(build_conn(), user_with_role_fixture("atasan"))

      assert {:error, {:redirect, %{to: "/", flash: _}}} = live(conn_atasan, ~p"/hr/absensi")
    end

    test "akun belum terhubung karyawan melihat pesan jelas", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("karyawan"))
      {:ok, view, _html} = live(conn, ~p"/absensi-saya")
      assert has_element?(view, "#no-employee-record")
    end
  end

  describe "Absensi Saya (FR-03, UAT-02)" do
    test "check-in dengan GPS simulasi + selfie, lalu check-out", %{conn: conn} do
      {user, employee} = employee_user_with_shift_today("Karyawan Absen")
      conn = log_in_user(conn, user)

      {:ok, view, html} = live(conn, ~p"/absensi-saya")
      assert html =~ "Belum Check-in"
      assert has_element?(view, "#check-in-form")
      assert has_element?(view, "#gps-not-configured-note")

      # Simulasi Geolocation API browser.
      html = render_hook(view, "gps", %{"lat" => -7.75, "lng" => 110.37, "accuracy_m" => 8})
      assert html =~ "Lokasi terbaca"

      selfie =
        file_input(view, "#check-in-form", :selfie, [
          %{name: "selfie.jpg", content: "isi-selfie-test", type: "image/jpeg"}
        ])

      assert render_upload(selfie, "selfie.jpg") =~ "selfie.jpg"

      html = view |> form("#check-in-form") |> render_submit()
      assert html =~ "Check-in tercatat"
      assert html =~ "Sudah Check-in"
      assert has_element?(view, "#check-out-button")

      [attendance] = Attendance.list_for_employee(employee.id)
      assert attendance.gps_status == "not_configured"
      assert attendance.selfie_key != nil
      assert attendance.check_out_at == nil

      html = view |> element("#check-out-button") |> render_click()
      assert html =~ "Check-out tercatat"
      assert html =~ "Sudah Check-out"

      [closed] = Attendance.list_for_employee(employee.id)
      assert closed.check_out_at != nil
    end

    test "check-in tanpa GPS ditolak dengan pesan jelas", %{conn: conn} do
      {user, employee} = employee_user_with_shift_today("Karyawan Tanpa GPS")
      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/absensi-saya")

      selfie =
        file_input(view, "#check-in-form", :selfie, [
          %{name: "selfie.jpg", content: "isi-selfie-test", type: "image/jpeg"}
        ])

      render_upload(selfie, "selfie.jpg")
      html = view |> form("#check-in-form") |> render_submit()

      assert html =~ "Lokasi GPS belum terbaca"
      assert Attendance.list_for_employee(employee.id) == []
    end

    test "karyawan hanya melihat riwayat absensinya sendiri (UAT-09)", %{conn: conn} do
      {user, employee} = employee_user_with_shift_today("Karyawan Sendiri")
      _mine = check_in_fixture(employee)

      %{employee: other} = employee_with_pagi_shift(%{employee: %{name: "Karyawan Lain"}})
      _theirs = check_in_fixture(other)

      conn = log_in_user(conn, user)
      {:ok, _view, html} = live(conn, ~p"/absensi-saya")

      assert html =~ "Karyawan Sendiri"
      refute html =~ "Karyawan Lain"
    end

    test "ajukan koreksi dari Absensi Saya masuk antrean HR (FR-04)", %{conn: conn} do
      {user, employee} = employee_user_with_shift_today("Karyawan Koreksi")
      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/absensi-saya")

      html =
        view
        |> form("#correction-form",
          correction: %{
            attendance_date: "2026-12-14",
            check_in_time: "07:08",
            check_out_time: "15:02",
            reason: "Lupa check-in"
          }
        )
        |> render_submit()

      assert html =~ "menunggu persetujuan HR"
      assert html =~ "Menunggu HR"
      assert [correction] = Attendance.list_corrections_for_employee(employee.id)
      assert correction.requested_check_in_at == jakarta_utc(~D[2026-12-14], ~T[07:08:00])
      assert [pending] = Attendance.list_pending_corrections()
      assert pending.id == correction.id
    end
  end

  describe "Rekap HR + koreksi (FR-03/FR-04, UAT-07)" do
    test "HR melihat rekap, peringatan GPS belum dikonfigurasi, dan selfie", %{conn: conn} do
      %{employee: employee} = employee_with_pagi_shift(%{employee: %{name: "Karyawan Rekap"}})
      attendance = check_in_fixture(employee)

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, html} = live(conn, ~p"/hr/absensi")

      assert has_element?(view, "#gps-not-configured-warning")
      assert html =~ "OI-11"

      html =
        view
        |> form("#recap-filter",
          filter: %{
            date_from: "2026-12-14",
            date_to: "2026-12-14",
            search: "",
            department_id: "",
            status: ""
          }
        )
        |> render_change()

      assert html =~ "Karyawan Rekap"
      assert html =~ "Tepat Waktu"
      assert has_element?(view, "#selfie-link-#{attendance.id}")
      # Kartu mobile rekap + link selfie suffix -mobile.
      assert has_element?(view, "#attendance-mobile-#{attendance.id}")
      assert has_element?(view, "#selfie-link-mobile-#{attendance.id}")
    end

    test "produksi adapter lokal: banner penyimpanan tampil di rekap HR", %{conn: conn} do
      with_storage(adapter: Hris.Attendance.Storage.Local)
      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, html} = live(conn, ~p"/hr/absensi")
      assert has_element?(view, "#storage-not-configured-warning")
      assert html =~ "bisa"
      assert html =~ "hilang saat deploy/restart"
    end

    test "produksi S3 terkonfigurasi: banner penyimpanan tidak tampil", %{conn: conn} do
      with_storage(
        adapter: Hris.Attendance.Storage.S3,
        s3_endpoint: "https://is3.example.id",
        s3_bucket: "hris-selfie",
        s3_access_key_id: "AKIDEXAMPLE",
        s3_secret_access_key: "secret-example",
        s3_region: "id-jkt-1",
        s3_addressing_style: "path"
      )

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, _html} = live(conn, ~p"/hr/absensi")
      refute has_element?(view, "#storage-not-configured-warning")
    end

    test "produksi adapter lokal: catatan penyimpanan tampil di Absensi Saya", %{conn: conn} do
      with_storage(adapter: Hris.Attendance.Storage.Local)
      {user, _employee} = employee_user_with_shift_today("Karyawan Banner Storage")
      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/absensi-saya")
      assert has_element?(view, "#storage-not-configured-note")
    end

    test "HR menyetujui koreksi dari antrean, absensi terbuat", %{conn: conn} do
      %{employee: employee} = employee_with_pagi_shift(%{employee: %{name: "Karyawan Disetujui"}})

      {:ok, correction} =
        Attendance.submit_correction(employee, %{
          attendance_date: ~D[2026-12-14],
          requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[07:08:00]),
          requested_check_out_at: jakarta_utc(~D[2026-12-14], ~T[15:02:00]),
          reason: "Lupa check-in"
        })

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, html} = live(conn, ~p"/hr/absensi")
      assert html =~ "Karyawan Disetujui"
      assert has_element?(view, "#correction-#{correction.id}")

      html =
        view
        |> element("#approve-correction-#{correction.id}")
        |> render_click()

      assert html =~ "Koreksi disetujui"
      assert has_element?(view, "#corrections-empty")

      attendance = Attendance.get_attendance_for(employee.id, ~D[2026-12-14])
      assert attendance.status == "tepat_waktu"
      assert attendance.corrected_by_id != nil
    end

    test "HR menolak koreksi wajib alasan", %{conn: conn} do
      %{employee: employee} = employee_with_pagi_shift()

      {:ok, correction} =
        Attendance.submit_correction(employee, %{
          attendance_date: ~D[2026-12-14],
          requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[07:00:00]),
          reason: "Lupa"
        })

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, _html} = live(conn, ~p"/hr/absensi")

      html =
        view
        |> form("#reject-correction-form-#{correction.id}", %{
          "correction_id" => to_string(correction.id),
          "review_note" => ""
        })
        |> render_submit()

      assert html =~ "Alasan penolakan wajib diisi"
      assert [_pending] = Attendance.list_pending_corrections()

      html =
        view
        |> form("#reject-correction-form-#{correction.id}", %{
          "correction_id" => to_string(correction.id),
          "review_note" => "Tidak ada bukti"
        })
        |> render_submit()

      assert html =~ "Koreksi ditolak"
      assert Attendance.list_pending_corrections() == []
    end
  end

  describe "selfie controller" do
    test "pemilik dan HR bisa lihat, karyawan lain dilarang, tanpa login redirect", %{
      conn: conn
    } do
      {owner, employee} = employee_user_with_shift_today("Pemilik Selfie")
      attendance = check_in_fixture(employee)
      path = ~p"/absensi/selfie/#{attendance.id}"

      conn_owner = log_in_user(build_conn(), owner)
      assert response(get(conn_owner, path), 200) =~ "selfie-test"

      conn_hr = log_in_user(build_conn(), user_with_role_fixture("hr"))
      assert response(get(conn_hr, path), 200) =~ "selfie-test"

      conn_other = log_in_user(build_conn(), user_with_role_fixture("karyawan"))
      assert response(get(conn_other, path), 403) =~ "yang berizin melihat absensi"

      assert redirected_to(get(conn, path)) == ~p"/users/log-in"
    end
  end
end
