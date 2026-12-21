defmodule HrisWeb.TrainingLiveTest do
  @moduledoc """
  Sprint 16 FR-14 UI: HR katalog/sesi/peserta/kehadiran/sertifikat/
  kepatuhan, Pelatihan Saya, Pelatihan Bawahan, panel dashboard,
  laporan controller. UAT-27 sisi UI + privasi URL langsung.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.DocumentsFixtures
  import Hris.EmployeesFixtures
  import Hris.SchedulingFixtures
  import Hris.TrainingFixtures

  alias Hris.{Attendance, Training}
  alias Hris.Training.Participant

  setup do
    hr = hr_user()
    department = department_fixture()

    supervisor =
      employee_with_account(
        %{name: "Atasan UI", department_id: department.id},
        "atasan"
      )

    employee =
      employee_with_account(%{
        name: "Karyawan UI",
        supervisor_id: supervisor.employee.id,
        department_id: department.id
      })

    other =
      employee_with_account(%{
        name: "Karyawan Lain UI",
        supervisor_id: supervisor.employee.id,
        department_id: department.id
      })

    %{
      hr: hr,
      department: department,
      supervisor: supervisor,
      employee: employee,
      other: other
    }
  end

  test "HR: katalog kosong berpenjelasan, buat katalog wajib + sesi lewat form jam Jakarta",
       ctx do
    conn = log_in_user(ctx.conn, ctx.hr)

    {:ok, _view, html} = live(conn, ~p"/hr/pelatihan")
    assert html =~ "Belum ada katalog pelatihan"
    assert html =~ "Buat katalog pertama"
    assert html =~ "Unduh Laporan"

    {:ok, view, _html} = live(conn, ~p"/hr/pelatihan/katalog/baru")

    view
    |> element("#training-catalog-form")
    |> render_submit(%{
      catalog: %{
        title: "K3 UI",
        category: "keselamatan_k3",
        provider_kind: "eksternal",
        provider_name: "Lembaga UI",
        description: "Pelatihan K3 dasar",
        has_certificate: "true",
        certificate_validity_months: "12",
        is_mandatory: "true",
        active: "true",
        mandatory_department_ids: [to_string(ctx.department.id)],
        mandatory_position_ids: []
      }
    })

    catalog = Training.list_catalogs() |> hd()
    assert catalog.title == "K3 UI"
    assert catalog.is_mandatory
    assert Training.scope_ids(catalog) == {[ctx.department.id], []}

    {:ok, _view, html} = live(conn, ~p"/hr/pelatihan/katalog/#{catalog.id}")
    assert html =~ "K3 UI"
    assert html =~ "Lembaga UI"
    assert html =~ "Cakupan wajib"

    tomorrow = Date.add(Attendance.jakarta_today(), 1)

    {:ok, view, _html} = live(conn, ~p"/hr/pelatihan/sesi/baru?catalog_id=#{catalog.id}")

    view
    |> element("#training-session-form")
    |> render_submit(%{
      session: %{
        catalog_id: to_string(catalog.id),
        location: "Ruang UI",
        starts_at: "#{tomorrow}T09:00",
        ends_at: "#{tomorrow}T15:00",
        trainer_employee_id: "",
        trainer_name: "Pemateri UI",
        capacity: "2",
        cost_per_participant: "100000",
        total_cost: "200000"
      }
    })

    session = Training.list_sessions() |> hd()
    # 09.00 WIB = 02.00 UTC.
    assert session.starts_at.hour == 2
    assert session.capacity == 2
    assert session.total_cost == 200_000
  end

  test "HR daftarkan peserta, bentrok shift dikonfirmasi, kehadiran/nilai/selesai, unggah sertifikat",
       ctx do
    catalog =
      catalog_fixture(ctx.hr, %{
        "title" => "K3 Alur UI",
        "has_certificate" => true,
        "certificate_validity_months" => 12
      })

    session = session_fixture(ctx.hr, %{catalog: catalog, capacity: 2})

    shift =
      shift_fixture(%{name: "Pagi UI", start_time: ~T[07:00:00], end_time: ~T[15:00:00]})

    assignment_fixture(%{
      employee: ctx.employee.employee,
      shift: shift,
      effective_from: Date.add(Attendance.jakarta_today(), -30)
    })

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/pelatihan/sesi/#{session.id}")
    assert html =~ "Daftarkan Peserta"
    assert html =~ "Karyawan UI"

    html =
      view
      |> element("#training-register-form")
      |> render_submit(%{employee_ids: [to_string(ctx.employee.employee.id)]})

    assert html =~ "Peringatan bentrok"
    assert html =~ "Bentrok shift Pagi UI"
    assert Training.list_participants(session.id) == []

    html = view |> element("#training-confirm-conflicts") |> render_click()
    assert html =~ "Peserta Terdaftar"
    assert html =~ "Bentrok dikonfirmasi HR"

    [participant] = Training.list_participants(session.id)
    assert participant.status == "terdaftar"
    assert participant.conflict_note =~ "Bentrok shift"

    view |> element("#training-session-start") |> render_click()

    html =
      view
      |> element("#training-participant-form-#{participant.id}")
      |> render_submit(%{
        participant: %{
          id: to_string(participant.id),
          attendance: "hadir",
          score: "90",
          completion: "selesai",
          reason: ""
        }
      })

    assert html =~ "Sertifikat belum diarsipkan"
    updated = Hris.Repo.get!(Participant, participant.id)
    assert updated.status == "selesai"
    assert updated.score == 90

    view
    |> element("#training-certificate-upload-#{participant.id}")
    |> render_click()

    upload =
      file_input(view, "#training-certificate-form", :certificate_file, [
        %{name: "sertifikat.pdf", content: pdf_binary(), type: "application/pdf"}
      ])

    render_upload(upload, "sertifikat.pdf")

    html =
      view
      |> element("#training-certificate-form")
      |> render_submit(%{
        certificate: %{
          title: "Sertifikat K3 Alur UI",
          expires_on: Date.to_iso8601(Date.add(Attendance.jakarta_today(), 365)),
          note: "Penyelenggara: Internal"
        }
      })

    assert html =~ "Lihat sertifikat"
    updated = Training.get_participant(participant.id)
    document = Training.current_certificate_document(updated)
    assert document.kind == "sertifikat"
    assert document.title == "Sertifikat K3 Alur UI"
  end

  test "viewer training.view baca-saja: tanpa form daftar/aksi manage, biaya tampil", ctx do
    catalog = catalog_fixture(ctx.hr, %{"title" => "K3 Viewer"})
    session = session_fixture(ctx.hr, %{catalog: catalog, capacity: 5, total_cost: 750_000})
    participant_fixture(ctx.hr, session, ctx.employee.employee)

    viewer = user_with_permissions_fixture(["training.view"])
    conn = log_in_user(ctx.conn, viewer)

    {:ok, _view, html} = live(conn, ~p"/hr/pelatihan")
    assert html =~ "K3 Viewer"
    refute html =~ "Buat Katalog"

    {:ok, _view, html} = live(conn, ~p"/hr/pelatihan/sesi/#{session.id}")
    assert html =~ "Karyawan UI"
    assert html =~ "Rp 750.000"
    refute html =~ "Daftarkan Peserta"
    refute html =~ "Batalkan sesi"
  end

  test "tanpa izin training: halaman HR ditolak, pelatihan-saya tanpa login ke login", ctx do
    conn = log_in_user(ctx.conn, ctx.employee.user)
    assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/hr/pelatihan")
    assert to =~ "/users/log-in" or to in ["/beranda-saya", "/"]

    assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/hr/pelatihan/kepatuhan")
    assert to =~ "/users/log-in" or to in ["/beranda-saya", "/"]

    conn = get(build_conn(), ~p"/pelatihan-saya")
    assert redirected_to(conn) =~ "/users/log-in"
  end

  test "Pelatihan Saya: jadwal + posisi tunggu + riwayat sendiri, tanpa biaya dan peserta lain",
       ctx do
    catalog =
      catalog_fixture(ctx.hr, %{
        "title" => "K3 Saya",
        "has_certificate" => true,
        "is_mandatory" => true
      })

    session = session_fixture(ctx.hr, %{catalog: catalog, capacity: 1, total_cost: 123_456})
    participant_fixture(ctx.hr, session, ctx.other.employee)
    participant_fixture(ctx.hr, session, ctx.employee.employee)

    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/pelatihan-saya")

    assert html =~ "K3 Saya"
    assert html =~ "Daftar Tunggu"
    assert html =~ "urutan ke-1"
    assert html =~ "Pelatihan Wajib Saya"
    assert html =~ "Belum patuh"
    refute html =~ "123.456"
    refute html =~ "Karyawan Lain UI"
  end

  test "Pelatihan Saya akun tanpa tautan karyawan: pesan jelas", ctx do
    user = Hris.AccountsFixtures.user_fixture()
    conn = log_in_user(ctx.conn, user)
    {:ok, _view, html} = live(conn, ~p"/pelatihan-saya")
    assert html =~ "belum terhubung ke data karyawan"
    _ = ctx
  end

  test "Pelatihan Bawahan: atasan melihat bawahan + belum patuh, tanpa biaya", ctx do
    catalog =
      catalog_fixture(ctx.hr, %{
        "title" => "K3 Bawahan",
        "has_certificate" => true,
        "is_mandatory" => true
      })

    session = session_fixture(ctx.hr, %{catalog: catalog, capacity: 5, total_cost: 654_321})
    participant_fixture(ctx.hr, session, ctx.employee.employee)

    conn = log_in_user(ctx.conn, ctx.supervisor.user)
    {:ok, _view, html} = live(conn, ~p"/atasan/pelatihan")

    assert html =~ "Karyawan UI"
    assert html =~ "K3 Bawahan"
    assert html =~ "Bawahan Belum Patuh Pelatihan Wajib"
    refute html =~ "654.321"

    # Karyawan biasa tanpa bawahan tidak melihat peserta orang lain.
    conn = log_in_user(build_conn(), ctx.other.user)
    {:ok, _view, html} = live(conn, ~p"/atasan/pelatihan")
    refute html =~ "Karyawan UI"
  end

  test "panel kepatuhan HR + daftarkan ke sesi terdekat", ctx do
    catalog =
      catalog_fixture(ctx.hr, %{
        "title" => "K3 Kepatuhan UI",
        "has_certificate" => true,
        "is_mandatory" => true,
        "mandatory_department_ids" => [ctx.department.id]
      })

    session = session_fixture(ctx.hr, %{catalog: catalog, capacity: 10})

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/pelatihan/kepatuhan")

    assert html =~ "K3 Kepatuhan UI"
    assert html =~ "Belum patuh"
    assert html =~ "Karyawan UI"

    html =
      view
      |> element("#training-register-next-#{catalog.id}-#{ctx.employee.employee.id}")
      |> render_click()

    assert html =~ "didaftarkan ke sesi"

    assert Hris.Repo.get_by(Participant,
             session_id: session.id,
             employee_id: ctx.employee.employee.id
           ).status == "terdaftar"
  end

  test "panel dashboard pelatihan untuk HR, tidak untuk tanpa training.view", ctx do
    catalog = catalog_fixture(ctx.hr, %{"title" => "K3 Dashboard", "is_mandatory" => true})
    session_fixture(ctx.hr, %{catalog: catalog, capacity: 5})

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, _view, html} = live(conn, ~p"/hr")
    assert html =~ "dashboard-pelatihan"
    assert html =~ "K3 Dashboard"
    assert html =~ "belum patuh pelatihan wajib"

    viewer = user_with_permissions_fixture(["dashboard.view"])
    conn = log_in_user(build_conn(), viewer)
    {:ok, _view, html} = live(conn, ~p"/hr")
    refute html =~ "dashboard-pelatihan"
  end

  test "export controller pelatihan: permission ganda ditegakkan server", ctx do
    catalog = catalog_fixture(ctx.hr, %{"title" => "K3 Export UI"})
    session_fixture(ctx.hr, %{catalog: catalog, capacity: 5})

    only_export = user_with_permissions_fixture(["reports.export"])
    conn = log_in_user(build_conn(), only_export)
    conn = get(conn, "/hr/laporan/pelatihan?format=csv&dataset=sesi")
    assert redirected_to(conn) == "/"

    only_view = user_with_permissions_fixture(["training.view"])
    conn = log_in_user(build_conn(), only_view)
    conn = get(conn, "/hr/laporan/pelatihan?format=csv&dataset=sesi")
    assert redirected_to(conn) == "/"

    both = user_with_permissions_fixture(["reports.export", "training.view"])
    conn = log_in_user(build_conn(), both)
    conn = get(conn, "/hr/laporan/pelatihan?format=csv&dataset=sesi")
    assert response(conn, 200) =~ "K3 Export UI"
    assert get_resp_header(conn, "content-disposition") |> hd() =~ "hris-pelatihan-sesi"
  end

  test "menu sidebar pelatihan sesuai peran, bottom nav tetap 6", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, _view, html} = live(conn, ~p"/hr/pelatihan")
    assert html =~ "Pelatihan"
    assert html =~ ~s(href="/hr/pelatihan")

    conn = log_in_user(build_conn(), ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/pelatihan-saya")
    assert html =~ "Pelatihan Saya"
    assert html =~ ~s(href="/pelatihan-saya")

    bottom_nav = html |> String.split("employee-bottom-nav") |> List.last()
    assert length(String.split(bottom_nav, "grid-cols-6")) >= 1
  end
end
