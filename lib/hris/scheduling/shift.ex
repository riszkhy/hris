defmodule Hris.Scheduling.Shift do
  @moduledoc """
  Definisi shift (FR-02, BRD/SRS v0.3).

  3 shift produksi terkonfirmasi: Pagi 07.00–15.00, Sore 15.00–23.00,
  Malam 23.00–07.00, istirahat 1 jam di tengah shift (kerja efektif
  7 jam/shift). Jam karyawan non-shift masih TBD (OI-02), jadi shift
  `non_shift` boleh belum punya jam; jangan mengarang jamnya.

  Shift menyeberang tengah malam diturunkan dari jamnya
  (`end_time <= start_time`), bukan flag tersimpan. Kerja efektif
  dihitung dari rentang jam dikurangi istirahat, tidak disimpan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(produksi non_shift)

  schema "shifts" do
    field :name, :string
    field :kind, :string, default: "produksi"
    field :start_time, :time
    field :end_time, :time
    field :break_minutes, :integer, default: 60
    field :active, :boolean, default: true

    has_many :shift_assignments, Hris.Scheduling.ShiftAssignment

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds

  def kind_label("produksi"), do: "Produksi"
  def kind_label("non_shift"), do: "Non-shift"
  def kind_label(other), do: other

  @doc "True bila shift menyeberang tengah malam (mis. Malam 23.00–07.00)."
  def crosses_midnight?(%__MODULE__{start_time: %Time{} = start, end_time: %Time{} = finish}) do
    Time.compare(finish, start) != :gt
  end

  def crosses_midnight?(%__MODULE__{}), do: false

  @doc """
  Rentang shift dalam menit, atau `nil` bila jam belum ditetapkan
  (non-shift, OI-02 TBD). Shift menyeberang tengah malam dihitung
  melewati 24.00.
  """
  def span_minutes(%__MODULE__{start_time: %Time{} = start, end_time: %Time{} = finish}) do
    start_minutes = start.hour * 60 + start.minute
    end_minutes = finish.hour * 60 + finish.minute

    if end_minutes <= start_minutes do
      end_minutes + 24 * 60 - start_minutes
    else
      end_minutes - start_minutes
    end
  end

  def span_minutes(%__MODULE__{}), do: nil

  @doc "Kerja efektif dalam menit: rentang − istirahat. `nil` bila jam TBD."
  def effective_minutes(%__MODULE__{} = shift) do
    case span_minutes(shift) do
      nil -> nil
      span -> span - shift.break_minutes
    end
  end

  @doc "Label jam untuk UI, mis. \"07.00–15.00\" atau \"Jam TBD (OI-02)\"."
  def hours_label(%__MODULE__{start_time: %Time{} = start, end_time: %Time{} = finish}) do
    "#{format_time(start)}–#{format_time(finish)}"
  end

  def hours_label(%__MODULE__{}), do: "Jam TBD (OI-02)"

  @doc "Label kerja efektif untuk UI, mis. \"7 jam\" atau \"TBD\"."
  def effective_label(%__MODULE__{} = shift) do
    case effective_minutes(shift) do
      nil ->
        "TBD"

      minutes when rem(minutes, 60) == 0 ->
        "#{div(minutes, 60)} jam"

      minutes ->
        "#{div(minutes, 60)} jam #{rem(minutes, 60)} menit"
    end
  end

  defp format_time(%Time{} = time) do
    "#{String.pad_leading(Integer.to_string(time.hour), 2, "0")}.#{String.pad_leading(Integer.to_string(time.minute), 2, "0")}"
  end

  def changeset(shift, attrs) do
    shift
    |> cast(attrs, [:name, :kind, :start_time, :end_time, :break_minutes, :active])
    |> validate_required([:name, :kind])
    |> validate_length(:name, max: 100)
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:break_minutes, greater_than_or_equal_to: 0)
    |> validate_produksi_requires_times()
    |> validate_break_shorter_than_span()
    |> unique_constraint(:name)
    |> check_constraint(:kind, name: :shifts_kind_must_be_valid)
    |> check_constraint(:start_time, name: :shifts_produksi_requires_times)
    |> check_constraint(:break_minutes, name: :shifts_break_minutes_non_negative)
  end

  defp validate_produksi_requires_times(changeset) do
    if get_field(changeset, :kind) == "produksi" do
      validate_required(changeset, [:start_time, :end_time],
        message: "jam mulai/selesai wajib untuk shift produksi"
      )
    else
      changeset
    end
  end

  defp validate_break_shorter_than_span(changeset) do
    shift = %__MODULE__{
      start_time: get_field(changeset, :start_time),
      end_time: get_field(changeset, :end_time),
      break_minutes: get_field(changeset, :break_minutes) || 0
    }

    case span_minutes(shift) do
      span when is_integer(span) and shift.break_minutes >= span ->
        add_error(changeset, :break_minutes, "istirahat harus lebih pendek dari rentang shift")

      _ ->
        changeset
    end
  end
end
