defmodule HrisWeb.DocumentComponents do
  @moduledoc """
  Komponen tampilan dokumen karyawan (FR-11 Sprint 13) dipakai
  halaman HR, Dokumen Saya, dan Dokumen Bawahan: banner storage,
  ringkasan kelengkapan, dan kartu seri versi dokumen. Murni
  tampilan — otorisasi tetap di `Hris.Documents` + controller.
  """
  use HrisWeb, :html

  alias Hris.Documents

  @doc "Banner pagar pengaman storage produksi belum S3 (spesifikasi §5.3)."
  def storage_banner(assigns) do
    ~H"""
    <div
      :if={Documents.storage_blocked?()}
      id="document-storage-warning"
      class="alert alert-warning"
      role="alert"
    >
      <p>
        Penyimpanan dokumen karyawan belum terkonfigurasi ke object storage
        (IS3) di produksi, jadi upload dokumen diblokir supaya arsip tidak
        hilang saat deploy. Hubungi admin untuk memasang secret <code>R2_*</code>.
      </p>
    </div>
    """
  end

  attr :completeness, :map, required: true
  attr :id, :string, default: "document-completeness"

  @doc "Badge kelengkapan dokumen wajib per jenis (hijau terpenuhi, kuning kurang)."
  def completeness_summary(assigns) do
    ~H"""
    <section id={@id} class="rounded-box bg-base-200/60 p-4">
      <h2 class="font-semibold">
        Dokumen wajib: {length(@completeness.fulfilled)}/{length(@completeness.required)} terpenuhi
      </h2>
      <p :if={@completeness.missing != []} class="mt-1 text-sm">
        Kurang: {Enum.map_join(@completeness.missing, ", ", &Documents.kind_label/1)}.
        Serahkan berkasnya ke HR untuk diarsipkan.
      </p>
      <p :if={@completeness.missing == []} class="mt-1 text-sm">
        Semua dokumen wajib sudah lengkap.
      </p>
      <div class="mt-2 flex flex-wrap gap-2">
        <span
          :for={kind <- @completeness.required}
          class={[
            "badge h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium",
            if(kind in @completeness.fulfilled, do: "badge-success", else: "badge-warning")
          ]}
        >
          {Documents.kind_label(kind)}: {if kind in @completeness.fulfilled,
            do: "ada",
            else: "belum ada"}
        </span>
      </div>
    </section>
    """
  end

  attr :group, :map, required: true
  attr :today, :any, required: true
  attr :manage, :boolean, default: false
  attr :employee_name, :string, default: nil

  @doc """
  Kartu satu seri dokumen: versi berlaku + riwayat versi lama
  terlipat. Tombol kelola (ganti/hapus) hanya bila `manage`, dan
  hanya dirender halaman HR — halaman atasan/pemilik murni baca.
  """
  def document_series_card(assigns) do
    ~H"""
    <article
      id={"document-series-#{@group.series_id}"}
      class="rounded-box bg-base-200/60 p-4 ring-1 ring-base-300/60"
    >
      <p :if={@employee_name} class="text-sm font-semibold">{@employee_name}</p>
      <h3 class="font-semibold">{Documents.document_label(@group.latest)}</h3>

      <div :if={@group.current}>
        <.document_version_row document={@group.current} today={@today} manage={@manage} current />
      </div>
      <p
        :if={is_nil(@group.current)}
        id={"document-series-#{@group.series_id}-no-current"}
        class="mt-2 text-sm text-warning"
      >
        Tidak ada versi berlaku (versi berlaku terakhir dihapus). Versi lama
        tidak otomatis berlaku lagi — HR perlu mengupload/ganti versi baru.
      </p>

      <details :if={old_versions(@group) != []} class="mt-3">
        <summary class="flex min-h-11 cursor-pointer items-center text-sm font-medium">
          Riwayat versi lama ({length(old_versions(@group))})
        </summary>
        <div class="space-y-3">
          <.document_version_row
            :for={document <- old_versions(@group)}
            document={document}
            today={@today}
            manage={@manage}
          />
        </div>
      </details>

      <div :if={@manage} class="mt-3 flex flex-wrap gap-2">
        <button
          type="button"
          id={"replace-document-#{@group.latest.id}"}
          phx-click="select_replace"
          phx-value-id={@group.latest.id}
          class="btn btn-primary btn-soft min-h-11"
        >
          Ganti versi
        </button>
      </div>
    </article>
    """
  end

  attr :groups, :list, required: true
  attr :today, :any, required: true
  attr :manage, :boolean, default: false

  @doc "Daftar seri dikelompokkan per jenis (urutan KTP/KK/ijazah/kontrak/sertifikat/lainnya)."
  def document_groups_by_kind(assigns) do
    assigns = assign(assigns, :by_kind, Enum.chunk_by(assigns.groups, & &1.kind))

    ~H"""
    <div :for={kind_groups <- @by_kind} class="space-y-3">
      <h3 class="font-semibold text-base-content/80">
        {Documents.kind_label(hd(kind_groups).kind)}
      </h3>
      <.document_series_card
        :for={group <- kind_groups}
        group={group}
        today={@today}
        manage={@manage}
      />
    </div>
    """
  end

  defp old_versions(group), do: Enum.reject(group.versions, & &1.is_current)

  attr :document, :map, required: true
  attr :today, :any, required: true
  attr :manage, :boolean, default: false
  attr :current, :boolean, default: false

  defp document_version_row(assigns) do
    ~H"""
    <div id={"document-#{@document.id}"} class="mt-2 space-y-1 text-sm">
      <p class="flex flex-wrap items-center gap-2">
        <span class={[
          "badge h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium",
          if(@current, do: "badge-success", else: "badge-outline")
        ]}>
          {if @current, do: "Berlaku", else: "Versi lama"} · v{@document.version}
        </span>
        <span
          :if={@document.expires_on}
          class={[
            "badge h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium",
            expiry_badge_class(Documents.expiry_status(@document, @today))
          ]}
        >
          Kedaluwarsa {format_date(@document.expires_on)}{expiry_suffix(
            Documents.expiry_status(@document, @today),
            @document,
            @today
          )}
        </span>
      </p>
      <p class="break-all">{@document.original_filename} ({format_size(@document.byte_size)})</p>
      <p class="text-base-content/70">
        Diupload {format_datetime(@document.inserted_at)} WIB
        <span :if={@document.uploaded_by}>oleh {@document.uploaded_by.email}</span>
      </p>
      <p :if={@document.note} class="text-base-content/70">Catatan: {@document.note}</p>
      <div class="flex flex-wrap gap-2 pt-1">
        <.link
          href={~p"/dokumen/#{@document.id}"}
          target="_blank"
          rel="noopener"
          id={"view-document-#{@document.id}"}
          class="btn btn-ghost btn-soft min-h-11"
        >
          Lihat
        </.link>
        <.link
          href={~p"/dokumen/#{@document.id}?unduh=1"}
          id={"download-document-#{@document.id}"}
          class="btn btn-ghost btn-soft min-h-11"
        >
          Unduh
        </.link>
        <button
          :if={@manage}
          type="button"
          id={"delete-document-#{@document.id}"}
          phx-click="select_delete"
          phx-value-id={@document.id}
          class="btn btn-error btn-soft min-h-11"
        >
          Hapus
        </button>
      </div>
    </div>
    """
  end

  defp expiry_badge_class(:expired), do: "badge-error"
  defp expiry_badge_class(:expiring), do: "badge-warning"
  defp expiry_badge_class(_other), do: "badge-outline"

  defp expiry_suffix(:expired, _document, _today), do: " — sudah kedaluwarsa"

  defp expiry_suffix(:expiring, document, today),
    do: " — #{Date.diff(document.expires_on, today)} hari lagi"

  defp expiry_suffix(_status, _document, _today), do: ""

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp format_datetime(datetime), do: Hris.Attendance.format_jakarta_datetime(datetime)

  defp format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_size(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_size(bytes), do: "#{Float.round(bytes / (1024 * 1024), 1)} MB"
end
