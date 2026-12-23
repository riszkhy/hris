defmodule HrisWeb.K3AttachmentController do
  @moduledoc """
  Sajikan lampiran foto/dokumen K3 (FR-19 Sprint 21) hanya lewat
  controller terautentikasi: foto hanya `k3.manage` + investigator
  (matriks `Hris.Safety.access/2`), audit ditulis sebelum byte
  dikirim, tidak ada URL publik/presigned, kunci storage tidak
  pernah tampil. `GET /k3/lampiran/:id`, `?unduh=1` attachment.
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Documents
  alias Hris.Safety

  def show(conn, %{"id" => id} = params) do
    user = conn.assigns.current_scope.user
    attachment = Safety.get_attachment(id)
    download? = params["unduh"] in ["1", "true"]

    cond do
      is_nil(attachment) ->
        conn |> put_status(:not_found) |> text("Lampiran K3 tidak ditemukan.")

      not Safety.can_view_attachment?(user, attachment) ->
        conn
        |> put_status(:forbidden)
        |> text("Foto/lampiran K3 hanya untuk k3.manage dan investigator.")

      true ->
        action = if download?, do: "unduh", else: "lihat"

        case Safety.record_attachment_access(user, attachment, action) do
          {:ok, _log} -> send_attachment(conn, attachment, download?)
          {:error, _changeset} -> conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  defp send_attachment(conn, attachment, download?) do
    case Storage.fetch(attachment.storage_key) do
      {:ok, binary, _storage_content_type} ->
        conn =
          conn
          |> put_resp_content_type(attachment.content_type)
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("x-content-type-options", "nosniff")

        conn =
          if download? do
            filename = Documents.clean_filename(attachment.original_filename)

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
        conn |> put_status(:not_found) |> text("Berkas tidak ditemukan di storage.")
    end
  end
end
