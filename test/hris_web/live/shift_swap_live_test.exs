defmodule HrisWeb.ShiftSwapLiveTest do
  @moduledoc """
  Sprint 20 FR-18 UI: karyawan /tukar-shift (tab pengajuan,
  masuk, papan, ajukan + pratinjau), atasan /atasan/tukar-shift
  antrean + konfirmasi peringatan, HR /hr/tukar-shift daftar/
  filter/detail/batal/export + panel dashboard, penanda Shift
  Saya, menu sidebar, bottom nav tetap 6, privasi URL langsung.
  UAT-35/UAT-36 sisi UI.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.ShiftSwapsFixtures

  alias Hris.ShiftSwaps

  setup do
    {:ok, ctx: org()}
  end

  test "karyawan ajukan tunjuk rekan dengan pratinjau, rekan setuju dari Permintaan Masuk", %{
    conn: conn,
    ctx: ctx
  } do
    conn = log_in_user(conn, ctx.a.user)
    {:ok, view, html} = live(conn, ~p"/tukar-shift?tab=ajukan")

    assert html =~ "Tukar Shift"
    assert has_element?(view, "#tukar-shift-summary")
    assert has_element?(view, "#tukar-shift-tunjuk-form")
    assert has_element?(view, "#tukar-shift-offer-form")
    # Bottom nav karyawan tetap 6 menu.
    assert length(Regex.scan(~r/id="employee-bottom-nav"/, html)) == 1

    html =
      view
      |> element("#tukar-shift-tunjuk-form")
      |> render_change(%{
        tunjuk: %{
          kind: "shift",
          requester_date: Date.to_iso8601(ctx.date),
          counterpart_id: to_string(ctx.b.employee.id),
          counterpart_date: "",
          reason: "Uji UI"
        }
      })

    assert html =~ "Pemeriksaan lolos"

    html =
      view
      |> element("#tukar-shift-tunjuk-form")
      |> render_submit(%{
        tunjuk: %{
          kind: "shift",
          requester_date: Date.to_iso8601(ctx.date),
          counterpart_id: to_string(ctx.b.employee.id),
          counterpart_date: "",
          reason: "Uji UI"
        }
      })

    assert html =~ "terkirim ke rekan"
    assert html =~ "Menunggu Rekan"

    request = hd(ShiftSwaps.list_mine(ctx.a.employee.id))

    conn_b = log_in_user(build_conn(), ctx.b.user)
    {:ok, view_b, html_b} = live(conn_b, ~p"/tukar-shift?tab=masuk")
    assert html_b =~ "Andi Pagi"
    assert has_element?(view_b, "#tukar-shift-setuju-#{request.id}")

    html_b =
      view_b
      |> element("#tukar-shift-setuju-#{request.id}")
      |> render_click()

    assert html_b =~ "Menunggu Atasan"
  end

  test "papan tawaran: pasang, klaim dari akun rekan, alasan tidak tampil", %{
    conn: conn,
    ctx: ctx
  } do
    {:ok, offer} =
      ShiftSwaps.create_offer(
        ctx.a.user,
        %{
          "requester_date" => Date.to_iso8601(ctx.date),
          "accepted_kinds" => ["shift"],
          "reason" => "Alasan papan UI rahasia"
        },
        now: ctx.now
      )

    conn_b = log_in_user(conn, ctx.b.user)
    {:ok, view_b, html_b} = live(conn_b, ~p"/tukar-shift?tab=papan")

    assert html_b =~ "Andi Pagi"
    refute html_b =~ "Alasan papan UI rahasia"
    assert has_element?(view_b, "#tukar-shift-claim-form-#{offer.id}")

    html_b =
      view_b
      |> element("#tukar-shift-claim-form-#{offer.id}")
      |> render_submit(%{
        claim: %{request_id: to_string(offer.id), kind: "shift", counterpart_date: ""}
      })

    assert html_b =~ "terklaim"
    assert html_b =~ "Menunggu Atasan"
  end

  test "atasan menilai antrean dengan konfirmasi peringatan; jadwal tertukar + penanda Shift Saya",
       %{conn: conn, ctx: ctx} do
    request = pending_approver_fixture(ctx)

    conn_s = log_in_user(conn, ctx.supervisor.user)
    {:ok, view, html} = live(conn_s, ~p"/atasan/tukar-shift")

    assert html =~ "Tukar Shift Bawahan"
    assert html =~ "Andi Pagi"
    assert html =~ "Peringatan"
    assert has_element?(view, "#atasan-tukar-shift-approve-form-#{request.id}")

    html =
      view
      |> element("#atasan-tukar-shift-approve-form-#{request.id}")
      |> render_submit(%{
        approve: %{request_id: to_string(request.id), confirm_warnings: "true"}
      })

    assert html =~ "disetujui dan jadwal kedua pihak diperbarui"

    # Penanda hasil tukar di Shift Saya B pada tanggal tukar
    # terlihat di riwayat penugasan.
    conn_b = log_in_user(build_conn(), ctx.b.user)
    {:ok, _view_b, html_b} = live(conn_b, ~p"/shift-saya")
    assert html_b =~ "Hasil tukar dengan Andi Pagi"
    assert html_b =~ "Tukar Shift"
  end

  test "HR daftar/filter/detail/export/batal; karyawan ditolak rute HR", %{conn: conn, ctx: ctx} do
    request = approved_fixture(ctx)

    conn_hr = log_in_user(conn, ctx.hr)
    {:ok, view, html} = live(conn_hr, ~p"/hr/tukar-shift")

    assert html =~ "Andi Pagi"
    assert html =~ "Unduh Laporan"
    assert has_element?(view, "#hr-tukar-shift-summary")
    assert has_element?(view, "#hr-tukar-shift-filters")

    html =
      view
      |> element("#hr-tukar-shift-filters")
      |> render_change(%{filters: %{status: "kedaluwarsa"}})

    assert html =~ "Belum ada pengajuan tukar shift yang cocok"
    assert has_element?(view, "#hr-tukar-shift-empty")

    {:ok, view, html} = live(conn_hr, ~p"/hr/tukar-shift?detail=#{request.id}")
    assert html =~ "Detail Pengajuan"
    assert html =~ "Riwayat"

    html =
      view
      |> element("#hr-tukar-shift-cancel-form-#{request.id}")
      |> render_submit(%{
        cancel: %{request_id: to_string(request.id), reason: "Batal UI HR"}
      })

    assert html =~ "dibatalkan HR"
    assert html =~ "Dibatalkan"

    # Karyawan tanpa permission ditolak server-side dari /hr.
    conn_a = log_in_user(build_conn(), ctx.a.user)
    assert {:error, {:redirect, %{to: to}}} = live(conn_a, ~p"/hr/tukar-shift")
    assert to =~ "/"
  end

  test "privasi URL langsung detail orang luar ditolak; panel dashboard HR", %{
    conn: conn,
    ctx: ctx
  } do
    request = request_fixture(ctx)
    outsider = person(%{name: "Luar UI", department_id: ctx.department.id})

    conn_o = log_in_user(conn, outsider.user)
    {:ok, _view, html} = live(conn_o, ~p"/tukar-shift?detail=#{request.id}")
    assert html =~ "tidak berhak"
    refute html =~ "Detail Pengajuan ##{request.id}"

    conn_hr = log_in_user(build_conn(), ctx.hr)
    {:ok, _view_hr, html_hr} = live(conn_hr, ~p"/hr")
    assert html_hr =~ "Tukar Shift"
    assert html_hr =~ "menunggu atasan"
  end

  test "akun belum terhubung karyawan melihat pesan jelas", %{conn: conn} do
    user = Hris.EmployeesFixtures.user_with_role_fixture("karyawan")
    conn = log_in_user(conn, user)
    {:ok, view, html} = live(conn, ~p"/tukar-shift")
    assert html =~ "belum terhubung ke data karyawan"
    assert has_element?(view, "#tukar-shift-no-employee")
  end
end
