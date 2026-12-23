defmodule Hris.ShiftSwaps.Slot do
  @moduledoc """
  Kunci hari tukar shift (FR-18 Sprint 20 §5.1/§13): satu baris
  per (pengajuan, karyawan, tanggal) selama pengajuan aktif.
  Partial unique index `(employee_id, date)` untuk slot aktif
  menegakkan satu pengajuan aktif per karyawan per tanggal di
  database, termasuk dua pengajuan/klaim bersamaan. Slot
  dinonaktifkan saat status akhir selain `disetujui` yang belum
  lewat.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "shift_swap_slots" do
    field :date, :date
    field :active, :boolean, default: true

    belongs_to :request, Hris.ShiftSwaps.Request
    belongs_to :employee, Hris.Employees.Employee

    timestamps(type: :utc_datetime)
  end

  def changeset(slot, attrs) do
    slot
    |> cast(attrs, [:request_id, :employee_id, :date, :active])
    |> validate_required([:request_id, :employee_id, :date])
    |> assoc_constraint(:request)
    |> assoc_constraint(:employee)
    |> unique_constraint([:employee_id, :date],
      name: :shift_swap_slots_active_employee_date_unique,
      message: "karyawan sudah punya pengajuan tukar aktif pada tanggal itu"
    )
    |> unique_constraint([:request_id, :employee_id, :date],
      name: :shift_swap_slots_request_employee_date_unique
    )
  end
end
