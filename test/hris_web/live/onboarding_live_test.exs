defmodule HrisWeb.OnboardingLiveTest do
  @moduledoc """
  Sprint 17 FR-15 UI: daftar/detail/template HR, Onboarding Saya,
  Onboarding Bawahan, panel dashboard + halaman karyawan, menu
  sidebar/bottom nav, laporan controller, privasi URL langsung.
  UAT-29/UAT-30 sisi UI.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.DocumentsFixtures, only: [user_with_permissions_fixture: 1]
  import Hris.OnboardingFixtures

  alias Hris.{Onboarding, Reports}

  setup do
    ctx = org()
    onboarding = onboarding_fixture(ctx)
    Map.put(ctx, :onboarding, onboarding)
  end

  test "HR daftar: progres, badge lewat tenggat, mulai manual, template, export", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/onboarding")

    assert html =~ "Baru Uji"
    assert html =~ "lewat tenggat"
    assert html =~ "Template Checklist"
    assert html =~ "Unduh Laporan"
    assert has_element?(view, "#onboarding-start-form")
    assert has_element?(view, "#onboarding-summary")

    # Filter status selesai -> kosong.
    html =
      view
      |> element("#onboarding-filters")
      |> render_change(%{filters: %{status: "selesai"}})

    assert html =~ "Belum ada onboarding yang cocok"
    assert has_element?(view, "#onboarding-empty")

    # Mulai manual karyawan lain dari daftar.
    other = employee_with_account(%{name: "Manual UI", department_id: ctx.department.id})

    view
    |> element("#onboarding-start-form")
    |> render_submit(%{start: %{employee_id: to_string(other.employee.id), start_on: ""}})

    assert_redirect(
      view,
      ~p"/hr/onboarding/#{Onboarding.latest_for_employee(other.employee.id).id}"
    )
  end

  test "HR detail: centang tugas HR, lewati beralasan, riwayat, batalkan", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/onboarding/#{ctx.onboarding.id}")

    assert html =~ "Checklist Tugas"
    assert html =~ "Otomatis dari data"
    assert html =~ "Riwayat"

    hr_task = task_by_title(ctx.onboarding, "Penjelasan aturan")

    html =
      view
      |> element("#onboarding-task-complete-#{hr_task.id}")
      |> render_submit(%{task_id: to_string(hr_task.id), note: "Sudah dijelaskan"})

    assert html =~ "Tugas ditandai selesai"

    label_task = task_by_title(ctx.onboarding, "APD")

    html =
      view
      |> element("#onboarding-task-skip-#{label_task.id}")
      |> render_submit(%{task_id: to_string(label_task.id), reason: "Ukuran khusus menyusul"})

    assert html =~ "Tugas dilewati"
    assert html =~ "Alasan dilewati: Ukuran khusus menyusul"

    html =
      view
      |> element("#onboarding-cancel-form")
      |> render_submit(%{cancel: %{reason: "Batal masuk"}})

    assert html =~ "Onboarding dibatalkan"
    assert Onboarding.get_onboarding(ctx.onboarding.id).status == "dibatalkan"
  end

  test "template: tambah/ubah/nonaktifkan/hapus tugas, view saja ditolak", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/onboarding/template")

    assert html =~ "Kontrak kerja"
    assert html =~ "Tugas Template (12)"

    html =
      view
      |> element("#onboarding-template-task-form")
      |> render_submit(%{
        task: %{
          title: "Serah terima loker",
          assignee_kind: "label",
          assignee_label: "Gudang APD",
          kind: "manual",
          due_offset_days: "1",
          sort_order: "13",
          applies_to_statuses: ["", "tetap"]
        }
      })

    assert html =~ "Serah terima loker"
    assert html =~ "Tugas Template (13)"

    task =
      Onboarding.default_template().tasks
      |> Enum.find(&(&1.title == "Serah terima loker"))

    assert task.applies_to_statuses == ["tetap"]

    html =
      view
      |> element("#onboarding-template-task-#{task.id} button", "Nonaktifkan")
      |> render_click()

    assert html =~ "Nonaktif"

    html =
      view
      |> element("#onboarding-template-task-#{task.id} button", "Hapus")
      |> render_click()

    refute html =~ "Serah terima loker"

    viewer = user_with_permissions_fixture(["onboarding.view"])
    conn = log_in_user(ctx.conn, viewer)
    {:ok, _view, html} = live(conn, ~p"/hr/onboarding")
    refute html =~ "Mulai Onboarding Manual"
    refute html =~ "Template Checklist"

    assert {:error, {:redirect, %{to: "/hr/onboarding"}}} =
             live(conn, ~p"/hr/onboarding/template")
  end

  test "Onboarding Saya: checklist sendiri, centang tugas karyawan, menu hanya saat berjalan",
       ctx do
    {:ok, _} =
      Onboarding.create_template_task(ctx.hr, ctx.template, %{
        "title" => "Isi data darurat",
        "assignee_kind" => "karyawan",
        "sort_order" => "13"
      })

    # Onboarding berjalan lama tidak berubah; buat karyawan kedua
    # dengan tugas karyawan di snapshotnya.
    second =
      employee_with_account(%{
        name: "Kedua UI",
        supervisor_id: ctx.supervisor.employee.id,
        department_id: ctx.department.id,
        hire_date: ctx.today
      })

    {:ok, second_onboarding} = Onboarding.start_onboarding(ctx.hr, second.employee.id, %{})
    karyawan_task = task_by_title(second_onboarding, "data darurat")

    conn = log_in_user(ctx.conn, second.user)
    {:ok, view, html} = live(conn, ~p"/onboarding-saya")

    assert html =~ "Onboarding Saya"
    assert html =~ "Isi data darurat"
    assert has_element?(view, "#onboarding-task-complete-#{karyawan_task.id}")

    html =
      view
      |> element("#onboarding-task-complete-#{karyawan_task.id}")
      |> render_submit(%{task_id: to_string(karyawan_task.id), note: ""})

    assert html =~ "Tugas ditandai selesai"

    # Karyawan tanpa onboarding berjalan: kosong + tanpa menu.
    other = employee_with_account(%{name: "Lama UI"})
    conn = log_in_user(ctx.conn, other.user)
    {:ok, _view, html} = live(conn, ~p"/onboarding-saya")
    assert html =~ "Tidak ada onboarding berjalan"
    refute html =~ ~s(href="/onboarding-saya")

    # Tanpa login ditolak.
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(ctx.conn, ~p"/onboarding-saya")
  end

  test "Onboarding Bawahan: atasan centang tugas atasan, orang lain kosong", ctx do
    conn = log_in_user(ctx.conn, ctx.supervisor.user)
    {:ok, view, html} = live(conn, ~p"/atasan/onboarding")

    assert html =~ "Baru Uji"
    atasan_task = task_by_title(ctx.onboarding, "Pengenalan K3")

    html =
      view
      |> element("#onboarding-task-complete-#{atasan_task.id}")
      |> render_submit(%{task_id: to_string(atasan_task.id), note: ""})

    assert html =~ "Tugas ditandai selesai"

    other_supervisor = employee_with_account(%{name: "Atasan Lain UI"}, "atasan")
    conn = log_in_user(ctx.conn, other_supervisor.user)
    {:ok, _view, html} = live(conn, ~p"/atasan/onboarding")
    assert html =~ "Tidak ada bawahan langsung"
    refute html =~ "Baru Uji"
  end

  test "privasi URL langsung: karyawan lain + tanpa permission ditolak detail/daftar", ctx do
    other = employee_with_account(%{name: "Penyusup UI"})
    conn = log_in_user(ctx.conn, other.user)

    assert {:error, {:redirect, %{to: "/"}}} =
             live(conn, ~p"/hr/onboarding/#{ctx.onboarding.id}")

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/hr/onboarding")

    # Pemilik + atasan + penunjuk boleh membuka detail.
    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/hr/onboarding/#{ctx.onboarding.id}")
    assert html =~ "Baru Uji"
    # Alasan/catatan HR tidak tampil ke karyawan.
    refute html =~ "Alasan dilewati"

    buddy = employee_with_account(%{name: "Buddy UI"})
    buddy_task = task_by_title(ctx.onboarding, "Buddy/mentor")
    {:ok, _} = Onboarding.assign_task_user(ctx.hr, buddy_task.id, buddy.user.id)

    conn = log_in_user(ctx.conn, buddy.user)
    {:ok, _view, html} = live(conn, ~p"/hr/onboarding/#{ctx.onboarding.id}")
    assert html =~ "Buddy/mentor ditunjuk"
  end

  test "panel dashboard + halaman karyawan + menu sidebar, bottom nav tetap 6", ctx do
    soon =
      Hris.EmployeesFixtures.employee_fixture(%{
        name: "Mulai Besok UI",
        department_id: ctx.department.id,
        hire_date: Date.add(ctx.today, 2)
      })

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, _view, html} = live(conn, ~p"/hr")

    assert html =~ "dashboard-onboarding"
    assert html =~ "Baru Uji"
    assert html =~ "Mulai Besok UI"
    assert html =~ "onboarding belum dimulai"

    {:ok, _view, html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.employee.id}")
    assert html =~ "employee-onboarding"
    assert html =~ "Lihat checklist"

    {:ok, _view, html} = live(conn, ~p"/hr/karyawan/#{soon.id}")
    assert html =~ "belum pernah onboarding"
    assert html =~ "Mulai Onboarding"

    # Menu HR onboarding tampil; bottom nav karyawan tetap 6.
    assert html =~ ~s(href="/hr/onboarding")
    bottom_nav = html |> String.split("employee-bottom-nav") |> List.last()
    assert bottom_nav =~ "grid-cols-6"
    refute bottom_nav =~ "Onboarding"

    # Karyawan berjalan melihat menu Onboarding Saya di sidebar.
    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/beranda-saya")
    assert html =~ ~s(href="/onboarding-saya")
  end

  test "laporan controller: permission ganda + audit sebelum kirim", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    conn = get(conn, "/hr/laporan/onboarding?format=csv&dataset=daftar")
    assert response(conn, 200) =~ "Baru Uji"
    assert [%{report: "onboarding"}] = Reports.list_export_logs(1)

    # reports.export saja tanpa onboarding.view ditolak.
    exporter = user_with_permissions_fixture(["reports.export"])
    conn = log_in_user(ctx.conn, exporter)
    conn = get(conn, "/hr/laporan/onboarding?format=csv&dataset=daftar")
    assert redirected_to(conn) == "/"

    # onboarding.view saja tanpa reports.export ditolak.
    viewer = user_with_permissions_fixture(["onboarding.view"])
    conn = log_in_user(ctx.conn, viewer)
    conn = get(conn, "/hr/laporan/onboarding?format=csv&dataset=daftar")
    assert redirected_to(conn) == "/"
  end

  test "form konversi rekrutmen: checkbox mulai onboarding tercentang default", ctx do
    opening = Hris.RecruitmentFixtures.opened_opening_fixture(ctx.hr)

    application =
      Hris.RecruitmentFixtures.application_fixture(opening)
      |> then(&Hris.RecruitmentFixtures.advance_to(ctx.hr, &1, "offer"))

    {:ok, offer} =
      Hris.Recruitment.create_offer(ctx.hr, application, %{
        "start_on" => Date.to_iso8601(ctx.today)
      })

    {:ok, _accepted} = Hris.Recruitment.decide_offer(ctx.hr, offer, "diterima")

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/rekrutmen/lamaran/#{application.id}")

    assert html =~ "Mulai onboarding karyawan baru"
    assert has_element?(view, "#application-convert-form input[type=checkbox][checked]")
  end
end
