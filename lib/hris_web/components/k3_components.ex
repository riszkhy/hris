defmodule HrisWeb.K3Components do
  @moduledoc """
  Komponen layar K3 (FR-19 Sprint 21): badge status/jenis/
  keparahan nowrap pola rapihan onboarding + pesan error konteks
  `Hris.Safety` dalam Bahasa Indonesia.
  """
  use Phoenix.Component

  alias Hris.Safety.{CorrectiveAction, Report}

  attr :status, :string, required: true

  def k3_status_badge(assigns) do
    ~H"""
    <span class={["badge whitespace-nowrap", status_class(@status)]}>
      {Report.status_label(@status)}
    </span>
    """
  end

  defp status_class("baru"), do: "badge-warning"
  defp status_class("triase"), do: "badge-info"
  defp status_class("investigasi"), do: "badge-info"
  defp status_class("tindakan_korektif"), do: "badge-secondary"
  defp status_class("verifikasi"), do: "badge-accent"
  defp status_class("ditutup"), do: "badge-success"
  defp status_class("ditolak"), do: "badge-ghost"
  defp status_class(_status), do: "badge-ghost"

  attr :kind, :string, required: true

  def k3_kind_badge(assigns) do
    ~H"""
    <span class="badge badge-outline whitespace-nowrap">{Report.kind_label(@kind)}</span>
    """
  end

  attr :severity, :string, default: nil

  def k3_severity_badge(assigns) do
    ~H"""
    <span class={["badge whitespace-nowrap", severity_class(@severity)]}>
      {Report.severity_label(@severity)}
    </span>
    """
  end

  defp severity_class(severity) when severity in ~w(berat fatal potensial_berat),
    do: "badge-error"

  defp severity_class("sedang"), do: "badge-warning"
  defp severity_class(severity) when severity in ~w(ringan potensial_ringan), do: "badge-ghost"
  defp severity_class(_severity), do: "badge-ghost"

  attr :status, :string, required: true

  def capa_status_badge(assigns) do
    ~H"""
    <span class={["badge whitespace-nowrap", capa_class(@status)]}>
      {CorrectiveAction.status_label(@status)}
    </span>
    """
  end

  defp capa_class("terbuka"), do: "badge-warning"
  defp capa_class("selesai_menunggu_verifikasi"), do: "badge-info"
  defp capa_class("terverifikasi"), do: "badge-success"
  defp capa_class("dibatalkan"), do: "badge-ghost"
  defp capa_class(_status), do: "badge-ghost"

  @doc "Pesan error konteks Safety untuk flash layar."
  def error_message(:unauthorized),
    do: "Anda tidak memiliki izin untuk aksi K3 ini."

  def error_message(:invalid_status),
    do: "Status laporan tidak memungkinkan aksi ini. Muat ulang halaman."

  def error_message(:rate_limited),
    do:
      "Batas 10 laporan K3 per jam tercapai. Tunggu sebentar lalu coba lagi; laporan darurat sampaikan langsung ke atasan/HR."

  def error_message(:too_many_photos), do: "Foto maks 5 berkas per laporan."

  def error_message(:storage_not_configured),
    do:
      "Penyimpanan foto belum terkonfigurasi di produksi, upload diblokir. " <>
        "Laporan tanpa foto tetap bisa dikirim; hubungi admin untuk memasang secret R2_*."

  def error_message(:occurred_in_future), do: "Waktu kejadian tidak boleh di masa depan."
  def error_message(:invalid_occurred_at), do: "Waktu kejadian tidak valid."
  def error_message(:invalid_kind), do: "Jenis laporan tidak valid."

  def error_message(:invalid_severity),
    do:
      "Keparahan tidak cocok dengan jenis laporan (cedera/kerusakan: ringan–fatal; lainnya: potensial)."

  def error_message(:classification_reason_required),
    do: "Mengubah klasifikasi jenis wajib disertai alasan tercatat."

  def error_message(:investigator_not_found), do: "Investigator tidak ditemukan/tidak aktif."
  def error_message(:invalid_external_status), do: "Status pelaporan eksternal tidak valid."
  def error_message(:reason_required), do: "Alasan wajib diisi."
  def error_message(:duplicate_self), do: "Laporan tidak bisa menjadi duplikat dirinya sendiri."
  def error_message(:duplicate_not_found), do: "Laporan utama duplikat tidak ditemukan."

  def error_message(:duplicate_target_rejected),
    do: "Laporan utama duplikat sudah ditolak; pilih laporan lain."

  def error_message(:investigation_required),
    do: "Keparahan ini wajib investigasi; jalur cepat tidak diperbolehkan."

  def error_message(:evidence_required),
    do: "Bukti selesai wajib: isi catatan bukti dan/atau lampirkan foto."

  def error_message(:verifier_is_executor),
    do: "Verifikator tidak boleh pelaksana CAPA yang sama."

  def error_message(:invalid_decision), do: "Keputusan verifikasi tidak valid."
  def error_message(:capa_still_active), do: "Masih ada CAPA aktif; selesaikan/batalkan dulu."

  def error_message(:capa_not_verified),
    do: "Semua CAPA harus terverifikasi (atau dibatalkan beralasan) sebelum laporan ditutup."

  def error_message(:capa_required),
    do: "Laporan butuh minimal satu CAPA terverifikasi atau pernyataan tidak perlu tindakan."

  def error_message(:catalog_required), do: "Pilih katalog pelatihan K3."
  def error_message(:catalog_not_k3), do: "Katalog harus kategori Keselamatan & K3."
  def error_message(:catalog_not_found), do: "Katalog pelatihan tidak ditemukan."
  def error_message(:invalid_context), do: "Konteks lampiran tidak valid."
  def error_message(:document_file_required), do: "Pilih berkas terlebih dahulu."

  def error_message(:document_invalid_type),
    do: "Format berkas harus jpg, png, webp, atau PDF (ekstensi dan tipe harus cocok)."

  def error_message(:document_content_mismatch),
    do: "Isi berkas tidak cocok dengan formatnya; berkas ditolak."

  def error_message(:document_too_large), do: "Berkas maks 10 MB."

  def error_message({:storage_failed, _reason}),
    do: "Berkas gagal disimpan ke storage, coba lagi."

  def error_message(%Ecto.Changeset{} = changeset) do
    errors =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.flat_map(fn {field, messages} ->
        Enum.map(messages, &"#{field} #{&1}")
      end)

    "Periksa isian: " <> Enum.join(errors, "; ")
  end

  def error_message(_other), do: "Aksi K3 gagal. Coba lagi."
end
