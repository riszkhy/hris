defmodule HrisWeb.DoctorNoteController do
  @moduledoc """
  Sajikan lampiran surat dokter cuti sakit hanya untuk pemegang izin leave.view dan
  karyawan pemiliknya (FR-06), sama seperti selfie check-in.
  File tidak pernah static publik; akses diperiksa server-side di
  sini sebelum byte dikirim dari storage.
  """
  use HrisWeb, :controller

  alias Hris.Attendance.Storage
  alias Hris.Leave
  alias Hris.Repo

  def show(conn, %{"id" => id}) do
    user = conn.assigns.current_scope.user
    request = Leave.get_request!(id) |> Repo.preload(:employee)

    cond do
      is_nil(request.attachment_key) ->
        conn |> put_status(:not_found) |> text("Surat dokter tidak ada.")

      Hris.Authorization.can?(user, "leave.view") or request.employee.user_id == user.id ->
        case Storage.fetch(request.attachment_key) do
          {:ok, binary, content_type} ->
            conn
            |> put_resp_content_type(request.attachment_content_type || content_type)
            |> put_resp_header("cache-control", "private, no-store")
            |> send_resp(200, binary)

          {:error, _} ->
            conn |> put_status(:not_found) |> text("Surat dokter tidak ditemukan di storage.")
        end

      true ->
        conn
        |> put_status(:forbidden)
        |> text("Surat dokter hanya untuk pemiliknya dan yang berizin melihat cuti.")
    end
  end
end
