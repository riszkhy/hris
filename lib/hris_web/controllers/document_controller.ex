defmodule HrisWeb.DocumentController do
  @moduledoc """
  Sajikan berkas dokumen karyawan (FR-11 Sprint 13) hanya lewat
  controller terautentikasi: otorisasi per dokumen satu fungsi
  `Hris.Documents.can_view?/2` (OI-19), audit ditulis sebelum byte
  dikirim (gagal audit = tidak terkirim), tidak ada URL publik/
  presigned, kunci storage tidak pernah tampil.

  `GET /dokumen/:id` inline (Lihat), `?unduh=1` attachment dengan
  nama berkas asli yang dibersihkan (Unduh).
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Documents

  def show(conn, %{"id" => id} = params) do
    user = conn.assigns.current_scope.user
    document = Documents.get_document(id)
    download? = params["unduh"] in ["1", "true"]

    cond do
      is_nil(document) or not is_nil(document.deleted_at) ->
        conn |> put_status(:not_found) |> text("Dokumen tidak ditemukan.")

      not Documents.can_view?(user, document) ->
        conn
        |> put_status(:forbidden)
        |> text(
          "Dokumen ini hanya untuk HR, pemiliknya, dan atasan langsung " <>
            "untuk kontrak/sertifikat."
        )

      true ->
        action = if download?, do: "unduh", else: "lihat"

        case Documents.record_access(user, document, action) do
          {:ok, _log} -> send_document(conn, document, download?)
          {:error, _changeset} -> conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  defp send_document(conn, document, download?) do
    case Storage.fetch(document.storage_key) do
      {:ok, binary, _storage_content_type} ->
        conn =
          conn
          |> put_resp_content_type(document.content_type)
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("x-content-type-options", "nosniff")

        conn =
          if download? do
            filename = Documents.clean_filename(document.original_filename)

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
        # Metadata ada, objek tidak ada: 404 jujur, audit percobaan
        # akses yang sah tetap tercatat (pola selfie).
        conn |> put_status(:not_found) |> text("Berkas tidak ditemukan di storage.")
    end
  end
end
