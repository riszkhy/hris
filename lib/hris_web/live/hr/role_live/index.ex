defmodule HrisWeb.Hr.RoleLive.Index do
  @moduledoc "Rute lama /hr/peran -> Setting Pengguna (Sprint 10, khusus System Admin)."
  use HrisWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, redirect(socket, to: ~p"/setting/pengguna")}
  end

  @impl true
  def render(assigns), do: ~H""
end
