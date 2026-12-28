defmodule Hris.Thr.Run do
  @moduledoc """
  Satu run THR keagamaan (FR-22 Sprint 23 §4.1): hari raya dari
  daftar usulan + lainnya, tahun, tanggal hari raya + tanggal
  bayar diisi HR (sistem tidak mengarang kalender hari raya;
  tanggal bayar default H-7, peringatan bila lewat H-7), pengali
  kebijakan default 1x, kelompok penerima semua/daftar terpilih
  (sistem tidak menyimpan agama). Status maker-checker persis
  Sprint 22: `draft` → `menunggu_persetujuan` → `disetujui` →
  `published`; penolakan beralasan kembali draf. Status bayar
  manual per run terpisah dari status terbit.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @holiday_keys ~w(idul_fitri idul_adha natal nyepi waisak imlek lainnya)
  @statuses ~w(draft menunggu_persetujuan disetujui published)
  @recipient_modes ~w(semua daftar)
  @payment_statuses ~w(belum_dibayar terbayar)

  schema "thr_runs" do
    field :holiday_key, :string
    field :holiday_name, :string
    field :year, :integer
    field :holiday_date, :date
    field :payment_date, :date
    field :multiplier_bp, :integer, default: 10_000
    field :recipient_mode, :string, default: "semua"
    field :recipient_employee_ids, {:array, :integer}, default: []
    field :status, :string, default: "draft"
    field :submitted_at, :utc_datetime
    field :approved_at, :utc_datetime
    field :published_at, :utc_datetime
    field :last_edited_at, :utc_datetime
    field :approval_totals, :map
    field :payment_status, :string, default: "belum_dibayar"
    field :paid_on, :date
    field :payment_note, :string

    belongs_to :created_by, Hris.Accounts.User
    belongs_to :submitted_by, Hris.Accounts.User
    belongs_to :approved_by, Hris.Accounts.User
    belongs_to :published_by, Hris.Accounts.User
    belongs_to :last_edited_by, Hris.Accounts.User
    belongs_to :paid_by, Hris.Accounts.User
    has_many :payslips, Hris.Thr.Payslip, foreign_key: :thr_run_id
    has_many :approvals, Hris.Thr.RunApproval, foreign_key: :thr_run_id
    has_many :exclusions, Hris.Thr.Exclusion, foreign_key: :thr_run_id

    timestamps(type: :utc_datetime)
  end

  def holiday_keys, do: @holiday_keys
  def statuses, do: @statuses
  def recipient_modes, do: @recipient_modes
  def payment_statuses, do: @payment_statuses

  def holiday_label("idul_fitri"), do: "Idul Fitri"
  def holiday_label("idul_adha"), do: "Idul Adha"
  def holiday_label("natal"), do: "Natal"
  def holiday_label("nyepi"), do: "Nyepi"
  def holiday_label("waisak"), do: "Waisak"
  def holiday_label("imlek"), do: "Imlek"
  def holiday_label("lainnya"), do: "Lainnya"
  def holiday_label(other), do: other

  def status_label("draft"), do: "Draf"
  def status_label("menunggu_persetujuan"), do: "Menunggu Persetujuan"
  def status_label("disetujui"), do: "Disetujui"
  def status_label("published"), do: "Terbit"
  def status_label(other), do: other

  def recipient_mode_label("semua"), do: "Semua karyawan aktif"
  def recipient_mode_label("daftar"), do: "Daftar terpilih"
  def recipient_mode_label(other), do: other

  def payment_status_label("belum_dibayar"), do: "Belum dibayar"
  def payment_status_label("terbayar"), do: "Terbayar"
  def payment_status_label(other), do: other

  @doc "Batas bayar H-7 hari raya (Permenaker 6/2016 Pasal 5)."
  def payment_deadline(%__MODULE__{holiday_date: %Date{} = date}), do: Date.add(date, -7)

  @doc "True bila tanggal bayar lewat H-7 (peringatan keras, bukan blokir)."
  def payment_late?(%__MODULE__{} = run) do
    Date.compare(run.payment_date, payment_deadline(run)) == :gt
  end

  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :holiday_key,
      :holiday_name,
      :year,
      :holiday_date,
      :payment_date,
      :multiplier_bp,
      :recipient_mode,
      :recipient_employee_ids,
      :status,
      :submitted_at,
      :approved_at,
      :published_at,
      :last_edited_at,
      :approval_totals,
      :payment_status,
      :paid_on,
      :payment_note,
      :created_by_id,
      :submitted_by_id,
      :approved_by_id,
      :published_by_id,
      :last_edited_by_id,
      :paid_by_id
    ])
    |> validate_required([:holiday_key, :holiday_name, :year, :holiday_date, :payment_date])
    |> validate_length(:holiday_name, min: 2, max: 80)
    |> validate_inclusion(:holiday_key, @holiday_keys)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:recipient_mode, @recipient_modes)
    |> validate_inclusion(:payment_status, @payment_statuses)
    |> validate_number(:multiplier_bp, greater_than: 0)
    |> validate_number(:year, greater_than: 2000, less_than: 2100)
    |> validate_year_matches_holiday()
    |> validate_recipient_list()
    |> check_constraint(:holiday_key, name: :thr_runs_holiday_key_valid)
    |> check_constraint(:status, name: :thr_runs_status_valid)
    |> check_constraint(:recipient_mode, name: :thr_runs_recipient_mode_valid)
    |> check_constraint(:multiplier_bp, name: :thr_runs_multiplier_positive)
    |> check_constraint(:payment_status, name: :thr_runs_payment_status_valid)
    |> check_constraint(:payment_status, name: :thr_runs_paid_fields_consistent)
  end

  defp validate_year_matches_holiday(changeset) do
    year = get_field(changeset, :year)
    holiday_date = get_field(changeset, :holiday_date)

    if year && holiday_date && year != holiday_date.year do
      add_error(changeset, :year, "harus sama dengan tahun tanggal hari raya")
    else
      changeset
    end
  end

  defp validate_recipient_list(changeset) do
    if get_field(changeset, :recipient_mode) == "daftar" and
         get_field(changeset, :recipient_employee_ids) in [nil, []] do
      add_error(changeset, :recipient_employee_ids, "pilih minimal satu karyawan penerima")
    else
      changeset
    end
  end
end
