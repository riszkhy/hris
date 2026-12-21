defmodule HrisWeb.DocumentsLiveTest do
  @moduledoc """
  Sprint 13 FR-11 UI dokumen: halaman HR per karyawan (upload/
  ganti/hapus, murni baca tanpa manage, terkunci tanpa permission),
  Dokumen Saya, Dokumen Bawahan atasan, panel dashboard, audit
  Setting, banner storage produksi. UAT-19/UAT-20 sisi UI.
  """
  use HrisWeb.ConnCase, async: false

  import Ecto.Query

  import Phoenix.LiveViewTest
  import Hris.DocumentsFixtures
  import Hris.EmployeesFixtures

  alias Hris.Documents
  alias Hris.Repo
  alias Hris.Documents.EmployeeDocument

  setup do
    hr = user_with_role_fixture("hr")
    owner_user = user_with_role_fixture("karyawan")
    supervisor_user = user_with_role_fixture("atasan")
    supervisor = employee_fixture(%{name: "Atasan UI", user_id: supervisor_user.id})

    employee =
      employee_fixture(%{
        name: "Karyawan UI",
        status: "kontrak",
        user_id: owner_user.id,
        supervisor_id: supervisor.id
      })

    %{
      hr: hr,
      owner_user: owner_user,
      supervisor_user: supervisor_user,
      supervisor: supervisor,
      employee: employee
    }
  end

  test "HR upload dokumen lewat UI, tampil berlaku + kelengkapan berubah", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.id}/dokumen")

    assert html =~ "Dokumen Karyawan UI"
    assert has_element?(view, "#document-completeness")
    assert render(view) =~ "0/4 terpenuhi"
    assert has_element?(view, "#document-upload-form")

    upload =
      file_input(view, "#document-upload-form", :document_file, [
        %{name: "kontrak.pdf", content: pdf_binary(), type: "application/pdf"}
      ])

    render_upload(upload, "kontrak.pdf")

    view
    |> form("#document-upload-form", %{
      document: %{kind: "kontrak", title: "", expires_on: "2027-12-21", note: ""}
    })
    |> render_submit()

    assert render(view) =~ "tersimpan"
    assert render(view) =~ "1/4 terpenuhi"
    assert has_element?(view, "#document-list article")
    assert Repo.aggregate(EmployeeDocument, :count) == 1
  end

  test "HR ganti versi + hapus beralasan lewat UI (UAT-20)", ctx do
    document = document_fixture(ctx.hr, ctx.employee, %{"kind" => "kontrak"})

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, _html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.id}/dokumen")

    view |> element("#replace-document-#{document.id}") |> render_click()
    assert has_element?(view, "#document-replace-form")

    upload =
      file_input(view, "#document-replace-form", :replace_file, [
        %{name: "kontrak-baru.pdf", content: pdf_binary(), type: "application/pdf"}
      ])

    render_upload(upload, "kontrak-baru.pdf")

    view
    |> form("#document-replace-form", %{
      replace_document: %{title: "Perpanjangan", expires_on: "2027-12-21", note: ""}
    })
    |> render_submit()

    assert render(view) =~ "v2"
    assert render(view) =~ "Versi lama"
    assert Documents.get_document(document.id).is_current == false

    [current] =
      Repo.all(from d in EmployeeDocument, where: d.is_current == true and is_nil(d.deleted_at))

    view |> element("#delete-document-#{current.id}") |> render_click()
    assert has_element?(view, "#document-delete-form")
    assert render(view) =~ "tidak punya versi berlaku"

    view
    |> form("#document-delete-form", %{reason: "salah upload"})
    |> render_submit()

    assert render(view) =~ "dihapus dengan alasan tercatat"
    assert Documents.get_document(current.id).deleted_at
  end

  test "view-saja: halaman murni baca tanpa form upload/ganti/hapus", ctx do
    document_fixture(ctx.hr, ctx.employee, %{"kind" => "ktp"})
    viewer = user_with_permissions_fixture(["documents.view"])

    conn = log_in_user(ctx.conn, viewer)
    {:ok, view, _html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.id}/dokumen")

    assert has_element?(view, "#document-list article")
    refute has_element?(view, "#document-upload-form")
    refute has_element?(view, "[id^='replace-document-']")
    refute has_element?(view, "[id^='delete-document-']")
  end

  test "tanpa permission dokumen halaman HR terkunci server-side", ctx do
    karyawan = user_with_role_fixture("karyawan")
    conn = log_in_user(ctx.conn, karyawan)

    assert {:error, {:redirect, %{to: "/", flash: flash}}} =
             live(conn, ~p"/hr/karyawan/#{ctx.employee.id}/dokumen")

    assert flash["error"] =~ "tidak memiliki izin"
  end

  test "detail karyawan: tautan Dokumen + badge kelengkapan untuk HR", ctx do
    document_fixture(ctx.hr, ctx.employee, %{"kind" => "ktp"})

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, _html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.id}")

    assert has_element?(view, "#employee-documents-link")
    assert render(view) =~ "1/4 terpenuhi"
    assert render(view) =~ "kurang"
  end

  test "Dokumen Saya: hanya milik sendiri, tanpa upload, kelengkapan tampil", ctx do
    document_fixture(ctx.hr, ctx.employee, %{"kind" => "ktp"})
    other_employee = employee_fixture(%{name: "Orang Lain"})
    document_fixture(ctx.hr, other_employee, %{"kind" => "ktp"}, pdf_file("ktp-lain.pdf"))

    conn = log_in_user(ctx.conn, ctx.owner_user)
    {:ok, view, html} = live(conn, ~p"/dokumen-saya")

    assert html =~ "Dokumen Saya"
    assert render(view) =~ "1/4 terpenuhi"
    assert render(view) =~ "Kurang:"
    refute render(view) =~ "ktp-lain.pdf"
    refute has_element?(view, "#document-upload-form")
    assert has_element?(view, "#my-document-list article")
  end

  test "Dokumen Saya akun belum terhubung: pesan jelas", ctx do
    user = user_with_role_fixture("karyawan")
    conn = log_in_user(ctx.conn, user)
    {:ok, view, _html} = live(conn, ~p"/dokumen-saya")

    assert has_element?(view, "#no-employee-record")
    assert render(view) =~ "belum terhubung ke data karyawan"
  end

  test "atasan: hanya kontrak/sertifikat bawahan, KTP tidak dirender, murni baca", ctx do
    document_fixture(
      ctx.hr,
      ctx.employee,
      %{"kind" => "kontrak"},
      pdf_file("kontrak-bawahan.pdf")
    )

    document_fixture(ctx.hr, ctx.employee, %{"kind" => "ktp"}, pdf_file("ktp-bawahan.pdf"))

    document_fixture(
      ctx.hr,
      ctx.employee,
      %{"kind" => "sertifikat", "title" => "K3"},
      pdf_file("sertifikat-bawahan.pdf")
    )

    conn = log_in_user(ctx.conn, ctx.supervisor_user)
    {:ok, view, html} = live(conn, ~p"/atasan/dokumen")

    assert html =~ "Dokumen Bawahan"
    assert render(view) =~ "kontrak-bawahan.pdf"
    assert render(view) =~ "sertifikat-bawahan.pdf"
    refute render(view) =~ "ktp-bawahan.pdf"
    refute has_element?(view, "#document-upload-form")
    refute has_element?(view, "[id^='delete-document-']")
  end

  test "atasan tanpa bawahan: pesan jelas", ctx do
    user = user_with_role_fixture("atasan")
    employee_fixture(%{name: "Bukan Atasan", user_id: user.id})

    conn = log_in_user(ctx.conn, user)
    {:ok, view, _html} = live(conn, ~p"/atasan/dokumen")

    assert has_element?(view, "#no-subordinates")
  end

  test "panel dashboard hanya dengan documents.view", ctx do
    today = Hris.Attendance.jakarta_today()
    expires = today |> Date.add(10) |> Date.to_iso8601()

    document_fixture(ctx.hr, ctx.employee, %{"kind" => "kontrak", "expires_on" => expires})

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, _html} = live(conn, ~p"/hr")
    assert has_element?(view, "#dashboard-dokumen")
    assert render(view) =~ "Karyawan UI"
    assert render(view) =~ "10 hari lagi"

    dashboard_only = user_with_permissions_fixture(["dashboard.view"])
    conn = build_conn() |> log_in_user(dashboard_only)
    {:ok, view, _html} = live(conn, ~p"/hr")
    refute has_element?(view, "#dashboard-dokumen")
  end

  test "audit Setting menampilkan Akses Dokumen", ctx do
    document_fixture(ctx.hr, ctx.employee, %{"kind" => "ktp"})
    admin = user_with_role_fixture("system_admin")

    conn = log_in_user(ctx.conn, admin)
    {:ok, view, html} = live(conn, ~p"/setting/audit")

    assert html =~ "Akses Dokumen"
    assert has_element?(view, "#document-logs-table")
    assert render(view) =~ "Karyawan UI"
    assert render(view) =~ "Upload"
  end

  test "banner storage tampil di produksi belum S3 (halaman HR + Dokumen Saya)", ctx do
    previous_env = Application.get_env(:hris, :env)
    Application.put_env(:hris, :env, :prod)
    on_exit(fn -> Application.put_env(:hris, :env, previous_env) end)

    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, view, _html} = live(conn, ~p"/hr/karyawan/#{ctx.employee.id}/dokumen")
    assert has_element?(view, "#document-storage-warning")
    assert render(view) =~ "upload dokumen diblokir"

    conn = build_conn() |> log_in_user(ctx.owner_user)
    {:ok, view, _html} = live(conn, ~p"/dokumen-saya")
    assert has_element?(view, "#document-storage-warning")
  end
end
