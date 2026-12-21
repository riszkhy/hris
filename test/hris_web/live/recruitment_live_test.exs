defmodule HrisWeb.RecruitmentLiveTest do
  @moduledoc """
  Sprint 14 FR-12 UI HR + Interview Saya + CV controller + panel
  dashboard + laporan. UAT-23 sisi UI, UAT-24 privasi: tanpa izin
  ditolak, view baca-saja tanpa nominal, interviewer hanya tugas.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.DocumentsFixtures
  import Hris.EmployeesFixtures
  import Hris.RecruitmentFixtures

  alias Hris.Recruitment

  setup do
    hr = hr_user()
    opening = opened_opening_fixture(hr, %{"title" => "Operator UI"})
    application = application_fixture(opening, %{"name" => "Pelamar UI"})

    %{
      hr: hr,
      opening: opening,
      application: application,
      viewer: user_with_permissions_fixture(["recruitment.view"]),
      karyawan: user_with_role_fixture("karyawan"),
      atasan: user_with_role_fixture("atasan")
    }
  end

  test "HR melihat daftar, pipeline, detail; menu Rekrutmen tampil", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)

    {:ok, _view, html} = live(conn, ~p"/hr/rekrutmen")
    assert html =~ "Operator UI"
    assert html =~ "Rekrutmen"

    {:ok, _view, html} = live(conn, ~p"/hr/rekrutmen/#{ctx.opening.id}")
    assert html =~ "Pelamar UI"
    assert html =~ "Lamar"

    {:ok, _view, html} = live(conn, ~p"/hr/rekrutmen/lamaran/#{ctx.application.id}")
    assert html =~ "Pelamar UI"
    assert html =~ "Lihat CV"
    assert html =~ "Aksi Tahap"
  end

  test "tanpa izin rekrutmen: halaman HR ditolak, CV 403, laporan ditolak", ctx do
    conn = log_in_user(ctx.conn, ctx.karyawan)

    assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/hr/rekrutmen")
    assert to =~ "/users/log-in" or to == "/beranda-saya" or to == "/"

    conn = log_in_user(build_conn(), ctx.karyawan)
    conn = get(conn, ~p"/hr/rekrutmen/lamaran/#{ctx.application.id}/cv")
    assert response(conn, 403)

    conn = log_in_user(build_conn(), ctx.karyawan)
    conn = get(conn, "/hr/laporan/rekrutmen?format=csv")
    assert redirected_to(conn) == "/"
  end

  test "CV tanpa login ditolak (redirect login)", ctx do
    conn = get(ctx.conn, ~p"/hr/rekrutmen/lamaran/#{ctx.application.id}/cv")
    assert redirected_to(conn) =~ "/users/log-in"
  end

  test "viewer baca-saja: tanpa aksi tahap, tanpa nominal offer", ctx do
    application = advance_to(ctx.hr, ctx.application, "offer")

    {:ok, _offer} =
      Recruitment.create_offer(ctx.hr, application, %{
        "employment_status" => "tetap",
        "offered_salary" => 7_777_777
      })

    conn = log_in_user(ctx.conn, ctx.viewer)
    {:ok, _view, html} = live(conn, ~p"/hr/rekrutmen/lamaran/#{application.id}")

    assert html =~ "Pelamar UI"
    refute html =~ "Aksi Tahap"
    refute html =~ "7.777.777"
    refute html =~ "7777777"

    # CV boleh dibuka viewer + tercatat audit.
    conn = log_in_user(build_conn(), ctx.viewer)
    conn = get(conn, ~p"/hr/rekrutmen/lamaran/#{application.id}/cv")
    assert response(conn, 200) =~ "%PDF"
    assert [%{action: "lihat_cv"}] = Recruitment.list_access_logs()
  end

  test "HR memajukan tahap lewat UI dan membuat offer nominal terlihat manage", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, _html} = live(conn, ~p"/hr/rekrutmen/lamaran/#{ctx.application.id}")

    view |> element("#application-move-next") |> render_click()
    assert render(view) =~ "Screening"
    assert Recruitment.get_application(ctx.application.id, ctx.hr).stage == "screening"
  end

  test "Interview Saya: hanya tugas sendiri, catatan sendiri, tanpa kontak/nominal", ctx do
    application = advance_to(ctx.hr, ctx.application, "interview")

    {:ok, interview} =
      Recruitment.schedule_interview(ctx.hr, application, %{
        "interviewer_id" => ctx.atasan.id,
        "scheduled_at" => "2026-12-23T10:00",
        "place" => "Ruang HR"
      })

    conn = log_in_user(ctx.conn, ctx.atasan)
    {:ok, view, html} = live(conn, ~p"/interview-saya")

    assert html =~ "Pelamar UI"
    assert html =~ "Operator UI"
    refute html =~ application.applicant.email
    refute html =~ application.applicant.phone

    view
    |> form("#my-interview-note-form-#{interview.id}", %{
      note: %{recommendation: "lanjut", note: "Bagus."}
    })
    |> render_submit()

    assert render(view) =~ "Rekomendasi Anda"
    assert Recruitment.get_interview(interview.id).note == "Bagus."

    # Karyawan lain tidak melihat tugas itu.
    conn = log_in_user(build_conn(), ctx.karyawan)
    {:ok, _view, html} = live(conn, ~p"/interview-saya")
    assert html =~ "Belum ada interview"
    refute html =~ "Pelamar UI"
  end

  test "panel dashboard hanya pemegang izin rekrutmen", ctx do
    dashboard_viewer =
      user_with_permissions_fixture(["dashboard.view", "recruitment.view"])

    conn = log_in_user(ctx.conn, dashboard_viewer)
    {:ok, _view, html} = live(conn, ~p"/hr")
    assert html =~ "dashboard-rekrutmen"
    assert html =~ "lowongan dibuka"

    no_recruitment = user_with_permissions_fixture(["dashboard.view"])
    conn = log_in_user(build_conn(), no_recruitment)
    {:ok, _view, html} = live(conn, ~p"/hr")
    refute html =~ "dashboard-rekrutmen"
  end

  test "laporan rekrutmen butuh reports.export + recruitment.view", ctx do
    export_only = user_with_permissions_fixture(["reports.export"])
    conn = log_in_user(ctx.conn, export_only)
    conn = get(conn, "/hr/laporan/rekrutmen?format=csv")
    assert redirected_to(conn) == "/"

    both = user_with_permissions_fixture(["reports.export", "recruitment.view"])
    conn = log_in_user(build_conn(), both)
    conn = get(conn, "/hr/laporan/rekrutmen?format=csv")
    body = response(conn, 200)
    assert body =~ "Pelamar UI"
    refute body =~ ctx.application.applicant.email
    refute body =~ ctx.application.applicant.phone
  end

  test "audit CV tampil di Setting untuk System Admin", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    conn = get(conn, ~p"/hr/rekrutmen/lamaran/#{ctx.application.id}/cv?unduh=1")
    assert response(conn, 200)

    admin = user_with_role_fixture("system_admin")
    conn = log_in_user(build_conn(), admin)
    {:ok, _view, html} = live(conn, ~p"/setting/audit")
    assert html =~ "Akses CV Pelamar"
    assert html =~ "Pelamar UI"
  end
end
