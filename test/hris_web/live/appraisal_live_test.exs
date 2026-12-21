defmodule HrisWeb.AppraisalLiveTest do
  @moduledoc """
  Sprint 15 FR-13 UI: HR siklus/template/detail peserta, Appraisal
  Saya, Appraisal Bawahan, panel dashboard, laporan controller.
  UAT-25 sisi UI, UAT-26 privasi URL langsung + export.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.AppraisalFixtures
  import Hris.DocumentsFixtures

  alias Hris.Appraisal

  setup do
    hr = hr_user()
    supervisor = employee_with_account(%{name: "Atasan UI"}, "atasan")

    employee =
      employee_with_account(%{
        name: "Karyawan UI",
        supervisor_id: supervisor.employee.id
      })

    other =
      employee_with_account(%{
        name: "Karyawan Lain UI",
        supervisor_id: supervisor.employee.id
      })

    cycle = opened_cycle_fixture(hr)
    participant = participant_for(cycle, employee.employee)

    %{
      hr: hr,
      supervisor: supervisor,
      employee: employee,
      other: other,
      cycle: cycle,
      participant: participant
    }
  end

  test "HR melihat daftar siklus, template bawaan, detail siklus + peserta", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)

    {:ok, _view, html} = live(conn, ~p"/hr/appraisal")
    assert html =~ "Appraisal 2027"
    assert html =~ "Template Penilaian"

    {:ok, _view, html} = live(conn, ~p"/hr/appraisal/template")
    assert html =~ "Template Appraisal Manufaktur"
    assert html =~ "Kualitas kerja"
    assert html =~ "Keselamatan"

    {:ok, _view, html} = live(conn, ~p"/hr/appraisal/#{ctx.cycle.id}")
    assert html =~ "Karyawan UI"
    assert html =~ "Progres Siklus"
    assert html =~ "Unduh Laporan"

    {:ok, _view, html} =
      live(conn, ~p"/hr/appraisal/#{ctx.cycle.id}/peserta/#{ctx.participant.id}")

    assert html =~ "Karyawan UI"
    assert html =~ "Penyusunan goals"
    assert html =~ "Riwayat Tahap"
  end

  test "tanpa izin appraisal: halaman HR ditolak, appraisal-saya tanpa login ke login", ctx do
    conn = log_in_user(ctx.conn, ctx.employee.user)
    assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/hr/appraisal")
    assert to =~ "/users/log-in" or to in ["/beranda-saya", "/"]

    conn = get(build_conn(), ~p"/appraisal-saya")
    assert redirected_to(conn) =~ "/users/log-in"
  end

  test "viewer appraisal.view baca-saja tanpa aksi manage", ctx do
    viewer = user_with_permissions_fixture(["appraisal.view"])
    conn = log_in_user(ctx.conn, viewer)

    {:ok, _view, html} = live(conn, ~p"/hr/appraisal/#{ctx.cycle.id}")
    assert html =~ "Karyawan UI"
    refute html =~ "Masuk Kalibrasi"
    refute html =~ "Tambah Peserta Manual"

    {:ok, _view, html} =
      live(conn, ~p"/hr/appraisal/#{ctx.cycle.id}/peserta/#{ctx.participant.id}")

    refute html =~ "Tandai Tidak Dinilai"
    refute html =~ "Ganti Penilai"
  end

  test "UAT-25 UI: goals karyawan -> setujui atasan -> diri -> atasan -> kalibrasi -> terbit -> tanggapan",
       ctx do
    # Karyawan menyusun + mengajukan goals dari Appraisal Saya.
    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, view, html} = live(conn, ~p"/appraisal-saya")
    assert html =~ "Appraisal Saya"
    assert html =~ "Goals"

    view
    |> form("#my-goals-form", %{
      "goals" => %{
        "0" => %{"title" => "Kualitas", "target" => "cacat < 2%", "weight" => "40"},
        "1" => %{"title" => "Produksi", "target" => "100% target", "weight" => "35"},
        "2" => %{"title" => "Perbaikan", "target" => "2 usulan", "weight" => "25"}
      }
    })
    |> render_submit(%{"_action" => "submit"})

    assert render(view) =~ "menunggu persetujuan penilai"

    # Atasan menyetujui dari Appraisal Bawahan.
    conn = log_in_user(build_conn(), ctx.supervisor.user)
    {:ok, view, html} = live(conn, ~p"/atasan/appraisal")
    assert html =~ "Karyawan UI"

    {:ok, view, html} = live(conn, ~p"/atasan/appraisal/#{ctx.participant.id}")
    assert html =~ "Kualitas"
    view |> element("#approve-goals") |> render_click()
    assert render(view) =~ "Penilaian diri"

    # Karyawan mengisi penilaian diri (nilai 5 semua).
    conn = log_in_user(build_conn(), ctx.employee.user)
    {:ok, view, html} = live(conn, ~p"/appraisal-saya")
    assert html =~ "Penilaian Diri"
    assert html =~ "tidak masuk hitungan nilai akhir"

    participant = Appraisal.get_participant(ctx.hr, ctx.participant.id)
    scores = score_attrs(participant, ctx.cycle, 5)

    view
    |> form("#self-scores-form", %{"scores" => scores})
    |> render_submit(%{"_action" => "submit"})

    assert render(view) =~ "Penilaian Anda Terkirim"

    # Atasan mengisi penilaian atasan (aspek 4, goals 4).
    conn = log_in_user(build_conn(), ctx.supervisor.user)
    {:ok, view, html} = live(conn, ~p"/atasan/appraisal/#{ctx.participant.id}")
    assert html =~ "terkirim, tampil berdampingan"

    participant = Appraisal.get_participant(ctx.hr, ctx.participant.id)
    scores = score_attrs(participant, ctx.cycle, 4)

    view
    |> form("#supervisor-scores-form", %{"scores" => scores})
    |> render_submit(%{"_action" => "submit"})

    assert render(view) =~ "Tinjauan HR"

    # HR kalibrasi + terbitkan dari detail peserta.
    conn = log_in_user(build_conn(), ctx.hr)

    {:ok, view, html} =
      live(conn, ~p"/hr/appraisal/#{ctx.cycle.id}/peserta/#{ctx.participant.id}")

    assert html =~ "4,00"

    view
    |> form("#calibrate-form", %{
      "official_score" => "4,50",
      "reason_category" => "capaian_luar_biasa",
      "note" => "Capaian luar biasa tahun ini"
    })
    |> render_submit()

    assert render(view) =~ "Dikalibrasi"
    view |> element("#publish-participant") |> render_click()
    assert render(view) =~ "Hasil Terbit"

    # Karyawan melihat hasil + alasan kalibrasi, memberi tanggapan.
    conn = log_in_user(build_conn(), ctx.employee.user)
    {:ok, view, html} = live(conn, ~p"/appraisal-saya")
    assert html =~ "Hasil Appraisal"
    assert html =~ "4,50"
    assert html =~ "Teladan"
    assert html =~ "Capaian luar biasa tahun ini"

    view
    |> form("#response-form", %{"response_text" => "Siap mempertahankan capaian."})
    |> render_submit()

    assert render(view) =~ "Siap mempertahankan capaian."
  end

  test "UAT-26 UI: karyawan lain tidak membuka peserta orang lain, nilai atasan tersembunyi sebelum terbit",
       ctx do
    participant =
      advance_to_review!(%{
        hr: ctx.hr,
        employee_user: ctx.employee.user,
        rater_user: ctx.supervisor.user,
        participant: ctx.participant,
        cycle: ctx.cycle,
        aspect_value: 2,
        goal_value: 2
      })

    # Karyawan lain membuka Appraisal Bawahan peserta ini: ditolak.
    conn = log_in_user(ctx.conn, ctx.other.user)

    assert {:error, {:live_redirect, %{to: "/atasan/appraisal"}}} =
             live(conn, ~p"/atasan/appraisal/#{participant.id}")

    # Karyawan sendiri belum melihat nilai atasan/akhir sebelum terbit.
    conn = log_in_user(build_conn(), ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/appraisal-saya")
    assert html =~ "baru terlihat sesudah hasil diterbitkan"
    refute html =~ "Nilai akhir resmi"
    refute html =~ "2,00"
  end

  test "panel dashboard appraisal progres tanpa nilai, gate appraisal.view", ctx do
    conn = log_in_user(ctx.conn, ctx.hr)
    {:ok, _view, html} = live(conn, ~p"/hr")
    assert html =~ "dashboard-appraisal"
    assert html =~ "Appraisal 2027"
    assert html =~ "peserta"

    viewer = user_with_permissions_fixture(["dashboard.view"])
    conn = log_in_user(build_conn(), viewer)
    {:ok, _view, html} = live(conn, ~p"/hr")
    refute html =~ "dashboard-appraisal"
  end

  test "laporan appraisal controller: export_appraisal saja, reports.export biasa ditolak", ctx do
    path = "/hr/laporan/appraisal?format=csv&dataset=hasil&cycle_id=#{ctx.cycle.id}"

    export_only = user_with_permissions_fixture(["reports.export", "appraisal.view"])
    conn = build_conn() |> log_in_user(export_only) |> get(path)
    assert redirected_to(conn) == "/"

    conn = build_conn() |> log_in_user(ctx.hr) |> get(path)
    assert response_content_type(conn, :csv) =~ "text/csv"
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert response(conn, 200) =~ "Karyawan UI"
  end

  test "menu appraisal tampil sesuai hubungan karyawan", ctx do
    conn = log_in_user(ctx.conn, ctx.employee.user)
    {:ok, _view, html} = live(conn, ~p"/appraisal-saya")
    assert html =~ "Appraisal Saya"
    refute html =~ "Appraisal Bawahan"

    conn = log_in_user(build_conn(), ctx.supervisor.user)
    {:ok, _view, html} = live(conn, ~p"/atasan/appraisal")
    assert html =~ "Appraisal Bawahan"
    assert html =~ "Appraisal Saya"
  end
end
