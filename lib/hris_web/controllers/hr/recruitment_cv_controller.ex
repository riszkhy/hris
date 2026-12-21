defmodule HrisWeb.Hr.RecruitmentCvController do
  @moduledoc """
  Sajikan CV pelamar hanya lewat controller terautentikasi
  (FR-12 Sprint 14): recruitment.view/manage atau interviewer
  lamaran itu, audit ditulis sebelum byte dikirim, tidak ada URL
  publik/presigned, kunci storage tidak pernah tampil.
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Documents
  alias Hris.Recruitment

  def show(conn, %{"id" => id} = params) do
    user = conn.assigns.current_scope.user
    application = Recruitment.get_application(id, user)
    download? = params["unduh"] in ["1", "true"]

    cond do
      is_nil(application) or is_nil(application.cv_storage_key) ->
        conn |> put_status(:not_found) |> text("CV tidak ditemukan.")

      not Recruitment.can_view_cv?(user, application) ->
        conn
        |> put_status(:forbidden)
        |> text("CV pelamar hanya untuk HR rekrutmen dan interviewer yang ditugaskan.")

      true ->
        action = if download?, do: "unduh_cv", else: "lihat_cv"

        case Recruitment.record_cv_access(user, application, action) do
          {:ok, _log} -> send_cv(conn, application, download?)
          {:error, _changeset} -> conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  defp send_cv(conn, application, download?) do
    case Storage.fetch(application.cv_storage_key) do
      {:ok, binary, _storage_content_type} ->
        conn =
          conn
          |> put_resp_content_type(application.cv_content_type)
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("x-content-type-options", "nosniff")

        conn =
          if download? do
            filename = Documents.clean_filename(application.cv_original_filename)

            put_resp_header(
              conn,
              "content-disposition",
              ~s(attachment; filename="#{filename}"; filename*=UTF-8''#{URI.encode(filename)})
            )
          else
            put_resp_header(conn, "content-disposition", "inline")
          end

        send_resp(conn, 200, binary)

      {:error, _reason} ->
        conn |> put_status(:not_found) |> text("Berkas CV tidak ditemukan di storage.")
    end
  end
end
