defmodule HrisWeb.Hr.EmployeeImportController do
  @moduledoc """
  Unduhan template CSV impor karyawan (Sprint 8).

  Rute ini di belakang plug `:require_hr_user` (server-side, peran
  `hr` saja) sama seperti area HR lain. Template hanya berisi baris
  header — sengaja tanpa baris contoh supaya tidak ada data contoh
  yang ikut terimpor; contoh pengisian ada sebagai teks di halaman
  impor.
  """
  use HrisWeb, :controller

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
