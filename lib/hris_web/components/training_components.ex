defmodule HrisWeb.TrainingComponents do
  @moduledoc """
  Komponen bersama layar pelatihan (FR-14 Sprint 16): badge
  status sesi/peserta/kepatuhan, pesan error konteks, dan kartu
  peserta untuk Pelatihan Saya / Pelatihan Bawahan. Data yang
  dirender selalu sudah terfilter konteks `Hris.Training`; biaya
  tidak pernah masuk komponen sisi karyawan/atasan.
  """
  use Phoenix.Component

  import HrisWeb.CoreComponents, only: [icon: 1]

  alias Hris.Training
  alias Hris.Training.{Catalog, Participant, Session}

  ## Pesan error konteks pelatihan

  def error_message(:unauthorized),
    do: "Anda tidak memiliki izin mengelola pelatihan (training.manage)."

  def error_message(:catalog_not_found), do: "Katalog pelatihan tidak ditemukan."
  def error_message(:catalog_inactive), do: "Katalog nonaktif tidak bisa dibuatkan sesi baru."
  def error_message(:catalog_locked), do: "Katalog sesi tidak bisa diganti."

  def error_message(:catalog_has_sessions),
    do: "Katalog yang sudah punya sesi tidak bisa dihapus; nonaktifkan saja."

  def error_message(:invalid_scope), do: "Cakupan departemen/jabatan tidak valid."
  def error_message(:session_closed), do: "Sesi sudah selesai/dibatalkan dan tidak bisa diubah."
  def error_message(:session_cancelled), do: "Sesi sudah dibatalkan."
  def error_message(:session_not_started), do: "Sesi belum mulai; kehadiran belum bisa dicatat."

  def error_message(:capacity_below_registered),
    do:
      "Kapasitas tidak boleh turun di bawah jumlah peserta terdaftar. Batalkan peserta dulu bila harus mengurangi."

  def error_message(:invalid_transition),
    do: "Perubahan status sesi tidak diperbolehkan dari status saat ini."

  def error_message(:employee_not_found), do: "Karyawan tidak ditemukan."
  def error_message(:employee_inactive), do: "Karyawan nonaktif tidak bisa didaftarkan."
  def error_message(:department_not_found), do: "Departemen tidak ditemukan."

  def error_message(:trainer_cannot_be_participant),
    do: "Pemateri internal tidak bisa menjadi peserta sesi yang sama."

  def error_message(:already_registered), do: "Karyawan sudah terdaftar aktif di sesi ini."

  def error_message(:participant_not_cancellable),
    do: "Peserta hanya bisa dibatalkan dari status terdaftar/daftar tunggu."

  def error_message(:participant_not_registered),
    do: "Kehadiran/nilai/penyelesaian hanya untuk peserta terdaftar (bukan daftar tunggu/batal)."

  def error_message(:invalid_attendance), do: "Kehadiran tidak valid."
  def error_message(:invalid_completion), do: "Penyelesaian tidak valid."
  def error_message(:invalid_score), do: "Nilai harus bilangan bulat 0-100."
  def error_message(:score_requires_attendance), do: "Nilai hanya untuk peserta hadir."

  def error_message(:completion_requires_attendance),
    do: "Penyelesaian mensyaratkan peserta hadir."

  def error_message(:completion_exists),
    do:
      "Peserta sudah dicatat penyelesaiannya; batalkan penyelesaian/sertifikat dulu sebelum mengubah kehadiran."

  def error_message(:reason_required), do: "Alasan wajib diisi untuk tindakan ini."

  def error_message(:catalog_without_certificate),
    do: "Katalog ini tidak bersertifikat."

  def error_message(:participant_not_completed),
    do: "Sertifikat hanya untuk peserta yang dinyatakan selesai."

  def error_message(:storage_not_configured),
    do:
      "Penyimpanan dokumen belum terkonfigurasi di produksi, upload diblokir. Hubungi admin untuk memasang secret R2_*."

  def error_message(:document_file_required), do: "Pilih berkas sertifikat terlebih dahulu."

  def error_message(:document_invalid_type),
    do: "Format berkas harus jpg, png, webp, atau PDF (ekstensi dan tipe harus cocok)."

  def error_message(:document_content_mismatch),
    do: "Isi berkas tidak cocok dengan formatnya (magic bytes); berkas ditolak."

  def error_message(:document_too_large), do: "Berkas melebihi batas 10 MB."

  def error_message({:storage_failed, _reason}),
    do: "Berkas gagal disimpan ke storage. Coba lagi atau hubungi admin."

  def error_message(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field}: #{Enum.join(messages, ", ")}" end)
  end

  def error_message(_reason), do: "Tindakan pelatihan gagal. Coba lagi atau hubungi HR."

  ## Badge

  attr :status, :string, required: true
  attr :overdue, :boolean, default: false

  def session_status_badge(assigns) do
    ~H"""
    <span class={["badge", session_badge_class(@status)]}>
      {Session.status_label(@status)}
    </span>
    <span :if={@overdue} class="badge badge-error badge-outline">
      Lewat jadwal, belum ditutup
    </span>
    """
  end

  defp session_badge_class("terjadwal"), do: "badge-info"
  defp session_badge_class("berjalan"), do: "badge-warning"
  defp session_badge_class("selesai"), do: "badge-success"
  defp session_badge_class("dibatalkan"), do: "badge-error"
  defp session_badge_class(_other), do: "badge-ghost"

  attr :participant, Participant, required: true
  attr :waitlist_rank, :integer, default: nil

  def participant_status_badge(assigns) do
    ~H"""
    <span class={["badge", participant_badge_class(@participant.status)]}>
      {Participant.status_label(@participant.status)}
      <span :if={@participant.status == "daftar_tunggu" and @waitlist_rank}>
        urutan ke-{@waitlist_rank}
      </span>
    </span>
    <span
      :if={@participant.status == "terdaftar" and is_nil(@participant.attendance)}
      class="badge badge-ghost"
    >
      Kehadiran belum dicatat
    </span>
    """
  end

  defp participant_badge_class("terdaftar"), do: "badge-info"
  defp participant_badge_class("daftar_tunggu"), do: "badge-warning"
  defp participant_badge_class("hadir"), do: "badge-primary"
  defp participant_badge_class("tidak_hadir"), do: "badge-error badge-outline"
  defp participant_badge_class("selesai"), do: "badge-success"
  defp participant_badge_class("tidak_selesai"), do: "badge-error"
  defp participant_badge_class("batal"), do: "badge-ghost"
  defp participant_badge_class("dibatalkan_sesi"), do: "badge-error badge-outline"
  defp participant_badge_class(_other), do: "badge-ghost"

  attr :status, :atom, required: true

  def compliance_badge(assigns) do
    ~H"""
    <span class={["badge", compliance_badge_class(@status)]}>
      {Training.compliance_status_label(@status)}
    </span>
    """
  end

  defp compliance_badge_class(:patuh), do: "badge-success"
  defp compliance_badge_class(:segera_kedaluwarsa), do: "badge-warning"
  defp compliance_badge_class(:belum_patuh), do: "badge-error"
  defp compliance_badge_class(_other), do: "badge-ghost"

  attr :catalog, Catalog, required: true

  def catalog_badges(assigns) do
    ~H"""
    <span class="badge badge-outline">{Catalog.category_label(@catalog.category)}</span>
    <span class="badge badge-ghost">{Catalog.provider_label(@catalog)}</span>
    <span :if={@catalog.has_certificate} class="badge badge-primary badge-outline">
      Bersertifikat
      <span :if={@catalog.certificate_validity_months}>
        · berlaku {@catalog.certificate_validity_months} bulan
      </span>
    </span>
    <span :if={@catalog.is_mandatory} class="badge badge-warning">Wajib</span>
    <span :if={not @catalog.active} class="badge badge-error badge-outline">Nonaktif</span>
    """
  end

  ## Kartu peserta (Pelatihan Saya / Bawahan)

  attr :participant, Participant, required: true
  attr :show_employee, :boolean, default: false
  attr :waitlist_rank, :integer, default: nil

  def participant_card(assigns) do
    participant = assigns.participant
    document = Training.current_certificate_document(participant)

    assigns =
      assigns
      |> assign(:document, document)
      |> assign(
        :unarchived,
        Training.certificate_unarchived?(participant, participant.session.catalog)
      )

    ~H"""
    <article
      id={"training-participant-#{@participant.id}"}
      class="rounded-box bg-base-200/60 p-4"
    >
      <div class="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h3 class="font-semibold">{@participant.session.catalog.title}</h3>
          <p :if={@show_employee} class="text-sm font-medium">
            {@participant.employee.name}
            <span class="opacity-70">
              ({@participant.employee.employee_code}
              <span :if={@participant.employee.department}>
                · {@participant.employee.department.name}
              </span>)
            </span>
          </p>
          <p class="text-sm opacity-80">
            {Training.session_when_label(@participant.session)} · {@participant.session.location}
          </p>
          <p class="text-sm opacity-70">
            {Catalog.category_label(@participant.session.catalog.category)} · {Catalog.provider_label(
              @participant.session.catalog
            )}
          </p>
        </div>
        <div class="flex flex-wrap gap-1">
          <.participant_status_badge participant={@participant} waitlist_rank={@waitlist_rank} />
        </div>
      </div>
      <dl class="mt-2 grid grid-cols-2 gap-2 text-sm sm:grid-cols-4">
        <div>
          <dt class="opacity-70">Kehadiran</dt>
          <dd>{Participant.attendance_label(@participant.attendance)}</dd>
        </div>
        <div>
          <dt class="opacity-70">Nilai</dt>
          <dd>{if @participant.score, do: @participant.score, else: "-"}</dd>
        </div>
        <div>
          <dt class="opacity-70">Penyelesaian</dt>
          <dd>{Participant.completion_label(@participant.completion)}</dd>
        </div>
        <div>
          <dt class="opacity-70">Sertifikat</dt>
          <dd>
            <a
              :if={@document}
              href={"/dokumen/#{@document.id}"}
              id={"training-certificate-#{@participant.id}"}
              class="link link-primary inline-flex min-h-11 items-center gap-1"
            >
              <.icon name="hero-document-check" class="size-4" /> Lihat sertifikat
            </a>
            <span :if={@unarchived} class="badge badge-warning">Sertifikat belum diarsipkan</span>
            <span :if={is_nil(@document) and not @unarchived}>-</span>
          </dd>
        </div>
      </dl>
      <p :if={@document && @document.expires_on} class="text-sm opacity-70">
        Sertifikat kedaluwarsa {Calendar.strftime(@document.expires_on, "%d/%m/%Y")}
      </p>
    </article>
    """
  end
end
