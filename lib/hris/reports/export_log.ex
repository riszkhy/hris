defmodule Hris.Reports.ExportLog do
  @moduledoc """
  Audit satu unduhan laporan (Sprint 11 FR-09). Ditulis sebelum
  berkas dikirim; bila tulis gagal, unduhan gagal — tidak ada file
  keluar tanpa catatan. Dataset ganda (lembur/cuti/payroll) dalam
  satu berkas XLSX/PDF menulis satu baris per dataset.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @reports ~w(absensi lembur lembur_ringkasan cuti cuti_saldo payroll
              payroll_belum_ada_slip karyawan harian21 rekrutmen appraisal
              appraisal_distribusi appraisal_ringkasan pelatihan_sesi
              pelatihan_peserta pelatihan_kepatuhan pelatihan_kepatuhan_ringkasan
              onboarding onboarding_tugas offboarding offboarding_tugas
              tukar_shift tukar_shift_distribusi
              pph21 pph21_bpmp pph21_bpa1 pph21_bp21 pph21_tahunan
              k3 k3_capa k3_statistik bpjs bpjs_ringkasan thr thr_ringkasan thr_belum_berhak)
  @formats ~w(csv xlsx pdf)

  schema "report_export_logs" do
    field :report, :string
    field :format, :string
    field :filters, :map, default: %{}
    field :row_count, :integer
    field :file_name, :string

    belongs_to :actor, Hris.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def reports, do: @reports
  def formats, do: @formats

  def changeset(log, attrs) do
    log
    |> cast(attrs, [:actor_id, :report, :format, :filters, :row_count, :file_name])
    |> validate_required([:actor_id, :report, :format, :row_count, :file_name])
    |> validate_inclusion(:report, @reports)
    |> validate_inclusion(:format, @formats)
    |> validate_number(:row_count, greater_than_or_equal_to: 0)
    |> assoc_constraint(:actor)
  end
end
