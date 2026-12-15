defmodule Hris.PayrollFixtures do
  @moduledoc """
  Test helpers for Hris.Payroll (FR-07). Semua angka di sini adalah
  data uji untuk verifikasi hitungan, bukan seed/demo perusahaan.
  """

  alias Hris.Overtime.Request
  alias Hris.OvertimeFixtures
  alias Hris.Payroll
  alias Hris.Repo

  @doc "Konfigurasi gaji lengkap karyawan tetap (angka uji UAT-08)."
  def salary_config_fixture(employee, attrs \\ %{}) do
    defaults =
      if employee.status == "harian" do
        %{daily_wage: 150_000, meal_daily_rate: 25_000, transport_daily_rate: 20_000}
      else
        %{
          basic_salary: 4_300_000,
          allowance: 450_000,
          meal_daily_rate: 25_000,
          transport_daily_rate: 20_000
        }
      end

    {:ok, config} = Payroll.upsert_salary_config(employee, Map.merge(defaults, attrs))
    config
  end

  @doc "Lembur disetujui langsung di database (tanggal/jam Jakarta)."
  def approved_overtime_fixture(employee, date, start_time, end_time, attrs \\ %{}) do
    {:ok, request} =
      %Request{}
      |> Request.changeset(
        Map.merge(
          %{
            employee_id: employee.id,
            planned_start_at: OvertimeFixtures.jakarta_utc(date, start_time),
            planned_end_at: OvertimeFixtures.jakarta_utc(date, end_time),
            reason: "Lembur uji",
            rate_mode: if(employee.status == "harian", do: "flat", else: "per_jam"),
            day_type: "biasa",
            status: "disetujui"
          },
          Map.new(attrs)
        )
      )
      |> Repo.insert()

    request
  end

  @doc "Atur konfigurasi tarif lembur untuk satu test, pulihkan sesudahnya."
  def put_overtime_config(overrides) do
    previous = Application.get_env(:hris, :overtime, [])
    Application.put_env(:hris, :overtime, Keyword.merge(previous, overrides))

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:hris, :overtime, previous)
    end)
  end

  @doc "Atur konfigurasi payroll (BPJS/toggle) untuk satu test."
  def put_payroll_config(overrides) do
    previous = Application.get_env(:hris, :payroll, [])
    Application.put_env(:hris, :payroll, Keyword.merge(previous, overrides))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:hris, :payroll, previous) end)
  end
end
