defmodule HrisWeb.SpecialLeaveLiveTest do
  @moduledoc """
  UAT-41 LiveView FR-21: probation menikah atasan → HR saldo utuh
  atasan tanpa bukti/alasan; melahirkan + perpanjangan; berduka
  sesudah hari-H cukup atasan; layar HR konfigurasi + panel bukti.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures

  import Hris.OvertimeFixtures,
    only: [supervisor_and_employee: 0, supervisor_and_employee: 1, hr_user_and_employee: 0]

  alias Hris.Attendance
  alias Hris.Leave

  defp iso(date), do: Date.to_iso8601(date)

  test "UAT-41 probation menikah: Cuti Saya → atasan tanpa alasan/bukti → HR, saldo utuh",
       %{conn: conn} do
    today = Attendance.jakarta_today()
    start_date = Date.add(today, 14)

    %{
      supervisor_user: supervisor_user,
      employee: employee,
      employee_user: employee_user
    } =
      supervisor_and_employee(%{
        employee: %{status: "tetap", probation_until: Date.add(today, 90)}
      })

    %{hr_user: hr_user} = hr_user_and_employee()

    conn = log_in_user(conn, employee_user)
    {:ok, view, html} = live(conn, ~p"/cuti-saya")
    assert has_element?(view, "#probation-note")
    assert has_element?(view, "#leave-summary-strip")
    assert html =~ "Izin menikah"
    assert html =~ "tidak memotong"

    view
    |> form("#leave-form", %{
      leave: %{
        leave_type: "menikah",
        start_date: iso(start_date),
        end_date: iso(Date.add(start_date, 2)),
        reason: "Alasan rahasia menikah uji"
      }
    })
    |> render_submit()

    assert [request] = Leave.list_for_employee(employee.id)
    assert request.status == "menunggu_atasan"
    assert request.evidence_status == "menyusul"
    assert has_element?(view, "#pending-evidence-panel")

    conn_supervisor = log_in_user(build_conn(), supervisor_user)
    {:ok, supervisor_view, supervisor_html} = live(conn_supervisor, ~p"/atasan/cuti")
    assert has_element?(supervisor_view, "#leave-request-#{request.id}")
    assert supervisor_html =~ "Izin menikah"
    refute supervisor_html =~ "Alasan rahasia menikah uji"
    refute supervisor_html =~ "Lihat bukti"

    supervisor_view |> element("#approve-leave-#{request.id}") |> render_click()
    assert Leave.get_request!(request.id).status == "menunggu_hr"

    conn_hr = log_in_user(build_conn(), hr_user)
    {:ok, hr_view, hr_html} = live(conn_hr, ~p"/hr/cuti")
    assert has_element?(hr_view, "#hr-leave-strip")
    assert has_element?(hr_view, "#pending-evidence-panel")
    assert has_element?(hr_view, "#leave-config-panel")
    assert hr_html =~ "Alasan rahasia menikah uji"
    assert hr_html =~ "[konfirmasi HR/ahli]"
    assert hr_html =~ "Pasal 82"

    hr_view |> element("#approve-leave-#{request.id}") |> render_click()
    assert Leave.get_request!(request.id).status == "disetujui"

    assert {:ok, summary} = Leave.balance_summary(employee, today)
    assert summary.total_remaining == 12
  end

  test "UAT-41 melahirkan 90 hari ber-bukti lalu perpanjangan dari Cuti Saya", %{conn: conn} do
    today = Attendance.jakarta_today()
    start_date = Date.add(today, 30)
    end_date = Date.add(start_date, 89)

    %{
      supervisor: supervisor,
      supervisor_user: supervisor_user,
      employee: employee,
      employee_user: employee_user
    } = supervisor_and_employee()

    %{hr_user: hr_user} = hr_user_and_employee()

    conn = log_in_user(conn, employee_user)
    {:ok, view, _html} = live(conn, ~p"/cuti-saya")

    # Tanpa bukti ditolak.
    view
    |> form("#leave-form", %{
      leave: %{
        leave_type: "melahirkan",
        start_date: iso(start_date),
        end_date: iso(end_date),
        reason: "Perkiraan persalinan"
      }
    })
    |> render_submit()

    assert render(view) =~ "wajib bukti"
    assert Leave.list_for_employee(employee.id) == []

    upload =
      file_input(view, "#leave-form", :doctor_note, [
        %{name: "surat-dokter.pdf", content: "%PDF-1.4 surat dokter uji", type: "application/pdf"}
      ])

    render_upload(upload, "surat-dokter.pdf")

    view
    |> form("#leave-form", %{
      leave: %{
        leave_type: "melahirkan",
        start_date: iso(start_date),
        end_date: iso(end_date),
        reason: "Perkiraan persalinan"
      }
    })
    |> render_submit()

    assert [request] = Leave.list_for_employee(employee.id)
    assert request.days == 90
    assert request.evidence_status == "lengkap"

    {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
    {:ok, request} = Leave.approve_hr(request, hr_user)

    {:ok, view, html} = live(log_in_user(build_conn(), employee_user), ~p"/cuti-saya")
    assert has_element?(view, "#extension-panel")
    assert html =~ "100%/100%/75%/75%"
    assert html =~ "[konfirmasi HR/ahli]"

    ext_start = Date.add(end_date, 1)

    upload =
      file_input(view, "#extension-form", :extension_evidence, [
        %{
          name: "surat-perpanjangan.pdf",
          content: "%PDF-1.4 perpanjangan",
          type: "application/pdf"
        }
      ])

    render_upload(upload, "surat-perpanjangan.pdf")

    view
    |> form("#extension-form", %{
      extension: %{
        parent_request_id: to_string(request.id),
        start_date: iso(ext_start),
        end_date: iso(Date.add(ext_start, 29)),
        reason: "Kondisi khusus dokter"
      }
    })
    |> render_submit()

    assert [extension, _parent] = Leave.list_for_employee(employee.id)
    assert extension.parent_request_id == request.id
    assert extension.status == "menunggu_hr"
    assert extension.pay_stage["stages"] == [100, 100, 75, 75]
  end

  test "UAT-41 berduka diajukan sesudah hari-H cukup atasan", %{conn: conn} do
    today = Attendance.jakarta_today()

    %{supervisor_user: supervisor_user, employee: employee, employee_user: employee_user} =
      supervisor_and_employee()

    conn = log_in_user(conn, employee_user)
    {:ok, view, _html} = live(conn, ~p"/cuti-saya")

    view
    |> form("#leave-form", %{
      leave: %{
        leave_type: "berduka_keluarga_inti",
        start_date: iso(Date.add(today, -2)),
        end_date: iso(Date.add(today, -1)),
        reason: "Keluarga inti meninggal"
      }
    })
    |> render_submit()

    assert [request] = Leave.list_for_employee(employee.id)
    assert request.submitted_late
    assert request.status == "menunggu_atasan"

    {:ok, supervisor_view, supervisor_html} =
      live(log_in_user(build_conn(), supervisor_user), ~p"/atasan/cuti")

    refute supervisor_html =~ "Keluarga inti meninggal"
    supervisor_view |> element("#approve-leave-#{request.id}") |> render_click()
    assert Leave.get_request!(request.id).status == "disetujui"
    assert Leave.list_hr_queue() == []
  end

  test "HR konfigurasi: ubah durasi beralasan, peringatan di bawah acuan, riwayat tampil",
       %{conn: conn} do
    %{hr_user: hr_user} = hr_user_and_employee()
    conn = log_in_user(conn, hr_user)
    {:ok, view, _html} = live(conn, ~p"/hr/cuti")

    assert has_element?(view, "#leave-config-melahirkan")
    assert has_element?(view, "#on-behalf-panel")

    view
    |> form("#config-form-menikah", %{
      config: %{
        leave_type: "menikah",
        max_days: "2",
        paid: "true",
        evidence_required: "false",
        approval_flow: "atasan_hr",
        active: "true",
        reason: "Kebijakan uji di bawah acuan"
      }
    })
    |> render_submit()

    assert Leave.get_type_config("menikah").max_days == 2
    assert has_element?(view, "#below-default-menikah")
    assert render(view) =~ "Kebijakan uji di bawah acuan"
  end

  test "HR catat atas nama + panel bukti menyusul dari layar HR", %{conn: conn} do
    today = Attendance.jakarta_today()
    employee = employee_fixture()
    %{hr_user: hr_user} = hr_user_and_employee()

    conn = log_in_user(conn, hr_user)
    {:ok, view, _html} = live(conn, ~p"/hr/cuti")

    view
    |> form("#on-behalf-form", %{
      on_behalf: %{
        employee_id: to_string(employee.id),
        leave_type: "menikah",
        start_date: iso(Date.add(today, 10)),
        end_date: iso(Date.add(today, 12)),
        reason: "Dicatat HR uji"
      }
    })
    |> render_submit()

    assert [request] = Leave.list_for_employee(employee.id)
    assert request.created_by_id == hr_user.id
    assert request.evidence_status == "menyusul"
    assert has_element?(view, "#pending-evidence-#{request.id}")

    view
    |> form("#set-evidence-form-#{request.id}", %{
      request_id: to_string(request.id),
      evidence_status: "lengkap",
      reason: "Bukti fisik diterima HR"
    })
    |> render_submit()

    assert Leave.get_request!(request.id).evidence_status == "lengkap"
    _ = doctor_note()
  end
end
