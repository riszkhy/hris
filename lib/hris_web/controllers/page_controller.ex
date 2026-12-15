defmodule HrisWeb.PageController do
  use HrisWeb, :controller

  @doc """
  Pintu masuk: sudah login diarahkan ke Beranda Saya (FR-08),
  belum login ke halaman log in. Tidak ada halaman publik.
  """
  def home(conn, _params) do
    if conn.assigns[:current_scope] && conn.assigns.current_scope.user do
      redirect(conn, to: ~p"/beranda-saya")
    else
      redirect(conn, to: ~p"/users/log-in")
    end
  end
end
