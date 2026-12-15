defmodule HrisWeb.PageController do
  use HrisWeb, :controller

  @doc """
  Pintu masuk: HR diarahkan ke Dashboard HR (Sprint 9), peran lain
  yang sudah login ke Beranda Saya (FR-08), belum login ke halaman
  log in. Tidak ada halaman publik.
  """
  def home(conn, _params) do
    user = conn.assigns[:current_scope] && conn.assigns.current_scope.user

    cond do
      user && user.must_change_password -> redirect(conn, to: ~p"/users/ganti-password")
      user && Hris.Authorization.can?(user, "dashboard.view") -> redirect(conn, to: ~p"/hr")
      user -> redirect(conn, to: ~p"/beranda-saya")
      true -> redirect(conn, to: ~p"/users/log-in")
    end
  end
end
