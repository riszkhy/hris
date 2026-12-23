defmodule HrisWeb.ReportExportComponents do
  @moduledoc """
  Tombol "Unduh Laporan" Sprint 11 (FR-09) untuk layar sumber HR.

  Dropdown murni `<details>` (tanpa JS baru): pilihan CSV/XLSX/PDF
  menaut ke endpoint `GET /hr/laporan/:report` membawa filter layar
  saat itu sebagai query parameter. Laporan dataset ganda
  (lembur/cuti/payroll) menampilkan dua pilihan CSV berlabel dataset,
  karena satu CSV tidak memuat dua tabel; XLSX-nya dua sheet dan
  PDF-nya ringkas (dinyatakan lewat `pdf_note`).

  Render hanya bila user punya permission export laporan itu —
  pengecekan `Hris.Authorization.can?/2` dilakukan pemanggil dengan
  `:if`, server tetap menolak akses langsung tanpa permission.
  """
  use Phoenix.Component

  import HrisWeb.CoreComponents, only: [icon: 1]

  attr :id, :string,
    required: true,
    doc: "id unik per layar, mis. \"unduh-laporan-absensi\" (dipakai test)"

  attr :report, :string,
    required: true,
    doc: "nama laporan endpoint: absensi/lembur/cuti/payroll/karyawan/harian21"

  attr :params, :map,
    default: %{},
    doc: "filter layar saat itu (kunci string); nilai nil/\"\" tidak ikut terkirim"

  attr :datasets, :list,
    default: [],
    doc: "dataset ganda CSV: [{nilai_dataset, label}], mis. [{\"pengajuan\", \"Pengajuan\"}]"

  attr :pdf_note, :string,
    default: nil,
    doc: "catatan batas PDF ringkas (lembur/cuti/payroll), tampil di menu"

  attr :class, :string, default: nil

  def report_export_button(assigns) do
    assigns = assign(assigns, :links, links(assigns))

    ~H"""
    <details id={@id} class={["dropdown", @class]}>
      <summary class="btn btn-outline min-h-11" aria-label="Unduh laporan">
        <.icon name="hero-arrow-down-tray" class="size-5" /> Unduh Laporan
        <.icon name="hero-chevron-down" class="size-4" />
      </summary>
      <ul class="menu dropdown-content z-10 mt-2 w-72 max-w-[calc(100vw-2rem)] rounded-box bg-base-100 p-2 shadow ring-1 ring-base-300">
        <li :for={link <- @links}>
          <a id={link.id} href={link.href} class="min-h-11" download>{link.label}</a>
        </li>
        <li :if={@pdf_note} class="px-3 py-2 text-xs leading-5 text-base-content/60">
          {@pdf_note}
        </li>
      </ul>
    </details>
    """
  end

  defp links(%{id: id, report: report, params: params, datasets: datasets}) do
    csv_links =
      case datasets do
        [] ->
          [%{id: "#{id}-csv", label: "CSV", href: href(report, "csv", nil, params)}]

        datasets ->
          for {dataset, label} <- datasets do
            %{
              id: "#{id}-csv-#{dataset}",
              label: "CSV — #{label}",
              href: href(report, "csv", dataset, params)
            }
          end
      end

    xlsx_label =
      if datasets == [], do: "XLSX (Excel)", else: "XLSX (Excel, #{length(datasets)} sheet)"

    csv_links ++
      [
        %{id: "#{id}-xlsx", label: xlsx_label, href: href(report, "xlsx", nil, params)},
        %{id: "#{id}-pdf", label: "PDF", href: href(report, "pdf", nil, params)}
      ]
  end

  defp href(report, format, dataset, params) do
    query =
      [{"format", format}] ++
        if(dataset, do: [{"dataset", dataset}], else: []) ++
        filter_params(params)

    "/hr/laporan/#{report}?" <> URI.encode_query(query)
  end

  # Filter kosong tidak dikirim supaya endpoint memakai bawaannya;
  # urutan kunci tetap (terurut) agar tautan stabil.
  defp filter_params(params) do
    params
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Enum.map(fn {key, value} -> {key, to_string(value)} end)
  end
end
