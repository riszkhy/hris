defmodule HrisWeb.SelfieController do
  @moduledoc """
  Sajikan selfie check-in hanya untuk pemiliknya dan pemegang izin attendance.view
  (FR-03). File tidak pernah static publik; akses diperiksa
  server-side di sini sebelum byte dikirim dari storage.
  """
  use HrisWeb, :controller

  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Repo

  def show(conn, %{"id" => id}) do
    user = conn.assigns.current_scope.user
    attendance = Attendance.get_attendance!(id) |> Repo.preload(:employee)

    cond do
      is_nil(attendance.selfie_key) ->
        conn |> put_status(:not_found) |> text("Selfie tidak ada.")

      Hris.Authorization.can?(user, "attendance.view") or attendance.employee.user_id == user.id ->
        case Storage.fetch(attendance.selfie_key) do
          {:ok, binary, content_type} ->
            conn
            |> put_resp_content_type(attendance.selfie_content_type || content_type)
            |> put_resp_header("cache-control", "private, no-store")
            |> send_resp(200, binary)

          {:error, _} ->
            conn |> put_status(:not_found) |> text("Selfie tidak ditemukan di storage.")
        end

      true ->
        conn
        |> put_status(:forbidden)
        |> text("Selfie hanya untuk pemiliknya dan yang berizin melihat absensi.")
    end
  end
end
