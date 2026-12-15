defmodule HrisWeb.Hr.EmployeeImportController do
  @moduledoc """
  Unduhan template CSV impor karyawan (Sprint 8).

  Ditegakkan plug izin `employees.import` server-side (Sprint 10). Template hanya berisi baris
  header — sengaja tanpa baris contoh supaya tidak ada data contoh
  yang ikut terimpor; contoh pengisian ada sebagai teks di halaman
  impor.
  """
  use HrisWeb, :controller

  plug :require_import_permission

  defp require_import_permission(conn, _opts),
    do: HrisWeb.UserAuth.require_permission(conn, "employees.import")

  alias Hris.Employees.Import

  def template(conn, _params) do
    conn
    |> put_resp_content_type("text/csv")
    |> put_resp_header(
      "content-disposition",
      ~s(attachment; filename="template-impor-karyawan.csv")
    )
    |> send_resp(200, Import.template_csv())
  end
end
