defmodule HrisWeb.LoanFileController do
  @moduledoc """
  Sajikan berkas kasbon (FR-25 Sprint 24) hanya lewat
  controller terautentikasi: otorisasi satu fungsi
  `Hris.Loans.access/2` (pemilik, `loans.manage`; atasan
  tidak pernah), audit ditulis sebelum byte dikirim (gagal
  audit = tidak terkirim), tidak ada URL publik/presigned,
  kunci storage tidak pernah tampil, `private, no-store`.

  `GET /kasbon/:id/kesepakatan` ringkasan kesepakatan tertulis
  (teks unduhan), `GET /kasbon/:id/tanda-tangan`,
  `GET /kasbon/:id/bukti-cair`,
  `GET /kasbon/:id/bukti-bayar/:repayment_id`.
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Documents
  alias Hris.Loans

  def agreement(conn, %{"id" => id}) do
    user = conn.assigns.current_scope.user
    loan = Loans.get_loan(id)

    cond do
      is_nil(loan) or is_nil(loan.approved_amount) ->
        conn |> put_status(:not_found) |> text("Ringkasan kesepakatan tidak ditemukan.")

      not Loans.can_view_file?(user, loan) ->
        forbidden(conn)

      true ->
        case Loans.record_access(user, loan, "kesepakatan", "unduh") do
          {:ok, _log} ->
            filename = "kesepakatan-kasbon-#{loan.id}.txt"

            conn
            |> put_resp_content_type("text/plain")
            |> put_resp_header("cache-control", "private, no-store")
            |> put_resp_header("x-content-type-options", "nosniff")
            |> put_resp_header(
              "content-disposition",
              ~s(attachment; filename="#{filename}"; filename*=UTF-8''#{URI.encode(filename)})
            )
            |> send_resp(200, Loans.agreement_text(loan))

          {:error, _changeset} ->
            conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  def signature(conn, %{"id" => id} = params), do: serve(conn, id, params, :signature)

  def disbursement_proof(conn, %{"id" => id} = params),
    do: serve(conn, id, params, :disbursement_proof)

  def repayment_proof(conn, %{"id" => id, "repayment_id" => repayment_id} = params) do
    serve(conn, id, Map.put(params, "repayment_id", repayment_id), :repayment_proof)
  end

  defp serve(conn, id, params, kind) do
    user = conn.assigns.current_scope.user
    loan = Loans.get_loan(id)
    download? = params["unduh"] in ["1", "true"]
    file = loan && file_fields(loan, kind, params)

    cond do
      is_nil(loan) or is_nil(file) ->
        conn |> put_status(:not_found) |> text("Berkas kasbon tidak ditemukan.")

      not Loans.can_view_file?(user, loan) ->
        forbidden(conn)

      true ->
        audit_kind =
          case kind do
            :signature -> "tanda_tangan"
            :disbursement_proof -> "bukti_cair"
            :repayment_proof -> "bukti_bayar"
          end

        action = if download?, do: "unduh", else: "lihat"

        case Loans.record_access(user, loan, audit_kind, action) do
          {:ok, _log} -> send_proof_file(conn, file, download?)
          {:error, _changeset} -> conn |> put_status(500) |> text("Audit akses gagal dicatat.")
        end
    end
  end

  defp forbidden(conn) do
    conn
    |> put_status(:forbidden)
    |> text("Berkas kasbon hanya untuk pemiliknya dan pemegang izin loans.manage.")
  end

  defp file_fields(loan, :signature, _params) do
    if loan.signature_storage_key do
      %{
        storage_key: loan.signature_storage_key,
        filename: loan.signature_filename,
        content_type: loan.signature_content_type
      }
    end
  end

  defp file_fields(loan, :disbursement_proof, _params) do
    if loan.disbursement_proof_storage_key do
      %{
        storage_key: loan.disbursement_proof_storage_key,
        filename: loan.disbursement_proof_filename,
        content_type: loan.disbursement_proof_content_type
      }
    end
  end

  defp file_fields(loan, :repayment_proof, params) do
    repayment =
      Enum.find(loan.repayments || [], &(to_string(&1.id) == to_string(params["repayment_id"])))

    if repayment && repayment.proof_storage_key do
      %{
        storage_key: repayment.proof_storage_key,
        filename: repayment.proof_filename,
        content_type: repayment.proof_content_type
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
