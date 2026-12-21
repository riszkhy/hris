defmodule HrisWeb.DocumentControllerTest do
  @moduledoc """
  Sprint 13 FR-11 controller berkas `/dokumen/:id` (UAT-19/UAT-20):
  inline vs attachment, header private/no-store + nosniff, audit
  sebelum kirim, URL langsung pihak tak berhak 403, terhapus/
  tidak ada/berkas hilang 404.
  """
  use HrisWeb.ConnCase, async: false

  import Ecto.Query

  import Hris.DocumentsFixtures
  import Hris.EmployeesFixtures

  alias Hris.Attendance.Storage
  alias Hris.Documents
  alias Hris.Documents.AccessLog
  alias Hris.Repo

  setup do
    hr = user_with_role_fixture("hr")
    owner_user = user_with_role_fixture("karyawan")
    supervisor_user = user_with_role_fixture("atasan")
    supervisor = employee_fixture(%{name: "Atasan Controller", user_id: supervisor_user.id})

    employee =
      employee_fixture(%{
        name: "Pemilik Controller",
        status: "kontrak",
        user_id: owner_user.id,
        supervisor_id: supervisor.id
      })

    kontrak = document_fixture(hr, employee, %{"kind" => "kontrak"}, pdf_file("kontrak saya.pdf"))
    ktp = document_fixture(hr, employee, %{"kind" => "ktp"}, pdf_file("ktp.pdf"))

    %{
      hr: hr,
      owner_user: owner_user,
      supervisor_user: supervisor_user,
      employee: employee,
      kontrak: kontrak,
      ktp: ktp
    }
  end

  test "UAT-19: pemilik membuka inline, header aman, audit lihat tertulis", ctx do
    conn = ctx.conn |> log_in_user(ctx.owner_user) |> get(~p"/dokumen/#{ctx.kontrak.id}")

    assert response(conn, 200) == pdf_binary()
    assert response_content_type(conn, :pdf) =~ "application/pdf"
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "content-disposition") == ["inline"]

    assert [log] = Repo.all(from l in AccessLog, where: l.action == "lihat")
    assert log.actor_id == ctx.owner_user.id
    assert log.employee_document_id == ctx.kontrak.id
    assert log.kind == "kontrak"
  end

  test "unduh=1 attachment nama berkas asli bersih + audit unduh", ctx do
    conn =
      ctx.conn |> log_in_user(ctx.hr) |> get(~p"/dokumen/#{ctx.kontrak.id}?unduh=1")

    assert response(conn, 200) == pdf_binary()
    [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ ~s(attachment; filename="kontrak saya.pdf")

    assert [log] = Repo.all(from l in AccessLog, where: l.action == "unduh")
    assert log.actor_id == ctx.hr.id
  end

  test "UAT-19: karyawan lain URL langsung 403, tanpa audit akses", ctx do
    other = user_with_role_fixture("karyawan")
    conn = ctx.conn |> log_in_user(other) |> get(~p"/dokumen/#{ctx.kontrak.id}")

    assert response(conn, 403) =~ "hanya untuk HR"

    assert Repo.aggregate(from(l in AccessLog, where: l.action in ["lihat", "unduh"]), :count) ==
             0
  end

  test "atasan: kontrak boleh, KTP 403 (OI-19)", ctx do
    conn = ctx.conn |> log_in_user(ctx.supervisor_user) |> get(~p"/dokumen/#{ctx.kontrak.id}")
    assert response(conn, 200) == pdf_binary()

    conn = build_conn() |> log_in_user(ctx.supervisor_user) |> get(~p"/dokumen/#{ctx.ktp.id}")
    assert response(conn, 403)
  end

  test "UAT-20: versi lama tetap bisa dibuka pihak berhak sesudah ganti", ctx do
    {:ok, v2} =
      Documents.replace_version(ctx.hr, ctx.kontrak, %{}, pdf_file("kontrak-baru.pdf"))

    conn = ctx.conn |> log_in_user(ctx.owner_user) |> get(~p"/dokumen/#{ctx.kontrak.id}")
    assert response(conn, 200) == pdf_binary()

    conn = build_conn() |> log_in_user(ctx.owner_user) |> get(~p"/dokumen/#{v2.id}")
    assert response(conn, 200) == pdf_binary()
  end

  test "dokumen terhapus 404 untuk semua termasuk HR; id tidak valid 404 bukan 500", ctx do
    {:ok, _deleted} = Documents.delete(ctx.hr, ctx.ktp, "uji hapus controller")

    conn = ctx.conn |> log_in_user(ctx.hr) |> get(~p"/dokumen/#{ctx.ktp.id}")
    assert response(conn, 404)

    conn = build_conn() |> log_in_user(ctx.hr) |> get("/dokumen/bukan-angka")
    assert response(conn, 404)

    conn = build_conn() |> log_in_user(ctx.hr) |> get("/dokumen/999999999")
    assert response(conn, 404)
  end

  test "berkas hilang di storage: 404 jujur, audit percobaan sah tetap tercatat", ctx do
    :ok = Storage.delete(ctx.kontrak.storage_key)

    conn = ctx.conn |> log_in_user(ctx.hr) |> get(~p"/dokumen/#{ctx.kontrak.id}")
    assert response(conn, 404) =~ "tidak ditemukan di storage"
    assert Repo.aggregate(from(l in AccessLog, where: l.action == "lihat"), :count) == 1
  end

  test "belum login diarahkan login", ctx do
    conn = get(ctx.conn, ~p"/dokumen/#{ctx.kontrak.id}")
    assert redirected_to(conn) =~ "/users/log-in"
  end
end
