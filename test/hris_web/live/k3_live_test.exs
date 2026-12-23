defmodule HrisWeb.K3LiveTest do
  @moduledoc """
  Sprint 21 FR-19 UI: karyawan /lapor-k3 form + foto + Laporan
  Saya + CAPA tugas, atasan /atasan/k3 ringkasan tanpa pelapor,
  HR /hr/k3 daftar/filter/detail triase-investigasi-CAPA-tutup +
  statistik + panel dashboard, privasi URL langsung, bottom nav
  tetap 6. UAT-37/UAT-38 sisi UI.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.SafetyFixtures

  alias Hris.Safety

  test "karyawan lapor near-miss + foto dari HP, Laporan Saya tampil, bottom nav 6", %{
    conn: conn
  } do
    _hr = hr_user()
    reporter = employee_with_account()
    conn = log_in_user(conn, reporter.user)

    {:ok, view, html} = live(conn, ~p"/lapor-k3")
    assert html =~ "Lapor K3"
    assert html =~ "Nama pelapor hanya terlihat tim K3/HR"
    assert has_element?(view, "#k3-report-form")
    assert has_element?(view, "#k3-my-reports-empty")
    assert length(Regex.scan(~r/id="employee-bottom-nav"/, html)) == 1

    upload =
      file_input(view, "#k3-report-form", :photos, [
        %{
          name: "foto-k3.png",
          content: <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A>> <> "png-k3-uji",
          type: "image/png"
        }
      ])

    assert render_upload(upload, "foto-k3.png") =~ "foto-k3.png"

    html =
      view
      |> element("#k3-report-form")
      |> render_submit(%{
        report: %{
          kind: "near_miss",
          occurred_at: "2026-12-23T09:00",
          area: "Line produksi 2",
          department_id: "",
          description: "Baut guard lepas.",
          has_victim: "false"
        }
      })

    assert html =~ "terkirim dan belum ditriase"
    assert html =~ "Line produksi 2"
    assert html =~ "Baru — belum ditriase"

    [report] = Safety.list_my_reports(reporter.user)
    assert length(Safety.get_report(report.id).attachments) == 1
  end

  test "peringatan duplikat lunak tampil, tetap simpan berhasil", %{conn: conn} do
    reporter = employee_with_account()
    _existing = report_fixture(reporter.user, %{"area" => "Area Duplikat UI"})
    conn = log_in_user(conn, reporter.user)

    {:ok, view, _html} = live(conn, ~p"/lapor-k3")

    html =
      view
      |> element("#k3-report-form")
      |> render_submit(%{
        report: %{
          kind: "near_miss",
          occurred_at: "2026-12-23T09:00",
          area: "Area Duplikat UI",
          department_id: "",
          description: "Kejadian lain.",
          has_victim: "false"
        }
      })

    assert html =~ "Mungkin sudah dilaporkan"
    assert has_element?(view, "#k3-duplicate-warning")
    assert length(Safety.list_my_reports(reporter.user)) == 1

    html = view |> element("#k3-report-submit-confirmed") |> render_click()
    assert html =~ "terkirim"
    assert length(Safety.list_my_reports(reporter.user)) == 2
  end

  test "atasan ringkasan departemen tanpa nama pelapor/korban/uraian", %{conn: conn} do
    hr = hr_user()
    department = department_fixture()
    supervisor = employee_with_account(%{department_id: department.id}, "atasan")

    reporter =
      employee_with_account(%{department_id: department.id, supervisor_id: supervisor.employee.id})

    report =
      report_fixture(reporter.user, %{
        "kind" => "insiden_cedera",
        "area" => "Area press UI",
        "description" => "Uraian rahasia korban.",
        "department_id" => department.id,
        "has_victim" => true
      })

    {:ok, report} = Safety.triage(hr, report, %{"severity" => "sedang"})
    victim = employee_with_account(%{department_id: department.id})
    {:ok, _report} = Safety.add_victim(hr, report, %{"employee_id" => victim.employee.id})

    conn = log_in_user(conn, supervisor.user)
    {:ok, _view, html} = live(conn, ~p"/atasan/k3")

    assert html =~ "K3 Departemen Saya"
    assert html =~ "Area press UI"
    refute html =~ reporter.employee.name
    refute html =~ victim.employee.name
    refute html =~ "Uraian rahasia"
  end

  test "HR daftar + detail: triase, investigasi, CAPA, verifikasi, tutup", %{conn: conn} do
    hr = hr_user()
    reporter = employee_with_account()
    assignee = employee_with_account()
    report = report_fixture(reporter.user, %{"area" => "Mesin press UI"})

    conn = log_in_user(conn, hr)
    {:ok, view, html} = live(conn, ~p"/hr/k3")
    assert html =~ "K3 — Insiden"
    assert html =~ "Mesin press UI"
    assert has_element?(view, "#k3-summary")
    assert has_element?(view, "#unduh-laporan-k3")

    {:ok, view, html} = live(conn, ~p"/hr/k3/#{report.id}")
    assert html =~ "Triase"
    assert html =~ reporter.employee.name

    html =
      view
      |> element("#k3-triage-form")
      |> render_submit(%{
        triage: %{
          kind: "near_miss",
          severity: "potensial_berat",
          investigator_user_id: to_string(hr.id),
          external_report_status: "tidak_perlu",
          external_reported_on: "",
          external_note: "",
          classification_change_reason: ""
        }
      })

    assert html =~ "Triase disimpan"

    html = view |> element("#k3-start-investigation") |> render_click()
    assert html =~ "Investigasi dimulai"

    html =
      view
      |> element("#k3-investigation-form")
      |> render_submit(%{
        investigation: %{
          chronology: "Guard terlepas.",
          root_causes: ["mesin_alat"],
          primary_root_cause: "mesin_alat",
          contributing_factors: "Inspeksi kurang.",
          conclusion: "Guard aus.",
          needs_retraining: "false"
        },
        complete: "true"
      })

    assert html =~ "Investigasi selesai"

    html =
      view
      |> element("#k3-add-capa-form")
      |> render_submit(%{
        capa: %{
          description: "Ganti guard mesin",
          kind: "korektif",
          due_on: "2026-12-30",
          assignee_employee_id: to_string(assignee.employee.id),
          assignee_label: ""
        }
      })

    assert html =~ "CAPA ditambah"
    assert html =~ "Ganti guard mesin"

    # Penanggung jawab menyelesaikan dari Lapor K3.
    conn_assignee = log_in_user(build_conn(), assignee.user)
    {:ok, view_assignee, html_assignee} = live(conn_assignee, ~p"/lapor-k3")
    assert html_assignee =~ "Ganti guard mesin"

    capa = hd(Safety.list_my_capas(assignee.user))

    view_assignee
    |> element("#k3-complete-capa-#{capa.id}")
    |> render_click()

    html =
      view_assignee
      |> element("#k3-capa-complete-form")
      |> render_submit(%{capa: %{evidence_note: "Guard sudah diganti."}})

    assert html =~ "menunggu verifikasi"

    # HR verifikasi + tutup.
    {:ok, view, _html} = live(conn, ~p"/hr/k3/#{report.id}")

    html =
      view
      |> element("#k3-verify-capa-#{capa.id}")
      |> render_submit(%{verify: %{id: to_string(capa.id), decision: "terima", reason: ""}})

    assert html =~ "Verifikasi CAPA dicatat"
    assert html =~ "Terverifikasi"

    html = view |> element("#k3-close-submit") |> render_click()
    assert html =~ "ditutup"
    assert Safety.get_report(report.id).status == "ditutup"
  end

  test "statistik HR + panel dashboard gate k3.view", %{conn: conn} do
    hr = hr_user()
    reporter = employee_with_account()
    _report = report_fixture(reporter.user)

    conn = log_in_user(conn, hr)
    {:ok, _view, html} = live(conn, ~p"/hr/k3/statistik")
    assert html =~ "Statistik K3"
    assert html =~ "berdasarkan laporan tercatat"
    assert html =~ "Tren 12 Bulan"
    assert html =~ "Definisi Keparahan"

    {:ok, _view, html} = live(conn, ~p"/hr")
    assert html =~ ~s(id="dashboard-k3")
    assert html =~ "belum ditriase"
  end

  test "privasi URL langsung: karyawan ditolak /hr/k3, k3.view ringkasan tanpa rincian", %{
    conn: conn
  } do
    hr = hr_user()
    reporter = employee_with_account()
    report = report_fixture(reporter.user, %{"description" => "Uraian rahasia UI."})
    {:ok, report} = Safety.triage(hr, report, %{"severity" => "potensial_ringan"})

    conn_karyawan = log_in_user(build_conn(), reporter.user)
    assert {:error, {:redirect, %{to: "/"}}} = live(conn_karyawan, ~p"/hr/k3/#{report.id}")

    viewer = Hris.DocumentsFixtures.user_with_permissions_fixture(["k3.view"])
    conn_viewer = log_in_user(build_conn(), viewer)
    {:ok, _view, html} = live(conn_viewer, ~p"/hr/k3/#{report.id}")
    assert html =~ "ringkasan saja"
    refute html =~ "Uraian rahasia UI"
    refute html =~ reporter.employee.name

    _ = conn
  end

  test "lampiran controller: manage bisa, atasan/pelapor/k3.view ditolak, audit tercatat", %{
    conn: conn
  } do
    hr = hr_user()
    reporter = employee_with_account()
    viewer = Hris.DocumentsFixtures.user_with_permissions_fixture(["k3.view"])

    report = report_fixture(reporter.user, %{}, [png_file()])
    attachment = hd(report.attachments)

    conn_hr = log_in_user(build_conn(), hr)
    conn_hr = get(conn_hr, ~p"/k3/lampiran/#{attachment.id}")
    assert response(conn_hr, 200) =~ "png-k3-uji"

    conn_reporter = log_in_user(build_conn(), reporter.user)
    conn_reporter = get(conn_reporter, ~p"/k3/lampiran/#{attachment.id}")
    assert response(conn_reporter, 403)

    conn_viewer = log_in_user(build_conn(), viewer)
    conn_viewer = get(conn_viewer, ~p"/k3/lampiran/#{attachment.id}")
    assert response(conn_viewer, 403)

    import Ecto.Query

    logs =
      Hris.Repo.all(
        from(l in Hris.Safety.AttachmentAccessLog,
          where: l.attachment_id == ^attachment.id
        )
      )

    assert Enum.any?(logs, &(&1.action == "lihat" and &1.actor_id == hr.id))
    _ = conn
  end
end
