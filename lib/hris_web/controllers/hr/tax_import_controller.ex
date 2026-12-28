defmodule HrisWeb.Hr.TaxImportController do
  @moduledoc """
  Unduhan template CSV impor profil pajak + saldo awal (Sprint 22
  FR-20 §6.2). Gate `payroll.tax` server-side. Template hanya
  header; kolom nomor NPWP/NIK memang tidak ada (hanya status).
  """
  use HrisWeb, :controller

  plug :require_tax_permission

  defp require_tax_permission(conn, _opts),
    do: HrisWeb.UserAuth.require_permission(conn, "payroll.tax")

  def template(conn, _params) do
    conn
    |> put_resp_content_type("text/csv")
    |> put_resp_header(
      "content-disposition",
      ~s(attachment; filename="template-impor-pajak.csv")
    )
    |> send_resp(200, Hris.Payroll.tax_import_template_csv())
  end
end
