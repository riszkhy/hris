defmodule HrisWeb.Hr.BpjsProofController do
  @moduledoc """
  Sajikan bukti bayar rekap BPJS (FR-23 Sprint 23 §5.3) hanya
  lewat controller terautentikasi: izin `payroll.view`/
  `payroll.manage` satu fungsi `Hris.Bpjs.can_view_proof?/2`,
  audit akses ditulis sebelum byte dikirim (gagal audit = tidak
  terkirim), tidak ada URL publik/presigned, kunci storage tidak
  pernah tampil.

  `GET /hr/penggajian/rekap-bpjs/bukti/:id` inline (Lihat),
  `?unduh=1` attachment dengan nama berkas asli yang dibersihkan.
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Bpjs
  alias Hris.Documents

  def show(conn, %{"id" => id} = params) do
    user = conn.assigns.current_scope.user
    recap = Bpjs.get_recap(id)
    download? = params["unduh"] in ["1", "true"]

    cond do
      is_nil(recap) or is_nil(recap.proof_storage_key) ->
        conn |> put_status(:not_found) |> text("Bukti bayar BPJS tidak ditemukan.")

      not Bpjs.can_view_proof?(user, recap) ->
        conn
        |> put_status(:forbidden)
        |> text("Bukti bayar BPJS hanya untuk pemegang izin payroll.view/payroll.manage.")

      true ->
        action = if download?, do: "bukti_diunduh", else: "bukti_dilihat"

        case Bpjs.record_proof_access(user, recap, action) do
          {:ok, _log} -> send_proof(conn, recap, download?)
          {:error, _changeset} -> conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  defp send_proof(conn, recap, download?) do
    case Storage.fetch(recap.proof_storage_key) do
      {:ok, binary, _storage_content_type} ->
        conn =
          conn
          |> put_resp_content_type(recap.proof_content_type)
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("x-content-type-options", "nosniff")

        conn =
          if download? do
            filename = Documents.clean_filename(recap.proof_filename)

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
        conn |> put_status(:not_found) |> text("Berkas bukti tidak ditemukan di storage.")
    end
  end
end
