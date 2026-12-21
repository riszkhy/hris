defmodule HrisWeb.PublicRecruitmentHTML do
  @moduledoc "Template halaman publik lowongan (layout ramping, tanpa menu internal)."
  use HrisWeb, :html

  embed_templates "public_recruitment_html/*"

  attr :flash, :map, required: true
  slot :inner_block, required: true

  def public_shell(assigns) do
    ~H"""
    <div class="mx-auto flex min-h-dvh w-full max-w-3xl flex-col px-4 py-6">
      <header class="flex items-center gap-3 pb-6">
        <img
          src={~p"/images/icons/icon-192.png"}
          width="40"
          height="40"
          alt=""
          class="rounded-lg"
        />
        <div>
          <p class="text-lg font-bold tracking-wide">HRIS</p>
          <p class="text-sm text-base-content/70">Lowongan kerja</p>
        </div>
        <.link navigate={~p"/lowongan"} class="btn btn-ghost ms-auto min-h-11">
          Semua lowongan
        </.link>
      </header>

      <div :if={@flash["error"]} id="public-flash-error" class="alert alert-error mb-4" role="alert">
        {@flash["error"]}
      </div>
      <div :if={@flash["info"]} id="public-flash-info" class="alert alert-info mb-4" role="alert">
        {@flash["info"]}
      </div>

      <main class="flex-1">
        {render_slot(@inner_block)}
      </main>

      <footer class="pt-8 text-center text-xs text-base-content/60">
        HRIS — halaman lowongan publik. Data lamaran diproses untuk keperluan rekrutmen.
      </footer>
    </div>
    """
  end

  def format_date(nil), do: "tanpa batas"
  def format_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")

  def status_label(status), do: Hris.Employees.Employee.status_label(status)
end
