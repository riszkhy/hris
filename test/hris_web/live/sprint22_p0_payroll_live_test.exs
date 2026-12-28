defmodule HrisWeb.Sprint22P0PayrollLiveTest do
  @moduledoc """
  Sprint 22 FR-20 layar: antrean koreksi massal, tarif lembur,
  maker-checker detail run, panel pajak + dashboard, penanda
  kombinasi berbahaya Setting, baris penyesuaian di slip.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.AttendanceFixtures
  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [attendance_days_fixture: 2, hr_user_and_employee: 0]
  import Hris.PayrollFixtures

  alias Hris.{Attendance, Payroll}

  defp hr_conn(conn) do
    %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()

    # System Admin memberi payroll.rates ke HR lewat matriks (spec §3.1).
    hr_role = Hris.Roles.get_role_by_slug!("hr")

    %Hris.Accounts.RolePermission{}
    |> Hris.Accounts.RolePermission.changeset(%{
      role_id: hr_role.id,
      permission: "payroll.rates"
    })
    |> Hris.Repo.insert(on_conflict: :nothing, conflict_target: [:role_id, :permission])

    salary_config_fixture(hr_employee)
    {log_in_user(conn, hr_user), hr_user, hr_employee}
  end

  defp approve_only_user do
    admin = user_with_role_fixture("system_admin")

    {:ok, role} =
      Hris.Setting.create_role(admin, %{
        "name" => "Pemeriksa Saja",
        "slug" => "pemeriksa_saja"
      })

    for permission <- ["dashboard.view", "payroll.approve"] do
      %Hris.Accounts.RolePermission{}
      |> Hris.Accounts.RolePermission.changeset(%{role_id: role.id, permission: permission})
      |> Hris.Repo.insert!()
    end

    user_with_role_fixture("pemeriksa_saja")
  end

  test "antrean koreksi: strip SLA, centang, pratinjau dampak, setujui massal hasil per baris", %{
    conn: conn
  } do
    {conn, _hr_user, _hr_employee} = hr_conn(conn)
    %{employee: employee} = employee_with_pagi_shift()

    {:ok, correction} =
      Attendance.submit_correction(employee, %{
        attendance_date: ~D[2026-12-14],
        requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[07:05:00]),
        requested_check_out_at: jakarta_utc(~D[2026-12-14], ~T[15:05:00]),
        reason: "Lupa check-in"
      })

    {:ok, view, _html} = live(conn, ~p"/hr/absensi")
    assert has_element?(view, "#correction-queue-summary")
    assert has_element?(view, "#correction-#{correction.id}")
    assert render(view) =~ "Melewati SLA 2×24 jam"

    view |> element("#select-correction-#{correction.id}") |> render_click()
    assert render(view) =~ "1 terpilih"

    view |> element("#preview-bulk-corrections") |> render_click()
    assert has_element?(view, "#bulk-correction-preview")
    assert render(view) =~ "hasil bila disetujui"

    view |> element("#bulk-approve-corrections") |> render_click()
    assert has_element?(view, "#bulk-correction-results")
    assert render(view) =~ "Disetujui"
    assert Attendance.get_correction!(correction.id).status == "disetujui"
  end

  test "layar tarif lembur: HR mengisi versi, pemeriksa hanya melihat", %{conn: conn} do
    {conn, _hr_user, _hr_employee} = hr_conn(conn)

    {:ok, view, _html} = live(conn, ~p"/hr/penggajian/tarif-lembur")
    assert has_element?(view, "#overtime-rates-source")
    assert has_element?(view, "#overtime-rate-form")

    view
    |> form("#overtime-rate-form",
      rate_config: %{
        effective_from: "2026-11-01",
        rate_per_hour: "25000",
        flat_rate: "",
        daily_flat_per_hour: "",
        holiday_multiplier: "2",
        monthly_cap_minutes: "",
        reason: "Keputusan perusahaan (data uji)"
      }
    )
    |> render_submit()

    assert render(view) =~ "versi database"
    assert Payroll.current_overtime_rates().rate_per_hour == 25_000
    assert Payroll.current_overtime_rates().holiday_multiplier_bp == 20_000

    checker_conn = log_in_user(build_conn(), checker_user_fixture())
    {:ok, view, _html} = live(checker_conn, ~p"/hr/penggajian/tarif-lembur")
    assert has_element?(view, "#overtime-rates-readonly")
    refute has_element?(view, "#overtime-rate-form")
  end

  test "detail run: penyesuaian form, ajukan terkunci, pemeriksa snapshot tanpa rincian slip, terbit",
       %{
         conn: conn
       } do
    {conn, hr_user, _hr_employee} = hr_conn(conn)
    employee = employee_fixture(%{name: "Karyawan Maker"})
    salary_config_fixture(employee)
    attendance_days_fixture(employee, [~D[2026-11-02]])
    {:ok, run} = Payroll.create_run(2026, 11, hr_user)
    {:ok, _} = Payroll.generate_payslips(run, hr_user)

    {:ok, view, _html} = live(conn, ~p"/hr/penggajian/#{run}")
    assert has_element?(view, "#run-totals")
    assert has_element?(view, "#overtime-impact")
    assert has_element?(view, "#adjustment-form")

    view
    |> form("#adjustment-form",
      adjustment: %{
        employee_id: to_string(employee.id),
        label: "Rapel layar",
        category: "rapel",
        kind: "penambah",
        amount: "200000",
        taxable: "",
        source_payday_date: "",
        reason: "Rapel (data uji layar)"
      }
    )
    |> render_submit()

    assert render(view) =~ "Rapel layar"
    assert length(Payroll.list_adjustments(run)) == 1

    view |> element("#submit-run") |> render_click()
    assert has_element?(view, "#run-locked-note")
    refute has_element?(view, "#adjustment-form")

    # Pemeriksa approve-only (tanpa payroll.view): snapshot terlihat,
    # rincian slip tidak.
    checker = approve_only_user()
    checker_conn = log_in_user(build_conn(), checker)
    {:ok, checker_view, _html} = live(checker_conn, ~p"/hr/penggajian/#{run}")
    assert has_element?(checker_view, "#run-totals-table")
    assert has_element?(checker_view, "#slips-hidden-approve-only")
    refute has_element?(checker_view, "#payslips")

    checker_view |> element("#approve-run") |> render_click()
    assert Payroll.get_run!(run.id).status == "disetujui"

    {:ok, view, _html} = live(conn, ~p"/hr/penggajian/#{run}")
    view |> element("#publish-run") |> render_click()
    assert Payroll.get_run!(run.id).status == "published"
    assert has_element?(view, "#approval-history")
  end

  test "daftar penggajian panel pajak + dashboard panel P0 + Setting penanda berbahaya", %{
    conn: conn
  } do
    {conn, _hr_user, _hr_employee} = hr_conn(conn)
    employee = employee_fixture(%{name: "Saldo Belum Konfirmasi"})
    tax_profile_fixture(employee, Attendance.jakarta_today().year)

    {:ok, view, _html} = live(conn, ~p"/hr/penggajian")
    assert has_element?(view, "#tax-completeness-panel")
    assert has_element?(view, "#tax-opening-unconfirmed")
    assert has_element?(view, "#tax-import")
    assert has_element?(view, "#download-tax-template")

    {:ok, view, _html} = live(conn, ~p"/hr")
    assert has_element?(view, "#payroll-panel")
    assert has_element?(view, "#correction-panel")

    admin_conn = log_in_user(build_conn(), user_with_role_fixture("system_admin"))
    {:ok, view, _html} = live(admin_conn, ~p"/setting/peran")
    assert render(view) =~ "payroll.approve"
  end

  test "slip karyawan menampilkan baris penyesuaian bernama", %{conn: conn} do
    {conn, hr_user, _hr_employee} = hr_conn(conn)
    employee_user = user_with_role_fixture("karyawan")
    employee = employee_fixture(%{name: "Pemilik Rapel", user_id: employee_user.id})
    salary_config_fixture(employee)
    attendance_days_fixture(employee, [~D[2026-11-02]])
    {:ok, run} = Payroll.create_run(2026, 11, hr_user)
    {:ok, _} = Payroll.generate_payslips(run, hr_user)

    {:ok, _} =
      Payroll.create_adjustment(
        run,
        %{
          "employee_id" => employee.id,
          "label" => "Rapel slip saya",
          "category" => "rapel",
          "kind" => "penambah",
          "amount" => "150000",
          "reason" => "Rapel (data uji)"
        },
        hr_user
      )

    {:ok, _published} = publish_via_approval!(Payroll.get_run!(run.id), hr_user)
    _ = conn

    employee_conn = log_in_user(build_conn(), employee_user)
    {:ok, _view, html} = live(employee_conn, ~p"/slip-gaji-saya")
    assert html =~ "Rapel slip saya"
  end
end
