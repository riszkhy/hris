defmodule HrisWeb.ReimbursementReceiptController do
  @moduledoc """
  Sajikan bukti klaim reimbursement (FR-24 Sprint 24) hanya lewat
  controller terautentikasi: otorisasi satu fungsi
  `Hris.Reimbursements.access/2` (pemilik, atasan penyetuju,
  `reimbursement.manage`), audit ditulis sebelum byte dikirim
  (gagal audit = tidak terkirim), tidak ada URL publik/presigned,
  kunci storage tidak pernah tampil, `private, no-store`.

  `GET /klaim/:id/bukti` struk, `GET /klaim/:id/bukti-transfer`
  bukti transfer manual; `?unduh=1` attachment.
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Documents
  alias Hris.Reimbursements

  def receipt(conn, %{"id" => id} = params), do: serve(conn, id, params, :receipt)
  def proof(conn, %{"id" => id} = params), do: serve(conn, id, params, :proof)

  defp serve(conn, id, params, kind) do
    user = conn.assigns.current_scope.user
    claim = Reimbursements.get_claim(id)
    download? = params["unduh"] in ["1", "true"]
    file = claim && file_fields(claim, kind)

    cond do
      is_nil(claim) or is_nil(file) ->
        conn |> put_status(:not_found) |> text("Bukti klaim tidak ditemukan.")

      not Reimbursements.can_view_receipt?(user, claim) ->
        conn
        |> put_status(:forbidden)
        |> text(
          "Bukti klaim hanya untuk pemiliknya, atasan penyetuju klaim ini, " <>
            "dan pemegang izin reimbursement.manage."
        )

      true ->
        audit_kind = if kind == :receipt, do: "bukti", else: "bukti_transfer"
        action = if download?, do: "unduh", else: "lihat"

        case Reimbursements.record_access(user, claim, audit_kind, action) do
          {:ok, _log} -> send_proof_file(conn, file, download?)
          {:error, _changeset} -> conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  defp file_fields(claim, :receipt) do
    %{
      storage_key: claim.receipt_storage_key,
      filename: claim.receipt_filename,
      content_type: claim.receipt_content_type
    }
  end

  defp file_fields(claim, :proof) do
    if claim.proof_storage_key do
      %{
        storage_key: claim.proof_storage_key,
        filename: claim.proof_filename,
        content_type: claim.proof_content_type
      }
    end
  end

  defp send_proof_file(conn, file, download?) do
    case Storage.fetch(file.storage_key) do
      {:ok, binary, _storage_content_type} ->
        conn =
          conn
          |> put_resp_content_type(file.content_type)
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("x-content-type-options", "nosniff")

        conn =
          if download? do
            filename = Documents.clean_filename(file.filename)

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
