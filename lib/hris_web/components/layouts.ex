defmodule HrisWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use HrisWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  # Enam menu sisi karyawan (FR-08). Lembur Saya tetap ada sebagai
  # menu tambahan di header desktop; enam menu ini yang tampil di
  # navigasi bawah HP.
  @employee_menus [
    {"/beranda-saya", "Beranda", "hero-home"},
    {"/profil-saya", "Profil", "hero-user-circle"},
    {"/absensi-saya", "Absensi", "hero-clock"},
    {"/shift-saya", "Shift", "hero-calendar-days"},
    {"/cuti-saya", "Cuti", "hero-sun"},
    {"/slip-gaji-saya", "Slip Gaji", "hero-banknotes"}
  ]

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :current_path, :string,
    default: nil,
    doc: "path halaman aktif untuk penanda menu karyawan (FR-08)"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :employee_menus, @employee_menus)

    ~H"""
    <header class="bg-[#0b3d2e] text-white px-4 sm:px-6 lg:px-8 py-2">
      <div class="flex flex-wrap items-center gap-x-4 gap-y-1">
        <a href="/" class="flex items-center gap-2 min-h-11">
          <img src={~p"/images/icons/icon-192.png"} width="32" height="32" alt="" class="rounded" />
          <span class="text-base font-bold tracking-wide">HRIS</span>
        </a>
        <nav :if={@current_scope && @current_scope.user} class="hidden md:block">
          <ul class="flex flex-wrap items-center gap-x-1">
            <li :for={{path, label, _icon} <- @employee_menus}>
              <.link
                navigate={path}
                class={[
                  "inline-flex min-h-11 items-center rounded px-3 py-2 text-sm hover:bg-white/10",
                  @current_path == path &&
                    "bg-yellow-400 font-semibold text-[#0b3d2e] hover:bg-yellow-400"
                ]}
              >
                {label} Saya
              </.link>
            </li>
            <li>
              <.link
                navigate={~p"/lembur-saya"}
                class="inline-flex min-h-11 items-center rounded px-3 py-2 text-sm hover:bg-white/10"
              >
                Lembur Saya
              </.link>
            </li>
          </ul>
        </nav>
        <div class="ms-auto">
          <.theme_toggle />
        </div>
      </div>
      <nav
        :if={@current_scope && @current_scope.user && @current_scope.user.role in ["atasan", "hr"]}
        class="mt-1 border-t border-white/15 pt-1"
      >
        <ul class="flex flex-wrap items-center gap-x-1 text-sm">
          <%= if @current_scope.user.role == "hr" do %>
            <li>
              <.link
                navigate={~p"/hr/karyawan"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Karyawan</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/impor-karyawan"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Impor</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/departemen"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Departemen</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/jabatan"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Jabatan</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/peran"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Peran</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/shift"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Shift</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/jadwal"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Jadwal</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/absensi"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Absensi</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/lembur"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Lembur</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/harian-21"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Harian 21</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/cuti"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Cuti</.link>
            </li>
            <li>
              <.link
                navigate={~p"/hr/penggajian"}
                class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
              >Penggajian</.link>
            </li>
          <% end %>
          <li>
            <.link
              navigate={~p"/atasan/lembur"}
              class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
            >
              Lembur Bawahan
            </.link>
          </li>
          <li>
            <.link
              navigate={~p"/atasan/cuti"}
              class="inline-flex min-h-11 items-center rounded px-2 py-2 hover:bg-white/10"
            >
              Cuti Bawahan
            </.link>
          </li>
        </ul>
      </nav>
    </header>

    <main class="px-4 py-6 pb-24 sm:px-6 md:pb-10 lg:px-8">
      <div class="mx-auto max-w-6xl space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <nav
      :if={@current_scope && @current_scope.user}
      id="employee-bottom-nav"
      class="fixed inset-x-0 bottom-0 z-40 border-t border-white/15 bg-[#0b3d2e] text-white md:hidden"
      aria-label="Menu karyawan"
    >
      <ul class="grid grid-cols-6">
        <li :for={{path, label, icon} <- @employee_menus}>
          <.link
            navigate={path}
            class={[
              "flex min-h-14 flex-col items-center justify-center gap-0.5 px-1 py-2 text-[11px] leading-tight",
              @current_path == path && "bg-yellow-400 font-semibold text-[#0b3d2e]"
            ]}
          >
            <.icon name={icon} class="size-5" />
            <span>{label}</span>
          </.link>
        </li>
      </ul>
    </nav>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
