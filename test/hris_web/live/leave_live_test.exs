defmodule HrisWeb.LeaveLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures
  import Hris.OvertimeFixtures, only: [supervisor_and_employee: 0, hr_user_and_employee: 0]

  alias Hris.Leave

  describe "akses" do
    test "tanpa login diarahkan ke login", %{conn: conn} do
      for path <- [~p"/cuti-saya", ~p"/atasan/cuti", ~p"/hr/cuti"] do
        assert {:error, {:redirect, %{to: redirect}}} = live(conn, path)
        assert redirect == ~p"/users/log-in"
      end
    end

    test "karyawan dan atasan ditolak dari area HR server-side", %{conn: _conn} do
      for role <- ["karyawan", "atasan"] do
        conn_role = log_in_user(build_conn(), user_with_role_fixture(role))

        assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn_role, ~p"/hr/cuti")
        assert flash["error"] =~ "tidak memiliki izin"
      end
    end

    test "akun belum terhubung karyawan melihat pesan jelas", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("karyawan"))
      {:ok, view, _html} = live(conn, ~p"/cuti-saya")
      assert has_element?(view, "#no-employee-record")
    end
  end

  describe "Cuti Saya (FR-06)" do
    test "saldo tampil terpisah dan pengajuan tahunan menunggu atasan", %{conn: conn} do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()
      balance_fixture(employee, %{year: 2026, used_days: 4})
      conn = log_in_user(conn, employee_user)

      {:ok, view, html} = live(conn, ~p"/cuti-saya")
      assert has_element?(view, "#leave-balance")
      assert has_element?(view, "#leave-form")
      # Tahun berjalan (2026) belum ada baris: dibuat 12 hari.
      assert html =~ "Saldo Cuti"

      view
      |> form("#leave-form", %{
        leave: %{
          leave_type: "tahunan",
          start_date: "2027-03-01",
          end_date: "2027-03-03",
          reason: "Keperluan keluarga"
        }
      })
      |> render_submit()

      assert render(view) =~ "Menunggu Atasan"
      assert [%{status: "menunggu_atasan", days: 3}] = Leave.list_for_employee(employee.id)
    end

    test "cuti sakit tanpa surat dokter ditolak, dengan lampiran terkirim", %{conn: conn} do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()
      conn = log_in_user(conn, employee_user)
      {:ok, view, _html} = live(conn, ~p"/cuti-saya")

      view
      |> form("#leave-form", %{
        leave: %{
          leave_type: "sakit",
          start_date: "2027-03-01",
          end_date: "2027-03-02",
          reason: "Demam"
        }
      })
      |> render_submit()

      assert render(view) =~ "wajib melampirkan surat dokter"
      assert Leave.list_for_employee(employee.id) == []

      upload =
        file_input(view, "#leave-form", :doctor_note, [
          %{
            name: "surat-dokter.pdf",
            content: "%PDF-1.4 surat dokter uji",
            type: "application/pdf"
          }
        ])

      render_upload(upload, "surat-dokter.pdf")

      view
      |> form("#leave-form", %{
        leave: %{
          leave_type: "sakit",
          start_date: "2027-03-01",
          end_date: "2027-03-02",
          reason: "Demam"
        }
      })
      |> render_submit()

      assert [%{leave_type: "sakit", attachment_key: key}] =
               Leave.list_for_employee(employee.id)

      assert key =~ "doctor-notes/"
    end

    test "Harian melihat catatan TBD tahunan tetapi form cuti khusus ada (FR-21)", %{conn: conn} do
      user = user_with_role_fixture("karyawan")
      _daily = employee_fixture(%{status: "harian", user_id: user.id})
      conn = log_in_user(conn, user)

      {:ok, view, html} = live(conn, ~p"/cuti-saya")
      assert has_element?(view, "#daily-leave-tbd-note")
      assert has_element?(view, "#leave-form")
      assert html =~ "cuti khusus tetap bisa diajukan"
      refute html =~ ~s(value="tahunan")
    end

    test "probation melihat catatan blokir cuti", %{conn: conn} do
      user = user_with_role_fixture("karyawan")
      today = Hris.Attendance.jakarta_today()

      _employee =
        employee_fixture(%{
          status: "tetap",
          user_id: user.id,
          probation_until: Date.add(today, 30)
        })

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/cuti-saya")
      assert has_element?(view, "#probation-note")
    end
  end

  describe "antrean atasan dan HR (UAT-05)" do
    test "atasan menyetujui izin mendadak final, tahunan lanjut ke HR lalu disetujui",
         %{conn: conn} do
      %{
        supervisor: _supervisor,
        supervisor_user: supervisor_user,
        employee: employee,
        employee_user: _employee_user
      } = supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      sudden =
        leave_request_fixture(employee, %{
          leave_type: "izin_mendadak",
          start_date: ~D[2027-03-01],
          end_date: ~D[2027-03-01]
        })

      annual =
        leave_request_fixture(employee, %{
          start_date: ~D[2027-04-01],
          end_date: ~D[2027-04-03]
        })

      conn_supervisor = log_in_user(build_conn(), supervisor_user)
      {:ok, view, _html} = live(conn_supervisor, ~p"/atasan/cuti")
      assert has_element?(view, "#leave-request-#{sudden.id}")
      assert has_element?(view, "#leave-request-#{annual.id}")

      view |> element("#approve-leave-#{sudden.id}") |> render_click()
      assert Leave.get_request!(sudden.id).status == "disetujui"

      view |> element("#approve-leave-#{annual.id}") |> render_click()
      assert Leave.get_request!(annual.id).status == "menunggu_hr"

      conn_hr = log_in_user(conn, hr_user)
      {:ok, hr_view, _html} = live(conn_hr, ~p"/hr/cuti")
      assert has_element?(hr_view, "#leave-request-#{annual.id}")

      hr_view |> element("#approve-leave-#{annual.id}") |> render_click()
      assert Leave.get_request!(annual.id).status == "disetujui"

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-04-10])
      assert summary.entitlement_remaining == 9
    end

    test "atasan lain tidak melihat antrean bawahan orang lain", %{conn: conn} do
      %{employee: employee} = supervisor_and_employee()
      _request = leave_request_fixture(employee)

      other_user = user_with_role_fixture("atasan")
      _other = employee_fixture(%{user_id: other_user.id})
      conn = log_in_user(conn, other_user)

      {:ok, view, _html} = live(conn, ~p"/atasan/cuti")
      assert has_element?(view, "#supervisor-queue-empty")
    end

    test "HR menolak dengan alasan dan riwayat terfilter", %{conn: conn} do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      request = leave_request_fixture(employee)
      {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)

      conn = log_in_user(conn, hr_user)
      {:ok, view, _html} = live(conn, ~p"/hr/cuti")

      view
      |> form("#reject-leave-form-#{request.id}", %{
        request_id: to_string(request.id),
        rejection_reason: "Jadwal produksi padat"
      })
      |> render_submit()

      assert Leave.get_request!(request.id).status == "ditolak"
      assert render(view) =~ "Jadwal produksi padat"
    end
  end

  describe "surat dokter controller" do
    test "pemilik dan HR bisa membuka, karyawan lain 403", %{conn: conn} do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()
      %{hr_user: hr_user} = hr_user_and_employee()

      request =
        leave_request_fixture(employee, %{leave_type: "sakit", attachment: doctor_note()})

      conn_owner = log_in_user(build_conn(), employee_user)
      conn_owner = get(conn_owner, ~p"/cuti/surat-dokter/#{request.id}")
      assert response(conn_owner, 200) =~ "surat dokter uji"

      conn_hr = log_in_user(build_conn(), hr_user)
      conn_hr = get(conn_hr, ~p"/cuti/surat-dokter/#{request.id}")
      assert response(conn_hr, 200) =~ "surat dokter uji"

      other_user = user_with_role_fixture("karyawan")
      conn_other = log_in_user(build_conn(), other_user)
      conn_other = get(conn_other, ~p"/cuti/surat-dokter/#{request.id}")
      assert response(conn_other, 403)

      _ = conn
    end
  end
end
