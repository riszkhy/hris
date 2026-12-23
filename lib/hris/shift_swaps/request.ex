defmodule Hris.ShiftSwaps.Request do
  @moduledoc """
  Pengajuan tukar shift (FR-18, Sprint 20, disetujui Riszkhy
  23 Des 2026 termasuk default OI-52..OI-58).

  Dua bentuk, satu hari per pihak: `shift` tanggal sama (kedua
  pihak terjadwal, shift berbeda, bertukar) dan `hari` tanggal
  beda (pihak pengganti tidak punya penugasan pada tanggal yang
  digantikan). Dua cara: `tunjuk` rekan tertentu dan `tawaran`
  papan terbuka (rekan kosong sampai diklaim, `accepted_kinds`
  bentuk yang diterima, `kind` terisi saat klaim).

  Status: `tawaran_terbuka` -> `menunggu_atasan` (klaim) atau
  `menunggu_rekan` -> `menunggu_atasan` -> `disetujui` ->
  `selesai`; cabang akhir `ditolak_rekan`, `ditolak_atasan`,
  `dibatalkan`, `kedaluwarsa`.

  Snapshot shift asal + atasan penilai (maks dua slot; slot
  `*_is_hr` jalur tanpa atasan/konflik persetujuan diri) dicatat
  saat pengajuan/klaim dan tidak berpindah diam-diam. Alasan
  tukar opsional maks 255, hanya pihak/atasan penilai/pemegang
  `shift_swaps.view`; tidak tampil di papan, notifikasi, laporan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @modes ~w(tunjuk tawaran)
  @kinds ~w(shift hari)
  @statuses ~w(tawaran_terbuka menunggu_rekan menunggu_atasan disetujui selesai ditolak_rekan ditolak_atasan dibatalkan kedaluwarsa)
  @active_statuses ~w(tawaran_terbuka menunggu_rekan menunggu_atasan disetujui)
  @decisions ~w(disetujui ditolak)

  schema "shift_swap_requests" do
    field :mode, :string
    field :kind, :string
    field :accepted_kinds, {:array, :string}, default: []
    field :requester_date, :date
    field :counterpart_date, :date
    field :reason, :string
    field :status, :string

    field :counterpart_decision, :string
    field :counterpart_decided_at, :utc_datetime
    field :counterpart_rejection_reason, :string

    field :approver1_is_hr, :boolean, default: false
    field :approver1_decision, :string
    field :approver1_decided_at, :utc_datetime
    field :approver1_rejection_reason, :string
    field :approver1_warnings_confirmed, :boolean, default: false

    field :approver2_is_hr, :boolean, default: false
    field :approver2_decision, :string
    field :approver2_decided_at, :utc_datetime
    field :approver2_rejection_reason, :string
    field :approver2_warnings_confirmed, :boolean, default: false

    field :warnings, {:array, :map}, default: []
    field :confirmed_warnings, {:array, :map}, default: []
    field :expires_at, :utc_datetime
    field :approved_at, :utc_datetime
    field :decided_at, :utc_datetime
    field :expired_reason, :string
    field :cancelled_at, :utc_datetime
    field :cancellation_reason, :string

    belongs_to :requester, Hris.Employees.Employee
    belongs_to :counterpart, Hris.Employees.Employee
    belongs_to :requester_shift, Hris.Scheduling.Shift
    belongs_to :counterpart_shift, Hris.Scheduling.Shift
    belongs_to :approver1_employee, Hris.Employees.Employee
    belongs_to :approver1_decided_by, Hris.Accounts.User
    belongs_to :approver2_employee, Hris.Employees.Employee
    belongs_to :approver2_decided_by, Hris.Accounts.User
    belongs_to :cancelled_by, Hris.Accounts.User

    has_many :slots, Hris.ShiftSwaps.Slot
    has_many :history, Hris.ShiftSwaps.History

    timestamps(type: :utc_datetime)
  end

  def modes, do: @modes
  def kinds, do: @kinds
  def statuses, do: @statuses
  def active_statuses, do: @active_statuses
  def decisions, do: @decisions

  def mode_label("tunjuk"), do: "Tunjuk rekan"
  def mode_label("tawaran"), do: "Papan tawaran"
  def mode_label(other), do: other

  def kind_label("shift"), do: "Tukar shift (tanggal sama)"
  def kind_label("hari"), do: "Tukar hari (tanggal beda)"
  def kind_label(nil), do: "Belum diklaim"
  def kind_label(other), do: other

  def status_label("tawaran_terbuka"), do: "Tawaran Terbuka"
  def status_label("menunggu_rekan"), do: "Menunggu Rekan"
  def status_label("menunggu_atasan"), do: "Menunggu Atasan"
  def status_label("disetujui"), do: "Disetujui"
  def status_label("selesai"), do: "Selesai"
  def status_label("ditolak_rekan"), do: "Ditolak Rekan"
  def status_label("ditolak_atasan"), do: "Ditolak Atasan"
  def status_label("dibatalkan"), do: "Dibatalkan"
  def status_label("kedaluwarsa"), do: "Kedaluwarsa"
  def status_label(other), do: other

  @doc "Tanggal tukar terakhir (untuk selesai/pengingat)."
  def last_date(%__MODULE__{requester_date: date, counterpart_date: nil}), do: date

  def last_date(%__MODULE__{requester_date: a, counterpart_date: b}) do
    if Date.compare(a, b) == :lt, do: b, else: a
  end

  @doc "Tanggal tukar paling awal."
  def first_date(%__MODULE__{requester_date: date, counterpart_date: nil}), do: date

  def first_date(%__MODULE__{requester_date: a, counterpart_date: b}) do
    if Date.compare(a, b) == :gt, do: b, else: a
  end

  @doc """
  Slot penilai sebagai daftar peta:
  `%{slot: 1|2, employee_id: id|nil, is_hr: bool, decision: ...}`.
  Slot kosong (tanpa penilai kedua) tidak dimasukkan.
  """
  def approver_slots(%__MODULE__{} = request) do
    [
      %{
        slot: 1,
        employee_id: request.approver1_employee_id,
        is_hr: request.approver1_is_hr,
        decision: request.approver1_decision,
        decided_at: request.approver1_decided_at,
        rejection_reason: request.approver1_rejection_reason,
        warnings_confirmed: request.approver1_warnings_confirmed
      },
      %{
        slot: 2,
        employee_id: request.approver2_employee_id,
        is_hr: request.approver2_is_hr,
        decision: request.approver2_decision,
        decided_at: request.approver2_decided_at,
        rejection_reason: request.approver2_rejection_reason,
        warnings_confirmed: request.approver2_warnings_confirmed
      }
    ]
    |> Enum.filter(&(&1.employee_id || &1.is_hr))
  end

  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :requester_id,
      :counterpart_id,
      :mode,
      :kind,
      :accepted_kinds,
      :requester_date,
      :counterpart_date,
      :requester_shift_id,
      :counterpart_shift_id,
      :reason,
      :status,
      :counterpart_decision,
      :counterpart_decided_at,
      :counterpart_rejection_reason,
      :approver1_employee_id,
      :approver1_is_hr,
      :approver1_decision,
      :approver1_decided_by_id,
      :approver1_decided_at,
      :approver1_rejection_reason,
      :approver1_warnings_confirmed,
      :approver2_employee_id,
      :approver2_is_hr,
      :approver2_decision,
      :approver2_decided_by_id,
      :approver2_decided_at,
      :approver2_rejection_reason,
      :approver2_warnings_confirmed,
      :warnings,
      :confirmed_warnings,
      :expires_at,
      :approved_at,
      :decided_at,
      :expired_reason,
      :cancelled_by_id,
      :cancelled_at,
      :cancellation_reason
    ])
    |> validate_required([
      :requester_id,
      :mode,
      :requester_date,
      :requester_shift_id,
      :status,
      :expires_at
    ])
    |> validate_inclusion(:mode, @modes)
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:counterpart_decision, @decisions)
    |> validate_inclusion(:approver1_decision, @decisions)
    |> validate_inclusion(:approver2_decision, @decisions)
    |> validate_length(:reason, max: 255)
    |> validate_length(:counterpart_rejection_reason, max: 500)
    |> validate_length(:approver1_rejection_reason, max: 500)
    |> validate_length(:approver2_rejection_reason, max: 500)
    |> validate_length(:cancellation_reason, max: 500)
    |> validate_accepted_kinds()
    |> assoc_constraint(:requester)
    |> assoc_constraint(:counterpart)
    |> assoc_constraint(:requester_shift)
    |> assoc_constraint(:counterpart_shift)
    |> check_constraint(:mode, name: :shift_swap_requests_mode_valid)
    |> check_constraint(:kind, name: :shift_swap_requests_kind_valid)
    |> check_constraint(:status, name: :shift_swap_requests_status_valid)
    |> check_constraint(:counterpart_id, name: :shift_swap_requests_parties_differ)
    |> check_constraint(:counterpart_date, name: :shift_swap_requests_shift_same_date)
    |> check_constraint(:counterpart_date, name: :shift_swap_requests_hari_diff_date)
  end

  defp validate_accepted_kinds(changeset) do
    kinds = get_field(changeset, :accepted_kinds) || []

    if Enum.all?(kinds, &(&1 in @kinds)) do
      changeset
    else
      add_error(changeset, :accepted_kinds, "bentuk tukar tidak dikenal")
    end
  end
end
