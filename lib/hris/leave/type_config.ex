defmodule Hris.Leave.TypeConfig do
  @moduledoc """
  Konfigurasi cuti khusus per jenis (FR-21 §3.2): durasi maksimum,
  dibayar penuh/tidak, bukti wajib di depan atau boleh menyusul,
  jalur persetujuan, aktif/tidak. Di-seed default aturan, diubah HR
  berizin `leave.approve_hr` beralasan + riwayat; perubahan hanya
  berlaku pengajuan baru (pengajuan lama memakai snapshot).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @approval_flows ~w(atasan_hr atasan_saja)

  schema "leave_type_configs" do
    field :leave_type, :string
    field :max_days, :integer
    field :paid, :boolean, default: true
    field :evidence_required, :boolean, default: false
    field :approval_flow, :string, default: "atasan_hr"
    field :active, :boolean, default: true
    field :effective_from, :date
    field :change_reason, :string

    belongs_to :updated_by, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def approval_flows, do: @approval_flows

  def approval_flow_label("atasan_hr"), do: "Atasan → HR"
  def approval_flow_label("atasan_saja"), do: "Cukup atasan (HR melihat)"
  def approval_flow_label(other), do: other

  def changeset(config, attrs) do
    config
    |> cast(attrs, [
      :leave_type,
      :max_days,
      :paid,
      :evidence_required,
      :approval_flow,
      :active,
      :effective_from,
      :updated_by_id,
      :change_reason
    ])
    |> validate_required([:leave_type, :max_days, :approval_flow, :effective_from])
    |> validate_inclusion(:leave_type, Hris.Leave.Request.special_types())
    |> validate_inclusion(:approval_flow, @approval_flows)
    |> validate_number(:max_days, greater_than_or_equal_to: 1, less_than_or_equal_to: 365)
    |> validate_length(:change_reason, max: 500)
    |> unique_constraint(:leave_type)
    |> check_constraint(:leave_type, name: :leave_type_configs_type_must_be_valid)
    |> check_constraint(:max_days, name: :leave_type_configs_values_valid)
  end

  @doc "Snapshot aturan untuk disimpan di pengajuan saat diajukan."
  def snapshot(%__MODULE__{} = config, extra \\ %{}) do
    Map.merge(
      %{
        "leave_type" => config.leave_type,
        "max_days" => config.max_days,
        "paid" => config.paid,
        "evidence_required" => config.evidence_required,
        "approval_flow" => config.approval_flow,
        "effective_from" => config.effective_from && Date.to_iso8601(config.effective_from)
      },
      extra
    )
  end
end
