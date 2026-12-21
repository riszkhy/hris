defmodule HrisWeb.Hr.ReportExportController do
  @moduledoc """
  Unduhan laporan HR (Sprint 11 FR-09): `GET /hr/laporan/:report`
  dengan `format=csv|xlsx|pdf` + filter laporan itu.

  Gerbangnya permission export itu sendiri (`reports.export`, payroll
  `reports.export_payroll`), ditegakkan server termasuk akses
  langsung URL — role custom dengan permission lihat saja ditolak
  (UAT-13/UAT-14). Audit unduhan ditulis sebelum berkas dikirim;
  kegagalan audit menggagalkan unduhan. Berkas dibuat sinkron di
  memori dan tidak disimpan ke disk/IS3.
  """
  use HrisWeb, :controller

  alias Hris.{Authorization, Reports}

  def download(conn, %{"report" => report} = params) do
    user = conn.assigns.current_scope.user

    cond do
      report not in Reports.report_keys() ->
        conn
        |> put_status(:not_found)
        |> text("Laporan tidak ditemukan.")

      not Enum.all?(Reports.permissions_for(report), &Authorization.can?(user, &1)) ->
        conn
        |> put_flash(:error, "Anda tidak memiliki izin untuk mengunduh laporan ini.")
        |> redirect(to: ~p"/")

      true ->
        case Reports.build_file(report, params, user) do
          {:ok, file} ->
            # Audit dulu, baru kirim: tidak ada file keluar tanpa catatan.
            Reports.log_export!(user, file)

            conn
            |> put_resp_content_type(file.content_type)
            |> put_resp_header(
              "content-disposition",
              ~s(attachment; filename="#{file.file_name}")
            )
            |> put_resp_header("cache-control", "private, no-store")
            |> put_resp_header("x-content-type-options", "nosniff")
            |> send_resp(200, file.binary)

          {:error, message} ->
            conn
            |> put_flash(:error, message)
            |> redirect(to: Reports.source_path(report))
        end
    end
  end
end
