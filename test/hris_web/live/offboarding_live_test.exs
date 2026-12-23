defmodule HrisWeb.OffboardingLiveTest do
  @moduledoc """
  Sprint 18 FR-16 UI: daftar/detail/template HR, Offboarding
  Saya, Offboarding Bawahan, panel dashboard + halaman karyawan,
  menu sidebar/bottom nav, laporan controller, privasi URL
  langsung + sensitivitas rincian/tugas. UAT-31/UAT-32 sisi UI.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.DocumentsFixtures, only: [user_with_permissions_fixture: 1]
  import Hris.OffboardingFixtures

  alias Hris.{Offboarding, Reports}

  setup do
    ctx = org()
    offboarding = offboarding_fixture(ctx, %{"exit_reason_detail" => "Rincian rahasia UI"})
    Map.put(ctx, :offboarding, offboarding)
  end

  test "HR daftar: ringkasan, progres, mulai manual + pratinjau peringatan, template, export",
       ctx do
    # Bawahan aktif supaya pratinjau peringatan muncul saat memilih.
    _subordinate =
      employee_with_account(%{name: "Bawahan UI", supervisor_id: ctx.employee.employee.id})

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/offboarding")

    assert html =~ "Keluar Uji"
    assert html =~ "Template Checklist"
    assert html =~ "Unduh Laporan"
    assert has_element?(view, "#offboarding-start-form")
    assert has_element?(view, "#offboarding-summary")

    # Pratinjau peringatan saat karyawan + hari terakhir dipilih.
    html =
      view
      |> element("#offboarding-start-form")
      |> render_change(%{
        start: %{
          employee_id: to_string(ctx.employee.employee.id),
          effective_on: Date.to_iso8601(ctx.effective_on)
        }
      })

    assert html =~ "Peringatan Keterkaitan"
    assert html =~ "Punya bawahan aktif"

    # Filter status selesai -> kosong.
    html =
      view
      |> element("#offboarding-filters")
      |> render_change(%{filters: %{status: "selesai"}})

    assert html =~ "Belum ada offboarding yang cocok"
    assert has_element?(view, "#offboarding-empty")

    # Mulai manual karyawan lain dari daftar.
    other = employee_with_account(%{name: "Manual UI", department_id: ctx.department.id})

    view
    |> element("#offboarding-start-form")
    |> render_submit(%{
      start: %{
        employee_id: to_string(other.employee.id),
        exit_type: "resign",
        effective_on: Date.to_iso8601(ctx.effective_on),
        notice_on: "",
        notify_employee: "true",
        exit_reason_detail: ""
      }
    })

    assert_redirect(
      view,
      ~p"/hr/offboarding/#{Offboarding.latest_for_employee(other.employee.id).id}"
    )
  end

  test "HR detail: rincian sensitif, tindakan HR, centang/lewati, riwayat, batalkan", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/offboarding/#{ctx.offboarding.id}")

    assert html =~ "Checklist Tugas"
    assert html =~ "Otomatis dari data"
    assert html =~ "Penanda Slip Terakhir"
    assert html =~ "Snapshot Sisa Cuti"
    assert html =~ "Rincian rahasia UI"
    assert html =~ "Penyelesaian hak karyawan"
    assert html =~ "Riwayat"

    # Catat snapshot cuti dari detail.
    html =
      view
      |> element("#offboarding-record-leave-form")
      |> render_submit(%{record_leave: %{reason: ""}})

    assert html =~ "Snapshot sisa cuti dicatat"
    assert html =~ "Sisa"

    # Tutup shift dari detail.
    html = view |> element("#offboarding-close-shift") |> render_click()
    assert html =~ "Penugasan shift ditutup"

    # Nonaktifkan akun sebelum hari terakhir tanpa alasan ditolak,
    # beralasan berhasil dan sesi terputus.
    html =
      view
      |> element("#offboarding-deactivate-account-form")
      |> render_submit(%{deactivate_account: %{reason: ""}})

    assert html =~ "wajib beralasan"

    html =
      view
      |> element("#offboarding-deactivate-account-form")
      |> render_submit(%{deactivate_account: %{reason: "Efektif segera"}})

    assert html =~ "Akun dinonaktifkan"

    # Centang tugas HR + lewati beralasan.
    hr_task = task_by_title(ctx.offboarding, "Pengembalian kunci")

    html =
      view
      |> element("#offboarding-task-complete-#{hr_task.id}")
      |> render_submit(%{task_id: to_string(hr_task.id), note: "Kunci kembali"})

    assert html =~ "Tugas ditandai selesai"

    label_task = task_by_title(ctx.offboarding, "APD")

    html =
      view
      |> element("#offboarding-task-skip-#{label_task.id}")
      |> render_submit(%{task_id: to_string(label_task.id), reason: "APD hilang dicatat"})

    assert html =~ "Tugas dilewati"
    assert html =~ "Alasan dilewati: APD hilang dicatat"

    # Batalkan: akun tetap nonaktif.
    html =
      view
      |> element("#offboarding-cancel-form")
      |> render_submit(%{cancel: %{reason: "Batal resign"}})

    assert html =~ "Offboarding dibatalkan"
    assert Offboarding.get_offboarding(ctx.offboarding.id).status == "dibatalkan"
    assert Hris.Accounts.get_user!(ctx.employee.user.id).status == "nonaktif"
  end

  test "template: tambah tugas saring jenis + sensitif, view saja ditolak", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/offboarding/template")

    assert html =~ "Serah terima pekerjaan"
    assert html =~ "Tugas Template (14)"
    assert html =~ "Sensitif — khusus HR"

    html =
      view
      |> element("#offboarding-template-task-form")
      |> render_submit(%{
        task: %{
          title: "Pengembalian loker",
          assignee_kind: "label",
          assignee_label: "Gudang APD",
          kind: "manual",
          due_offset_days: "0",
          sort_order: "15",
          sensitive: "false",
          applies_to_statuses: [""],
          applies_to_exit_types: ["", "resign", "phk"]
        }
      })

    assert html =~ "Pengembalian loker"
    assert html =~ "Tugas Template (15)"

    task =
      Offboarding.default_template().tasks
      |> Enum.find(&(&1.title == "Pengembalian loker"))

    assert task.applies_to_exit_types == ["resign", "phk"]

    html =
      view
      |> element("#offboarding-template-task-#{task.id} button", "Nonaktifkan")
      |> render_click()

    assert html =~ "Nonaktif"

    html =
      view
      |> element("#offboarding-template-task-#{task.id} button", "Hapus")
      |> render_click()

    refute html =~ "Pengembalian loker"

    viewer = user_with_permissions_fixture(["offboarding.view"])
    conn = log_in_user(ctx.conn, viewer)
    {:ok, _view, html} = live(conn, ~p"/hr/offboarding")
    refute html =~ "Mulai Offboarding"
    refute html =~ "Template Checklist"
    # Jenis keluar terlihat view, rincian tidak.
    assert html =~ "Resign"

    assert {:error, {:redirect, %{to: "/hr/offboarding"}}} =
             live(conn, ~p"/hr/offboarding/template")

    {:ok, _view, html} = live(conn, ~p"/hr/offboarding/#{ctx.offboarding.id}")
    refute html =~ "Rincian rahasia UI"
    refute html =~ "Tindakan HR"
  end

  test "Offboarding Saya: tanpa sensitif/jenis, centang tugas karyawan, menu hanya saat dikabari",
       ctx do
    {:ok, _} =
      Offboarding.create_template_task(ctx.hr, ctx.template, %{
        "title" => "Isi formulir keluar",
        "assignee_kind" => "karyawan",
        "sort_order" => "15"
      })

    second =
      employee_with_account(%{
        name: "Kedua UI",
        supervisor_id: ctx.supervisor.employee.id,
        department_id: ctx.department.id
      })

    {:ok, second_off} =
      Offboarding.start_offboarding(ctx.hr, second.employee.id, %{
        "exit_type" => "phk",
        "effective_on" => Date.to_iso8601(ctx.effective_on),
        "exit_reason_detail" => "Rincian PHK UI"
      })

    karyawan_task = task_by_title(second_off, "formulir keluar")

    conn = log_in_user(ctx.conn, second.user)
    {:ok, view, html} = live(conn, ~p"/offboarding-saya")

    assert html =~ "Offboarding Saya"
    assert html =~ "Isi formulir keluar"
    refute html =~ "Penyelesaian hak"
    refute html =~ "Exit interview"
    refute html =~ "Rincian PHK UI"
    refute html =~ "PHK"
    assert has_element?(view, "#offboarding-task-complete-#{karyawan_task.id}")

    html =
      view
      |> element("#offboarding-task-complete-#{karyawan_task.id}")
      |> render_submit(%{task_id: to_string(karyawan_task.id), note: ""})

    assert html =~ "Tugas ditandai selesai"

    # Karyawan tidak dikabari: kosong + tanpa menu.
    quiet =
      employee_with_account(%{name: "Diam UI", supervisor_id: ctx.supervisor.employee.id})

    {:ok, _quiet_off} =
      Offboarding.start_offboarding(ctx.hr, quiet.employee.id, %{
        "exit_type" => "phk",
        "effective_on" => Date.to_iso8601(ctx.effective_on),
        "notify_employee" => "false"
      })

    conn = log_in_user(ctx.conn, quiet.user)
    {:ok, _view, html} = live(conn, ~p"/offboarding-saya")
    assert html =~ "Tidak ada proses keluar berjalan"
    refute html =~ ~s(href="/offboarding-saya")

    # Tanpa login ditolak.
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(ctx.conn, ~p"/offboarding-saya")
  end

  test "Offboarding Bawahan: atasan centang serah terima tanpa sensitif/jenis, orang lain kosong",
       ctx do
    conn = log_in_user(ctx.conn, ctx.supervisor.user)
    {:ok, view, html} = live(conn, ~p"/atasan/offboarding")

    assert html =~ "Keluar Uji"
    refute html =~ "Penyelesaian hak"
    refute html =~ "Rincian rahasia UI"
    refute html =~ "Resign"

    handover = task_by_title(ctx.offboarding, "Serah terima pekerjaan")

    html =
      view
      |> element("#offboarding-task-complete-#{handover.id}")
      |> render_submit(%{task_id: to_string(handover.id), note: ""})

    assert html =~ "Tugas ditandai selesai"

    other_supervisor = employee_with_account(%{name: "Atasan Lain UI"}, "atasan")
    conn = log_in_user(ctx.conn, other_supervisor.user)
    {:ok, _view, html} = live(conn, ~p"/atasan/offboarding")
    assert html =~ "Tidak ada bawahan langsung"
    refute html =~ "Keluar Uji"
  end

  test "privasi URL langsung: karyawan lain ditolak, pemilik/atasan/penunjuk boleh tanpa rincian",
       ctx do
    other = employee_with_account(%{name: "Penyusup UI"})
    conn = log_in_user(ctx.conn, other.user)

    assert {:error, {:redirect, %{to: "/"}}} =
             live(conn, ~p"/hr/offboarding/#{ctx.offboarding.id}")

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/hr/offboarding")

    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/hr/offboarding/#{ctx.offboarding.id}")
    assert html =~ "Keluar Uji"
    refute html =~ "Rincian rahasia UI"
    refute html =~ "Penyelesaian hak"
    refute html =~ "Penanda Slip Terakhir"

    conn = log_in_user(ctx.conn, ctx.supervisor.user)
    {:ok, _view, html} = live(conn, ~p"/hr/offboarding/#{ctx.offboarding.id}")
    assert html =~ "Keluar Uji"
    refute html =~ "Rincian rahasia UI"
    refute html =~ "Penyelesaian hak"

    assignee = employee_with_account(%{name: "Penunjuk UI"})
    handover = task_by_title(ctx.offboarding, "Serah terima pekerjaan")
    {:ok, _} = Offboarding.assign_task_user(ctx.hr, handover.id, assignee.user.id)

    conn = log_in_user(ctx.conn, assignee.user)
    {:ok, _view, html} = live(conn, ~p"/hr/offboarding/#{ctx.offboarding.id}")
    assert html =~ "Serah terima pekerjaan"
    refute html =~ "Rincian rahasia UI"
  end

  test "panel dashboard + halaman karyawan + menu sidebar, bottom nav tetap 6", ctx do
    contract_employee =
      employee_with_account(%{
        name: "Kontrak Habis UI",
        status: "kontrak",
        contract_until: Date.add(ctx.today, 20),
        department_id: ctx.department.id
      })

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, _view, html} = live(conn, ~p"/hr")

    assert html =~ "dashboard-offboarding"
    assert html =~ "Keluar Uji"
    assert html =~ "Kontrak Habis UI"
    assert html =~ "offboarding belum dimulai"
    # Jenis keluar tidak tampil di panel.
    panel = html |> String.split("dashboard-offboarding") |> List.last()
    refute panel =~ "Resign"

    {:ok, _view, html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.employee.id}")
    assert html =~ "employee-offboarding"
    assert html =~ "Lihat checklist"

    {:ok, _view, html} = live(conn, ~p"/hr/karyawan/#{contract_employee.employee.id}")
    assert html =~ "belum pernah offboarding"
    assert html =~ "Mulai Offboarding"

    assert html =~ ~s(href="/hr/offboarding")
    bottom_nav = html |> String.split("employee-bottom-nav") |> List.last()
    assert bottom_nav =~ "grid-cols-6"
    refute bottom_nav =~ "Offboarding"

    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/beranda-saya")
    assert html =~ ~s(href="/offboarding-saya")

    {:ok, _view, html} = live(conn, ~p"/profil-saya")
    assert html =~ "profile-offboarding-link"
  end

  test "laporan controller: permission ganda + audit sebelum kirim, tanpa rincian", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    conn = get(conn, "/hr/laporan/offboarding?format=csv&dataset=daftar")
    body = response(conn, 200)
    assert body =~ "Keluar Uji"
    refute body =~ "Rincian rahasia UI"
    assert [%{report: "offboarding"}] = Reports.list_export_logs(1)

    exporter = user_with_permissions_fixture(["reports.export"])
    conn = log_in_user(ctx.conn, exporter)
    conn = get(conn, "/hr/laporan/offboarding?format=csv&dataset=daftar")
    assert redirected_to(conn) == "/"

    viewer = user_with_permissions_fixture(["offboarding.view"])
    conn = log_in_user(ctx.conn, viewer)
    conn = get(conn, "/hr/laporan/offboarding?format=csv&dataset=daftar")
    assert redirected_to(conn) == "/"
  end
end
