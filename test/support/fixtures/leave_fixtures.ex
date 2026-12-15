defmodule Hris.LeaveFixtures do
  @moduledoc "Test helpers for Hris.Leave (FR-06)."

  alias Hris.Leave
  alias Hris.Leave.Balance
  alias Hris.Repo

  def valid_leave_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      leave_type: "tahunan",
      start_date: ~D[2027-03-01],
      end_date: ~D[2027-03-03],
      reason: "Keperluan keluarga"
    })
  end

  def leave_request_fixture(employee, attrs \\ %{}) do
    {:ok, request} = Leave.create_request(employee, valid_leave_attributes(attrs))
    request
  end

  def doctor_note do
    %{binary: "%PDF-1.4 surat dokter uji", content_type: "application/pdf"}
  end

  @doc "Baris saldo langsung untuk skenario carryover/kedaluwarsa tertentu."
  def balance_fixture(employee, attrs \\ %{}) do
    defaults = %{
      employee_id: employee.id,
      year: 2027,
      entitlement_days: 12,
      carryover_days: 0,
      carryover_expires_on: nil,
      carryover_used_days: 0,
      used_days: 0
    }

    {:ok, balance} =
      %Balance{}
      |> Balance.changeset(Map.merge(defaults, attrs))
      |> Repo.insert()

    balance
  end
end
