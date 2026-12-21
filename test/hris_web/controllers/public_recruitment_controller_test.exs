defmodule HrisWeb.PublicRecruitmentControllerTest do
  @moduledoc """
  Sprint 14 FR-12 halaman publik /lowongan: hanya lowongan dibuka,
  form lamaran + anti-spam (honeypot, waktu isi, rate limit),
  duplikat, CV tidak valid. UAT-23 sisi publik + UAT-24.
  """
  use HrisWeb.ConnCase, async: false

  import Hris.DocumentsFixtures
  import Hris.RecruitmentFixtures

  alias Hris.Recruitment.Application
  alias Hris.Repo
  alias HrisWeb.PublicRecruitmentController

  setup do
    hr = hr_user()
    opening = opened_opening_fixture(hr, %{"title" => "Operator Publik"})
    %{hr: hr, opening: opening}
  end

  defp upload_cv(content \\ pdf_binary()) do
    path =
      Path.join(
        System.tmp_dir!(),
        "cv-uji-#{System.unique_integer([:positive])}.pdf"
      )

    File.write!(path, content)
    %Plug.Upload{path: path, filename: "cv.pdf", content_type: "application/pdf"}
  end

  defp valid_params(opening, overrides \\ %{}) do
    application =
      Map.merge(
        %{
          "name" => "Pelamar Publik",
          "email" => "publik#{System.unique_integer([:positive])}@contoh.id",
          "phone" => "081234567890",
          "cover_note" => "Siap kerja shift.",
          "consent" => "true",
          "website" => "",
          "form_token" =>
            PublicRecruitmentController.sign_form_token(System.system_time(:second) - 10),
          "cv" => upload_cv()
        },
        overrides
      )

    %{"id" => opening.id, "application" => application}
  end

  test "daftar + detail publik tanpa login, tanpa menu internal", ctx do
    conn = get(ctx.conn, ~p"/lowongan")
    html = html_response(conn, 200)
    assert html =~ "Operator Publik"
    refute html =~ "Dashboard HR"
    refute html =~ "Setting"

    conn = get(build_conn(), ~p"/lowongan/#{ctx.opening.id}")
    assert html_response(conn, 200) =~ "Lamar"
  end

  test "draf/ditutup/tidak ada = 404 konsisten", ctx do
    draft = opening_fixture(ctx.hr)

    assert html_response(get(build_conn(), ~p"/lowongan/#{draft.id}"), 404)
    assert html_response(get(build_conn(), ~p"/lowongan/#{draft.id}/lamar"), 404)
    assert html_response(get(build_conn(), ~p"/lowongan/999999"), 404)

    {:ok, _closed} = Hris.Recruitment.transition_opening(ctx.hr, ctx.opening, "ditutup")
    assert html_response(get(build_conn(), ~p"/lowongan/#{ctx.opening.id}"), 404)
  end

  test "form memuat consent, honeypot, token", ctx do
    conn = get(ctx.conn, ~p"/lowongan/#{ctx.opening.id}/lamar")
    html = html_response(conn, 200)
    assert html =~ "application[consent]"
    assert html =~ "application[website]"
    assert html =~ "application[form_token]"
    assert html =~ "menyetujui"
  end

  test "submit sah masuk pipeline tahap Lamar + halaman terima kasih jujur", ctx do
    conn = post(ctx.conn, ~p"/lowongan/#{ctx.opening.id}/lamar", valid_params(ctx.opening))
    html = html_response(conn, 200)
    assert html =~ "Terima kasih"
    assert Repo.aggregate(Application, :count) == 1
    assert Repo.one(Application).stage == "lamar"
  end

  test "honeypot terisi: seolah sukses, tidak ada data", ctx do
    params = valid_params(ctx.opening, %{"website" => "http://spam.example"})
    conn = post(ctx.conn, ~p"/lowongan/#{ctx.opening.id}/lamar", params)
    assert html_response(conn, 200) =~ "Terima kasih"
    assert Repo.aggregate(Application, :count) == 0
  end

  test "submit terlalu cepat dan token kedaluwarsa ditolak", ctx do
    fast =
      valid_params(ctx.opening, %{
        "form_token" => PublicRecruitmentController.sign_form_token()
      })

    conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", fast)
    assert html_response(conn, 200) =~ "terlalu cepat"
    assert Repo.aggregate(Application, :count) == 0

    expired =
      valid_params(ctx.opening, %{
        "form_token" =>
          PublicRecruitmentController.sign_form_token(System.system_time(:second) - 7_300)
      })

    conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", expired)
    assert html_response(conn, 200) =~ "kedaluwarsa"
    assert Repo.aggregate(Application, :count) == 0
  end

  test "duplikat dan CV palsu ditolak dengan pesan jelas", ctx do
    params = valid_params(ctx.opening)
    conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", params)
    assert html_response(conn, 200) =~ "Terima kasih"

    duplicate = %{
      "id" => ctx.opening.id,
      "application" => %{params["application"] | "cv" => upload_cv()}
    }

    conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", duplicate)
    assert html_response(conn, 200) =~ "sudah melamar"
    assert Repo.aggregate(Application, :count) == 1

    fake = valid_params(ctx.opening, %{"cv" => upload_cv("bukan pdf sama sekali")})
    conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", fake)
    assert html_response(conn, 200) =~ "PDF, JPG, PNG, atau WebP"
    assert Repo.aggregate(Application, :count) == 1
  end

  test "rate limit: submit ke-4 IP+lowongan yang sama diblokir generik", ctx do
    Elixir.Application.put_env(:hris, Hris.RateLimiter, enabled: true)
    Hris.RateLimiter.reset_all()

    on_exit(fn ->
      Elixir.Application.put_env(:hris, Hris.RateLimiter, enabled: false)
      Hris.RateLimiter.reset_all()
    end)

    for _ <- 1..3 do
      conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", valid_params(ctx.opening))
      assert html_response(conn, 200) =~ "Terima kasih"
    end

    conn = post(build_conn(), ~p"/lowongan/#{ctx.opening.id}/lamar", valid_params(ctx.opening))
    assert redirected_to(conn) == ~p"/lowongan/#{ctx.opening.id}/lamar"
    assert Repo.aggregate(Application, :count) == 3
  end
end
