defmodule HrisWeb.BpjsRecapLiveTest do
  use HrisWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Hris.DocumentsFixtures, only: [pdf_binary: 0, user_with_permissions_fixture: 1]
  import Hris.EmployeesFixtures

  alias Hris.{Bpjs, Payroll, Repo}
  alias Hris.Bpjs.RecapHistory
  alias Hris.Payroll.{Payslip, Run}
  alias Hris.Reports.ExportLog

  # Run terbit + slip rincian BPJS diketahui (angka uji).
  defp published_run!(status \\ "published") do
    employee = employee_fixture(%{name: "Tetap BPJS Live"})
    {:ok, run} = Payroll.create_run(2026, 11, nil)

    {:ok, _slip} =
      %Payslip{}
      |> Payslip.changeset(%{
        payroll_run_id: run.id,
        employee_id: employee.id,
        employee_status: "tetap",
        bpjs_wage_base: 4_750_000,
        bpjs_kesehatan_employee: 47_500,
        bpjs_kesehatan_employer: 190_000,
        bpjs_jht_employee: 95_000,
        bpjs_jht_employer: 175_750,
        bpjs_jp_employee: 47_500,
        bpjs_jp_employer: 95_000,
        bpjs_jkk_employer: 11_400,
        bpjs_jkm_employer: 14_250,
        bpjs_employee_total: 190_000,
        bpjs_employer_total: 486_400,
        pph21_method: "ter_bulanan"
      })
      |> Repo.insert()

    {:ok, run} =
      run
      |> Run.changeset(%{
        status: status,
        approval_totals: %{"bpjs_employee" => 190_000, "bpjs_employer" => 486_400}
      })
      |> Repo.update()

    {run, employee}
  end

  defp hr_conn(conn), do: log_in_user(conn, user_with_role_fixture("hr"))

  describe "akses" do
    test "karyawan/atasan/pemeriksa approve-only ditolak server-side", %{conn: _conn} do
      published_run!()

      for user <- [
            user_with_role_fixture("karyawan"),
            user_with_role_fixture("atasan"),
            user_with_permissions_fixture(["payroll.approve"])
          ] do
        conn = log_in_user(build_conn(), user)

        assert {:error, {:redirect, %{to: "/", flash: flash}}} =
                 live(conn, ~p"/hr/penggajian/rekap-bpjs")

        assert flash["error"] =~ "tidak memiliki izin"
      end
    end

    test "payroll.view saja bisa lihat tanpa form tandai terbayar", %{conn: conn} do
      {run, _employee} = published_run!()
      viewer = user_with_permissions_fixture(["payroll.view"])
      conn = log_in_user(conn, viewer)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/rekap-bpjs?run_id=#{run.id}")
      assert has_element?(view, "#bpjs-summary-kesehatan")
      refute has_element?(view, "#bpjs-mark-paid-kesehatan")
      assert render(view) =~ "payroll.manage"
    end
  end

  describe "UAT-43: rekap terbit, tandai Kesehatan terbayar + bukti, TK belum di dashboard" do
    test "alur lengkap layar Rekap BPJS", %{conn: conn} do
      {run, employee} = published_run!()
      conn = hr_conn(conn)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/rekap-bpjs?run_id=#{run.id}")

      assert has_element?(view, "#bpjs-summary-kesehatan")
      assert has_element?(view, "#bpjs-summary-ketenagakerjaan")
      assert has_element?(view, "#bpjs-summary-employer-burden")
      assert has_element?(view, "#bpjs-card-#{employee.id}")
      assert has_element?(view, "#bpjs-row-#{employee.id}")
      assert has_element?(view, "#unduh-laporan-bpjs")
      html = render(view)
      assert html =~ "Rp 237.500"
      assert html =~ "Rp 438.900"
      assert html =~ "Rp 486.400"
      refute has_element?(view, "#bpjs-preview-label")
      refute has_element?(view, "#bpjs-discrepancy-alert")

      upload =
        file_input(view, "#bpjs-mark-paid-kesehatan", :proof_kesehatan, [
          %{name: "bukti-kesehatan.pdf", content: pdf_binary(), type: "application/pdf"}
        ])

      render_upload(upload, "bukti-kesehatan.pdf")

      view
      |> form("#bpjs-mark-paid-kesehatan", %{
        "paid_on" => "2026-11-26",
        "note" => "VA-999"
      })
      |> render_submit()

      assert has_element?(view, "#bpjs-paid-detail-kesehatan")
      assert render(view) =~ "dicatat susulan"
      assert has_element?(view, "#bpjs-proof-view-kesehatan")
      assert has_element?(view, "#bpjs-mark-paid-ketenagakerjaan")
      assert render(view) =~ "VA-999"

      recap = Bpjs.recap(run)
      assert recap.recaps["kesehatan"].status == "terbayar"
      assert recap.recaps["kesehatan"].proof_filename == "bukti-kesehatan.pdf"
      assert is_nil(recap.recaps["ketenagakerjaan"])

      # Panel dashboard: Ketenagakerjaan masih belum dibayar + umur.
      {:ok, dashboard, _html} = live(conn, ~p"/hr")
      assert has_element?(dashboard, "#bpjs-panel")
      assert render(dashboard) =~ "BPJS Ketenagakerjaan"
      assert render(dashboard) =~ "1 belum dibayar"

      # Bukti privat: HR bisa unduh (audit sebelum kirim),
      # karyawan ditolak.
      recap_id = recap.recaps["kesehatan"].id
      download_conn = get(conn, ~p"/hr/penggajian/rekap-bpjs/bukti/#{recap_id}?unduh=1")
      assert response(download_conn, 200) =~ "%PDF"
      assert get_resp_header(download_conn, "cache-control") == ["private, no-store"]

      assert Repo.exists?(
               from h in RecapHistory,
                 where: h.bpjs_recap_id == ^recap_id and h.action == "bukti_diunduh"
             )

      karyawan_conn = log_in_user(build_conn(), user_with_role_fixture("karyawan"))
      forbidden = get(karyawan_conn, ~p"/hr/penggajian/rekap-bpjs/bukti/#{recap_id}")
      assert response(forbidden, 403)
    end

    test "batal terbayar beralasan dari layar + riwayat tampil", %{conn: conn} do
      {run, _employee} = published_run!()
      hr = user_with_role_fixture("hr")
      {:ok, _recap} = Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr)
      conn = log_in_user(conn, hr)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/rekap-bpjs?run_id=#{run.id}")

      view
      |> form("#bpjs-cancel-paid-kesehatan", %{"reason" => ""})
      |> render_submit()

      assert render(view) =~ "Alasan pembatalan wajib diisi"
      assert has_element?(view, "#bpjs-paid-detail-kesehatan")

      view
      |> form("#bpjs-cancel-paid-kesehatan", %{"reason" => "salah nominal billing"})
      |> render_submit()

      assert has_element?(view, "#bpjs-mark-paid-kesehatan")
      assert render(view) =~ "salah nominal billing"
      assert Bpjs.recap(run).recaps["kesehatan"].status == "belum_dibayar"
    end
  end

  describe "pratinjau + selisih" do
    test "run draf berlabel pratinjau belum terbit, tombol tandai nonaktif", %{conn: conn} do
      {run, _employee} = published_run!("draft")
      conn = hr_conn(conn)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/rekap-bpjs?run_id=#{run.id}")
      assert has_element?(view, "#bpjs-preview-label")
      assert render(view) =~ "tidak bisa ditandai terbayar"
      assert has_element?(view, "#bpjs-mark-paid-submit-kesehatan[disabled]")
    end

    test "selisih koreksi total tampil merah per karyawan dan memblokir", %{conn: conn} do
      {run, employee} = published_run!()

      Repo.update_all(from(p in Payslip, where: p.payroll_run_id == ^run.id),
        set: [bpjs_employer_total: 480_000]
      )

      conn = hr_conn(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/rekap-bpjs?run_id=#{run.id}")

      assert has_element?(view, "#bpjs-discrepancy-alert")
      assert has_element?(view, "#bpjs-discrepancy-#{employee.id}")
      assert render(view) =~ "harus dibereskan sebelum ditandai terbayar"
      assert has_element?(view, "#bpjs-mark-paid-submit-kesehatan[disabled]")
    end
  end

  describe "unduh laporan bpjs dari halaman run + rekap" do
    test "tombol di halaman run dan endpoint teraudit izin reports.export_payroll", %{
      conn: conn
    } do
      {run, _employee} = published_run!()
      conn = hr_conn(conn)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/#{run.id}")
      assert has_element?(view, "#unduh-laporan-bpjs")
      assert has_element?(view, "#run-bpjs-recap-link")
      assert has_element?(view, "#unduh-laporan-bpjs-csv-ringkasan")
      assert has_element?(view, "#unduh-laporan-bpjs-csv-karyawan")
      assert has_element?(view, "#unduh-laporan-bpjs-xlsx")
      assert has_element?(view, "#unduh-laporan-bpjs-pdf")

      xlsx_conn = get(conn, "/hr/laporan/bpjs?format=xlsx&run_id=#{run.id}")
      assert response(xlsx_conn, 200) |> binary_part(0, 2) == "PK"
      assert Repo.aggregate(ExportLog, :count) == 2

      # Tanpa reports.export_payroll ditolak walau payroll.view.
      viewer = user_with_permissions_fixture(["payroll.view", "dashboard.view"])
      viewer_conn = log_in_user(build_conn(), viewer)
      denied = get(viewer_conn, "/hr/laporan/bpjs?format=csv&dataset=ringkasan&run_id=#{run.id}")
      assert redirected_to(denied) == "/"
      assert Repo.aggregate(ExportLog, :count) == 2
    end

    test "tautan Rekap BPJS di daftar Penggajian", %{conn: conn} do
      published_run!()
      conn = hr_conn(conn)
      {:ok, view, _html} = live(conn, ~p"/hr/penggajian")
      assert has_element?(view, "#payroll-bpjs-recap-link")
    end
  end
end
