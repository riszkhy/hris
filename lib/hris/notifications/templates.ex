defmodule Hris.Notifications.Templates do
  @moduledoc """
  Pola judul/isi notifikasi Bahasa Indonesia per peristiwa (FR-10
  Sprint 12, spesifikasi §8.2) + format tanggal Indonesia. Satu
  sumber isi untuk in-app dan email. Tanpa nominal gaji, tanpa
  alasan pengajuan (alasan penolakan untuk pemohon sendiri boleh),
  tanpa isi surat dokter/dokumen, tanpa koordinat GPS/selfie.
  """

  alias Hris.Attendance
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Overtime

  @months ~w(Januari Februari Maret April Mei Juni Juli Agustus September Oktober November Desember)
  @months_short ~w(Jan Feb Mar Apr Mei Jun Jul Agu Sep Okt Nov Des)

  @doc "Tanggal Indonesia penuh: `21 Desember 2026`."
  def format_date(%Date{} = date) do
    "#{date.day} #{Enum.at(@months, date.month - 1)} #{date.year}"
  end

  @doc "Tanggal Indonesia singkat: `21 Des 2026`."
  def format_date_short(%Date{} = date) do
    "#{date.day} #{Enum.at(@months_short, date.month - 1)} #{date.year}"
  end

  @doc "Rentang tanggal singkat: `21 Nov–20 Des 2026` (tahun sekali bila sama)."
  def format_date_range(%Date{} = start_date, %Date{} = end_date) do
    if start_date.year == end_date.year do
      "#{start_date.day} #{Enum.at(@months_short, start_date.month - 1)}–#{format_date_short(end_date)}"
    else
      "#{format_date_short(start_date)}–#{format_date_short(end_date)}"
    end
  end

  @doc "Rentang tanggal cuti: satu tanggal bila mulai = selesai."
  def format_leave_dates(%Date{} = start_date, %Date{} = end_date) do
    if start_date == end_date do
      format_date(start_date)
    else
      "#{format_date(start_date)} s.d. #{format_date(end_date)}"
    end
  end

  @doc "Tanggal lembur (waktu Jakarta dari `planned_start_at`)."
  def overtime_date(request) do
    request.planned_start_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
  end

  def overtime_when(request) do
    date = format_date(overtime_date(request))
    duration = Overtime.format_minutes(Overtime.Request.planned_minutes(request))
    "tanggal #{date} (#{duration})"
  end

  def leave_label(request), do: LeaveRequest.leave_type_label(request.leave_type)

  @doc """
  Label notifikasi/email (FR-21 §3.5): jenis sensitif (keguguran,
  pendampingan keguguran, berduka) hanya disebut "Cuti khusus" —
  jenis persisnya tidak masuk judul/isi/email.
  """
  def leave_notify_label(request) do
    if LeaveRequest.sensitive?(request.leave_type) do
      "Cuti khusus"
    else
      leave_label(request)
    end
  end

  def leave_when(request) do
    "#{leave_notify_label(request)} tanggal #{format_leave_dates(request.start_date, request.end_date)}"
  end

  @doc "Kategori notifikasi pengajuan: cuti khusus terpisah (FR-21 §6)."
  def leave_category(request) do
    if LeaveRequest.special?(request.leave_type), do: "cuti_khusus", else: nil
  end

  @doc """
  Template peristiwa dokumen kedaluwarsa (P4, FR-11 Sprint 13):
  tipe + template disiapkan Sprint 12, pemicunya worker pengingat
  harian Sprint 13. `dedupe_key` per dokumen + tanggal kedaluwarsa
  (dua sertifikat sejenis tidak saling menelan), `path` per
  penerima (HR halaman dokumen, atasan `/atasan/dokumen`, pemilik
  `/dokumen-saya`). Tanpa nama berkas, tanpa isi dokumen.
  """
  def document_expiring(employee, document, days_left, path) do
    %{
      event_type: "document_expiring",
      category: "pengingat",
      title: "Dokumen karyawan mau kedaluwarsa",
      body:
        "Dokumen #{Hris.Documents.document_label(document)} #{employee.name} " <>
          "(#{employee.employee_code}) kedaluwarsa " <>
          "#{format_date(document.expires_on)} (#{days_left} hari lagi).",
      path: path,
      entity_type: "employee_document",
      entity_id: document.id,
      dedupe_key: "document_expiring:#{document.id}:#{document.expires_on}"
    }
  end
end
